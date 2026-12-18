;;;; Loaded only by tools/benchmark-memory. Measure retained views separately
;;;; from their immutable shared input and from real sockets (benchmark-http).
(defpackage #:fluxion.memory-bench
  (:use #:cl #:fluxion)
  (:local-nicknames (#:server #:fluxion.server)))
(in-package #:fluxion.memory-bench)

(defclass fanout (component)
  ((input :initform (make-cell 0) :reader input)
   (total :initform 0 :accessor total)))

(defmethod component-mounted ((meter fanout) session)
  (declare (ignore session))
  (let ((source (input meter)))
    (make-effect (loop repeat 32 collect (make-computed (lambda () (1+ (cell-value source)))))
                 (lambda (&rest values) (setf (total meter) (reduce #'+ values)))
                 :owner meter)))

(defun exercise (name count &optional rows fresh)
  (let* ((app (make-fluxion-app :request-log nil :reactive-scope :session))
         (items (loop for i from 1 to (or rows 0) collect (list i "open")))
         (edited (when rows (cons '(1 "done") (rest items))))
         (rotated (when rows (append (rest items) (list (first items)))))
         (source (make-cell items))
         (renders 0)
         (updates 20))
    (cond
      (rows
       (register-component-factory app "view"
         (lambda ()
           (make-keyed-collection
            :id "view" :source source :key #'first
            :render (lambda (row)
                      (incf renders)
                      (format nil "<span>Task ~D: ~A</span>" (first row) (second row)))))
         :recover t))
      ((equal name "fanout")
       (register-component-factory app "view" (lambda () (make-instance 'fanout :id "view")))))
    (labels ((mount (n)
               (setf renders 0)
               (loop repeat n do (server::get-or-create-session app nil))
               (assert (= n (server:app-session-count app)))
               (when rows
                 (assert (= renders (* n rows)))
                 (assert (= n (length (fluxion.cells:cell-watchers source))))))
             (edit (n)
               (setf renders 0)
               (cond
                 (rows
                  (dotimes (i updates)
                    (let ((next (if (evenp i) edited items)))
                      (setf (cell-value source) (if fresh (copy-tree next) next))))
                  (assert (= renders (* n updates))))
                 (t
                  (maphash
                   (lambda (id session)
                     (declare (ignore id))
                     (let ((meter (session-component session "view")))
                       (loop repeat updates do (incf (cell-value (input meter))))
                       (assert (= (total meter) (* 32 (1+ updates))))))
                   (app-sessions app)))))
             (rotate ()
               (setf renders 0)
               (dotimes (i updates)
                 (setf (cell-value source) (if (evenp i) rotated items)))
               (assert (zerop renders)))
             (expire (n)
               (maphash (lambda (id session)
                          (declare (ignore id))
                          (setf (server:session-last-accessed-at session) 0))
                        (app-sessions app))
               (assert (= n (server:reap-sessions app)))
               (assert (zerop (server:app-session-count app)))
               (assert (null (fluxion.cells:cell-watchers source)))))
      ;; Warm generic dispatch and the registry at the actual high-water mark.
      (mount count)
      (unless (equal name "empty") (edit count))
      (when rows (rotate))
      (expire count)
      (cl-user::measure-memory name #'values :phase "empty")
      (loop for cycle from 1 to 3 do
        (cl-user::measure-memory name (lambda () (mount count))
                                 :phase "mount" :cycle cycle :units count)
        (unless (equal name "empty")
          (cl-user::measure-memory name (lambda () (edit count))
                                   :phase "edit" :cycle cycle :units (* count updates)))
        (when rows
          (cl-user::measure-memory name #'rotate
                                   :phase "rotate" :cycle cycle :units (* count updates)))
        (cl-user::measure-memory name (lambda () (expire count))
                                 :phase "reap" :cycle cycle :units count)))))

(exercise "empty" 512)
(exercise "fanout" 256)
(exercise "rows12" 256 12)
(exercise "rows1000" 64 1000)
(exercise "fresh1000" 64 1000 t)
