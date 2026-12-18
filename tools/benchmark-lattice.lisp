;;;; Load after (asdf:load-system "fluxion/lattice"). SBCL reports allocations.

(defpackage #:fluxion.bench
  (:use #:cl)
  (:import-from #:fluxion.cells #:make-cell #:make-computed #:cell-value
                #:with-transaction #:watch))

(in-package #:fluxion.bench)

(defun graph (shape size)
  (let* ((source (make-cell 0))
         (head source)
         (runs 0)
         (notifications 0))
    (labels ((derive (a &optional b)
               (make-computed
                (lambda ()
                  (incf runs)
                  (+ (cell-value a) (if b (cell-value b) 1)))))
             (observe (cell)
               (watch cell (lambda (new old)
                             (declare (ignore new old))
                             (incf notifications)))))
      (ecase shape
        (:chain
         (loop repeat size do (setf head (derive head)))
         (observe head))
        (:fan-out
         (loop repeat size do (observe (derive source))))
        (:diamonds
         (loop repeat size do (observe (derive source (derive (derive source))))))
        (:pruned
         (let ((constant (make-computed (lambda () (evenp (cell-value source))))))
           (loop repeat size do
             (observe (make-computed
                       (lambda () (incf runs) (not (cell-value constant)))))))))
      (values (lambda () (with-transaction (incf (cell-value source) 2)))
              (lambda () (values runs notifications))))))

(defun measure (shape &key (size 128) (samples 51) (batch 1000) trace-p)
  (multiple-value-bind (update counts) (graph shape size)
    (when trace-p
      (let ((original update))
        (setf update
              (lambda ()
                (fluxion.cells:with-reactive-trace (log)
                  (funcall original)
                  (assert (not (fluxion.cells:trace-truncated-p log))))))))
    (loop repeat batch do (funcall update))
    (multiple-value-bind (initial-runs initial-notifications) (funcall counts)
      (let ((times (make-array samples))
            (updates (* samples batch))
            #+sbcl (start-bytes (sb-ext:get-bytes-consed)))
        (dotimes (i samples)
          (let ((start (get-internal-real-time)))
            (loop repeat batch do (funcall update))
            (setf (aref times i)
                  (/ (* 1d6 (- (get-internal-real-time) start))
                     internal-time-units-per-second batch))))
        (sort times #'<)
        (multiple-value-bind (runs notifications) (funcall counts)
          (format t "~&~A median ~,2F us, p95 ~,2F us, ~D evaluations, ~D notifications~@[, ~D B~] per update~%"
                  shape (aref times (floor samples 2))
                  (aref times (1- (ceiling (* 95 samples) 100)))
                  (/ (- runs initial-runs) updates)
                  (/ (- notifications initial-notifications) updates)
                  #+sbcl (round (- (sb-ext:get-bytes-consed) start-bytes) updates)
                  #-sbcl nil))))))

(dolist (shape '(:chain :fan-out :diamonds :pruned))
  (measure shape))

(when (uiop:getenv "FLUXION_BENCH_TRACE")
  (format t "~&Tracing enabled, fresh capture per update, excluding DOT export:~%")
  (dolist (shape '(:chain :fan-out :diamonds :pruned))
    (measure shape :trace-p t)))
