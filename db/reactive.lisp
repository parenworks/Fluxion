;;;; Commit-driven Lattice projections. Database reads precede graph settlement.

(defpackage #:fluxion.db.reactive
  (:use #:cl)
  (:local-nicknames (#:db #:fluxion.db) (#:cells #:fluxion.cells)
                    (#:bt #:bordeaux-threads))
  (:export #:reactive-query #:make-reactive-query #:refresh-query
           #:projection-refresh-error #:refresh-error-cause))

(in-package #:fluxion.db.reactive)

(define-condition projection-refresh-error (error)
  ((cause :initarg :cause :reader refresh-error-cause))
  (:documentation "A committed invalidation failed to refresh a projection. Do not replay the write.")
  (:report (lambda (condition stream)
             (format stream "Projection refresh failed after commit: ~A"
                     (refresh-error-cause condition)))))

(defclass reactive-query (cells:cell)
  ((backend :initarg :backend :reader query-backend)
   (keys :initarg :keys :reader query-keys)
   (reader :initarg :reader :accessor query-reader)
   (owner :initarg :owner :accessor query-owner)
   (cleanup :initform nil :accessor query-cleanup)
   (ready :initform nil :accessor query-ready-p)
   (generation :initform 0 :accessor query-generation)
   (versioned :initarg :versioned :reader query-versioned-p)
   (revision :initform nil :accessor query-revision))
  (:documentation "A disposable, database-backed cell. Read it with CELL-VALUE."))

(defun live-p (query)
  ;; Caller holds the subscription lock. Owner cleanup runs outside its lock.
  (and (query-reader query)
       (not (and (query-owner query) (cells:disposed-p (query-owner query))))))

(defmethod cells:disposed-p ((query reactive-query))
  (bt:with-lock-held ((db::subscription-lock (query-backend query)))
    (not (live-p query))))

(defmethod cells:dispose ((query reactive-query))
  (let ((backend (query-backend query)))
    (bt:with-lock-held ((db::subscription-lock backend))
      (when (query-reader query)
        (setf (db::subscriptions backend) (delete query (db::subscriptions backend)))
        (when (query-owner query)
          (cells::forget-cleanup (query-owner query) (query-cleanup query)))
        (setf (query-reader query) nil (query-owner query) nil (query-cleanup query) nil)
        t))))

(defmethod db:disconnect :after ((backend db:backend))
  (let ((queries (bt:with-lock-held ((db::subscription-lock backend))
                   (copy-list (db::subscriptions backend)))))
    (mapc #'cells:dispose queries)))

(defun check-read-context ()
  (when db::*commit-frame*
    (error "Read projections outside database transactions. Use DB:INVALIDATE-QUERIES inside one."))
  (when cells::*held-graph*
    (error "Read projections outside graph locks. Use an effect after settlement.")))

(defun read-result (query reader)
  (check-read-context)
  (multiple-value-bind (value revision)
      (db::call-with-query-context (query-backend query) reader)
    (when (query-versioned-p query)
      (check-type revision (integer 0 *)))
    (values value (and (query-versioned-p query) revision))))

(defun initialize-query (query)
  ;; Register before reading. An overlapping commit invalidates the initial
  ;; result, but cannot publish to a partly constructed cell.
  (let ((backend (query-backend query)))
    (bt:with-lock-held ((db::subscription-lock backend))
      (unless (live-p query) (error "Projection owner is already disposed."))
      (unless (db:connected-p backend) (error "Projection backend is disconnected."))
      (push query (db::subscriptions backend)))
    (loop
      (multiple-value-bind (generation reader)
          (bt:with-lock-held ((db::subscription-lock backend))
            (unless (live-p query) (error "Projection disposed during setup."))
            (values (query-generation query) (query-reader query)))
        (multiple-value-bind (value revision) (read-result query reader)
          (bt:with-lock-held ((db::subscription-lock backend))
            (when (and (live-p query) (= generation (query-generation query)))
              (setf (slot-value query 'cells::value) value
                    (query-revision query) revision
                    (query-ready-p query) t)
              (return query))))))))

(defun make-reactive-query (reader &key (backend (db:current-backend))
                                        (depends-on t) owner name (test #'equal) versioned)
  "Read READER now and after matching commits. Return a disposable Lattice cell
in the selected graph. DEPENDS-ON is T for all writes, or a nonempty list of
collection strings or attribute symbols. With VERSIONED, READER must return
a strictly increasing nonnegative revision as its second value for each new
database snapshot. OWNER may be a resource scope."
  (check-read-context)
  (check-type reader function)
  (unless (eq depends-on t)
    (check-type depends-on cons)
    (dolist (key depends-on) (check-type key (or string (and symbol (not null))))))
  (when owner (check-type owner cells:resource-scope))
  (let ((query (make-instance 'reactive-query :backend backend :reader reader
                              :keys (if (eq depends-on t) t (copy-list depends-on))
                              :versioned versioned :owner owner :name name :test test))
        (ready nil))
    (unwind-protect
         (progn
           (when owner
             (setf (query-cleanup query) (lambda () (cells:dispose query)))
             (cells:on-dispose owner (query-cleanup query)))
           (initialize-query query)
           (setf ready t)
           query)
      (unless ready (cells:dispose query)))))

(defstruct refresh query-cell generation reader value revision)

(defun reserve-refresh (query)
  ;; The subscription lock protects tickets, never database or application work.
  (when (live-p query)
    (incf (query-generation query))
    (when (query-ready-p query)
      (make-refresh :query-cell query :generation (query-generation query)
                    :reader (query-reader query)))))

(defun current-result-p (job)
  (let* ((query (refresh-query-cell job))
         (revision (refresh-revision job)))
    (bt:with-lock-held ((db::subscription-lock (query-backend query)))
      (and (live-p query)
           (if revision
               (> revision (query-revision query))
               (= (query-generation query) (refresh-generation job)))))))

(defun refresh-batch (jobs)
  (let ((groups (make-hash-table :test 'eq))
        ;; An action's private response must not collect other sessions' patches.
        (cells:*pending-events* nil)
        (failure nil))
    (dolist (job jobs)
      (let ((query (refresh-query-cell job)))
        (handler-case
            (progn
              (setf (values (refresh-value job) (refresh-revision job))
                    (read-result query (refresh-reader job)))
              (push job (gethash (cells:graph-of query) groups)))
          (error (e) (unless failure (setf failure e))))))
    (maphash
     (lambda (graph results)
       (handler-case
           (cells:with-graph (graph)
             (cells:with-transaction
               (dolist (job results)
                 ;; Check under the graph lock, so a late reader cannot
                 ;; overwrite a newer publication between check and store.
                (let ((query (refresh-query-cell job)))
                  (if (current-result-p job)
                      (cells::with-trace-step (:projection query)
                        (setf (cells:cell-value query) (refresh-value job)
                              (query-revision query) (refresh-revision job)))
                      (when cells::*capture*
                        (cells::trace-step :stale-projection query)))))))
         (error (e) (unless failure (setf failure e)))))
     groups)
    (when failure (error failure))))

(defun refresh-query (query)
  "Synchronously reread one live projection outside a transaction, e.g. on reconnect."
  (check-read-context)
  (let ((job (bt:with-lock-held ((db::subscription-lock (query-backend query)))
               (reserve-refresh query))))
    (unless job (error "Cannot refresh a disposed projection."))
    (refresh-batch (list job))
    query))

(defmethod db::publish-changes ((backend db:backend) keys)
  (let ((jobs nil))
    (bt:with-lock-held ((db::subscription-lock backend))
      (dolist (query (db::subscriptions backend))
        (when (or (member t keys) (eq t (query-keys query))
                  (intersection keys (query-keys query) :test #'equalp))
          (let ((job (reserve-refresh query)))
            (when job (push job jobs))))))
    (when jobs
      (handler-case (refresh-batch jobs)
        (error (cause) (error 'projection-refresh-error :cause cause))))))

;; After methods run only on successful driver returns, including autocommit.
(defmethod db:%insert :after ((backend db:backend) collection data)
  (db::record-changes backend (list collection)))

(defmethod db:%update :after ((backend db:backend) collection query data &key skip amount sort)
  (declare (ignore skip amount sort))
  (db::record-changes backend (list collection)))

(defmethod db:%update-expr :after ((backend db:backend) collection query data)
  (db::record-changes backend (list collection)))

(defmethod db:%remove :after ((backend db:backend) collection query &key skip amount sort)
  (declare (ignore skip amount sort))
  (db::record-changes backend (list collection)))

(defmethod db:%empty :after ((backend db:backend) name)
  (db::record-changes backend (list name)))

(defmethod db:%create :after ((backend db:backend) name structure &key if-exists)
  (declare (ignore if-exists))
  (db::record-changes backend (list name)))

(defmethod db:%drop :after ((backend db:backend) name)
  (db::record-changes backend (list name)))

(defmethod db:%alter :after ((backend db:backend) name structure)
  (db::record-changes backend (list name)))
