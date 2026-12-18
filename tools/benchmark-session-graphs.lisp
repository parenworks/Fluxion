;;;; Load after (asdf:load-system "fluxion"). No sockets or database required.

(defpackage #:fluxion.session-bench
  (:use #:cl #:fluxion)
  (:local-nicknames (#:bt #:bordeaux-threads)))

(in-package #:fluxion.session-bench)

(defclass meter (component)
  ((source :initform (make-cell 0) :reader source)
   (notifications :initform 0 :accessor notifications))
  (:default-initargs :id "meter"))

(defun make-meter ()
  (let ((meter (make-instance 'meter)))
    (loop repeat 32 do
      (watch (make-computed (lambda () (1+ (cell-value (source meter)))))
             (lambda (new old)
               (assert (= new (1+ old)))
               (incf (notifications meter)))))
    meter))

(defun trial (scope workers updates)
  (let ((app (make-fluxion-app :reactive-scope scope :request-log nil))
        (ready (bt:make-semaphore))
        (start (bt:make-semaphore))
        (warmup 200))
    (register-component-factory app "meter" #'make-meter)
    (let* ((sessions (loop repeat workers collect
                       (fluxion.server::get-or-create-session app nil)))
           (threads
             (mapcar
              (lambda (session)
                (bt:make-thread
                 (lambda ()
                   (with-graph ((session-graph session))
                     (let ((cell (source (session-component session "meter"))))
                       (flet ((step-meter () (with-transaction (incf (cell-value cell)))))
                         (loop repeat warmup do (step-meter))
                         (bt:signal-semaphore ready)
                         (bt:wait-on-semaphore start)
                         (loop repeat updates do (step-meter))))))))
              sessions)))
      (loop repeat workers do (bt:wait-on-semaphore ready))
      (let ((then (get-internal-real-time)))
        (bt:signal-semaphore start :count workers)
        (mapc #'bt:join-thread threads)
        (let ((elapsed (- (get-internal-real-time) then)))
          (dolist (session sessions)
            (let ((meter (session-component session "meter")))
              (assert (= (cell-value (source meter)) (+ warmup updates)))
              (assert (= (notifications meter) (* 32 (+ warmup updates))))))
          (round (* workers updates internal-time-units-per-second) elapsed))))))

(dolist (workers '(1 4 8))
  (let (shared isolated)
    (dotimes (i 5)
      (dolist (scope (if (evenp i) '(:shared :session) '(:session :shared)))
        (let ((rate (trial scope workers 4000)))
          (if (eq scope :shared) (push rate shared) (push rate isolated)))))
    (format t "~&~D workers, updates/s: shared ~S, isolated ~S~%"
            workers (sort shared #'<) (sort isolated #'<))))
