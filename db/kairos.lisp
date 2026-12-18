;;;; Native temporal backend. Do not translate Datalog through SQL strings.

(defpackage #:fluxion.db.kairos
  (:use #:cl)
  (:local-nicknames (#:db #:fluxion.db) (#:bt #:bordeaux-threads))
  (:export #:kairos-backend #:make-kairos-backend #:with-kairos))

(in-package #:fluxion.db.kairos)

(defclass kairos-backend (db:backend)
  ((path :initarg :path :reader backend-path)
   (schema :initarg :schema :reader backend-schema)
   (lock :initform (bt:make-recursive-lock "Fluxion Kairos peer") :reader backend-lock)
   (peer :initform nil :accessor backend-peer)
   (transactor :initform nil :accessor backend-transactor)
   (rules :initform nil :accessor backend-rules))
  (:documentation "One Kairos connection, shared by request threads through WITH-KAIROS."))

(defun make-kairos-backend (path &key schema)
  "Use :MEMORY or a dedicated WAL path. Supply the same schema when reopening."
  (make-instance 'kairos-backend :path path :schema schema))

(defmethod db:connected-p ((backend kairos-backend))
  (not (null (backend-peer backend))))

(defmethod db:connect ((backend kairos-backend) &key encryption-key)
  (bt:with-recursive-lock-held ((backend-lock backend))
    (when (db:connected-p backend) (error "Kairos backend already connected."))
    ;; CONNECT closes the current peer. Never replace a caller's live peer.
    (let ((kairos/api:*peer* nil) (kairos/api:*transactor* nil) (kairos/api:*rule-db* nil))
      (kairos:connect (backend-path backend) :schema (backend-schema backend)
                                            :encryption-key encryption-key)
      (setf (backend-transactor backend) kairos/api:*transactor*
            (backend-rules backend) kairos/api:*rule-db*
            (backend-peer backend) kairos/api:*peer*))
    (setf db:*backend* backend)))

(defun call-with-kairos (backend thunk)
  (bt:with-recursive-lock-held ((backend-lock backend))
    (unless (db:connected-p backend) (error "Kairos backend is disconnected."))
    (let ((db:*backend* backend)
          (kairos/api:*peer* (backend-peer backend))
          (kairos/api:*transactor* (backend-transactor backend))
          (kairos/api:*rule-db* (backend-rules backend)))
      (funcall thunk))))

(defmacro with-kairos ((backend) &body body)
  "Bind BACKEND for a short block of native Kairos reads on this thread.
Use DB:WITH-TRANSACTION separately for writes and after-commit publication."
  `(call-with-kairos ,backend (lambda () ,@body)))

(defmethod db:disconnect ((backend kairos-backend))
  (bt:with-recursive-lock-held ((backend-lock backend))
    (when (db:connected-p backend)
      (with-kairos (backend) (kairos:disconnect))
      (setf (backend-peer backend) nil (backend-transactor backend) nil
            (backend-rules backend) nil))
    (when (eq db:*backend* backend) (setf db:*backend* nil))))

(defvar *writing* nil)

(defmethod db::call-with-query-context ((backend kairos-backend) function)
  (call-with-kairos backend function))

(defmethod db:%execute-transaction ((backend kairos-backend) thunk)
  (when *writing* (error "Nested Kairos transactions are not supported."))
  (with-kairos (backend)
    (let ((*writing* t))
      ;; Kairos returns the primary value. Preserve the database protocol's
      ;; multiple values through the native commit and peer synchronisation.
      (values-list
       (kairos:with-transaction
         (multiple-value-prog1 (multiple-value-list (funcall thunk))
           ;; Capture both assertions and retractions before Kairos consumes
           ;; the attempt. Publication follows commit and peer synchronisation.
           (when (db::active-frame backend)
             (dolist (datom kairos/transactor:*transaction-datoms*)
               (db::record-changes backend (list (kairos/datom:datom-a datom)))))))))))
