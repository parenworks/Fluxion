;;;; Only loaded by tools/test-browser inside the private network namespace.

(in-package #:fluxion.examples.counter)

(defclass overflow-probe (component)
  ((armed :initform nil :accessor armed-p)))

(defmethod component-connected ((probe overflow-probe) session)
  ;; Component-connected runs before the writer starts. Fill its bounded
  ;; queue deterministically, leaving a non-idempotent event in the suffix.
  (when (armed-p probe)
    (setf (armed-p probe) nil)
    (incf (counter-count (session-component session "counter")))
    (let ((event (make-append-event "#counter" "<p class='stale'>stale delta</p>")))
      (push-events session (make-list 1025 :initial-element event)))))

(defun install-browser-probes (app)
  (register-component-factory app "probe" (lambda () (make-instance 'overflow-probe)))
  (register-action app "/test/disconnect"
    (lambda (app params)
      (declare (ignore app params))
      (fluxion.server:close-event-queue (fluxion.server:session-event-queue *current-session*))
      nil))
  (register-action app "/test/overflow"
    (lambda (app params)
      (declare (ignore app params))
      (setf (armed-p (session-component *current-session* "probe")) t)
      (fluxion.server:close-event-queue (fluxion.server:session-event-queue *current-session*))
      nil))
  (register-action app "/test/advance"
    (lambda (app params)
      (declare (ignore app params))
      (let ((counter (session-component *current-session* "counter")))
        (incf (counter-count counter))
        (push-component-patch *current-session* counter))
      nil)))
