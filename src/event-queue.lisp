;;;; -*- encoding:utf-8 -*-
;;;; Fluxion - Thread-safe event queue for SSE push

(in-package #:fluxion.server)

;;; -------------------------------------------------------
;;; Event queue (for persistent SSE push)
;;; -------------------------------------------------------

(defgeneric eq-closed-p (queue)
  (:documentation "Whether the event queue has been closed."))

(defstruct stream-budget
  limit
  (lock (bt:make-lock "fluxion-stream-budget"))
  (used 0)
  (peak 0)
  (rejected 0)
  (opens 0)
  (reconnects 0)
  (error-retries 0)
  (replacements 0)
  (disconnects 0)
  (overflows 0)
  (stalls 0)
  (timeouts 0)
  (saturated 0))

(defun reserve-stream (budget)
  (bt:with-lock-held ((stream-budget-lock budget))
    (let ((limit (stream-budget-limit budget)))
      (if (and limit (>= (stream-budget-used budget) limit))
          (progn (incf (stream-budget-rejected budget)) nil)
          (progn
            (incf (stream-budget-used budget))
            (alexandria:maxf (stream-budget-peak budget) (stream-budget-used budget))
            t)))))

(defclass event-queue ()
  ((budget :initform nil :accessor eq-budget)
   (on-close :initform nil :accessor eq-on-close)
   ;; Internal wakeup only. Called under the queue lock; never render or
   ;; perform socket I/O here.
   (notify :initform nil :accessor eq-notify)
   (head    :initform nil
            :accessor eq-events
            :documentation "Head of the singly-linked event list.")
   (tail    :initform nil
            :accessor eq-tail
            :documentation "Last cons of the event list, for O(1) enqueue.")
   (count   :initform 0
            :accessor eq-count
            :type fixnum
            :documentation "Number of events currently in the queue.")
   (revision :initarg :revision :initform 0 :accessor eq-revision)
   (overflow :initform nil :accessor eq-overflow-p)
   (max-size :initarg :max-size
             :accessor eq-max-size
             :initform 1024
             :type (or fixnum null)
             :documentation "Maximum events before dropping oldest. NIL for unbounded.")
   (lock    :initform (bt:make-lock "event-queue")
            :accessor eq-lock)
   (condvar :initform (bt:make-condition-variable :name "event-queue-cv")
            :accessor eq-condvar)
   (closed-p :initform nil
             :accessor eq-closed-p))
  (:documentation "Thread-safe event queue with O(1) enqueue, blocking dequeue, and optional bounded size."))

(defmethod print-object ((q event-queue) stream)
  (print-unreadable-object (q stream :type t :identity t)
    (format stream "~D event~:P~:[~; CLOSED~]~@[ max=~D~]"
            (eq-count q) (eq-closed-p q) (eq-max-size q))))

(defun make-event-queue (&key (max-size 1024) (revision 0))
  "Create a new event queue. MAX-SIZE limits buffered events (NIL for unbounded)."
  (check-type max-size (or null (integer 1 *)))
  (make-instance 'event-queue :max-size max-size :revision revision))

(defun enqueue-events (queue events &optional revision)
  "Queue EVENTS together and notify once, using REVISION as the final cursor."
  (unless events (return-from enqueue-events nil))
  (bt:with-lock-held ((eq-lock queue))
    (when (eq-closed-p queue) (return-from enqueue-events nil))
    (setf (eq-revision queue) (or revision (+ (eq-revision queue) (length events))))
    (let ((max (eq-max-size queue)))
      (dolist (event events)
        (when (and max (>= (eq-count queue) max))
          (let ((budget (eq-budget queue)))
            (when (and budget (not (eq-overflow-p queue)))
              (bt:with-lock-held ((stream-budget-lock budget))
                (incf (stream-budget-overflows budget)))))
          (setf (eq-overflow-p queue) t
                (eq-events queue) (cdr (eq-events queue)))
          (decf (eq-count queue))
          (unless (eq-events queue)
            (setf (eq-tail queue) nil)))
        ;; The same immutable batch may be published to several sessions.
        (let ((node (list event)))
          (if (eq-tail queue)
              (setf (cdr (eq-tail queue)) node)
              (setf (eq-events queue) node))
          (setf (eq-tail queue) node))
        (incf (eq-count queue))))
    (if (eq-notify queue)
        (funcall (eq-notify queue))
        (bt:condition-notify (eq-condvar queue)))))

(defun enqueue-event (queue event &optional revision)
  "Add EVENT to QUEUE in O(1), dropping the oldest event at capacity."
  (enqueue-events queue (list event) revision))

(defun dequeue-all-events (queue &key (timeout 15))
  "Block until events are available or TIMEOUT seconds elapse.
Returns events, the batch's final revision and whether any events were dropped."
  (bt:with-lock-held ((eq-lock queue))
    (when (and (not (eql timeout 0)) (null (eq-events queue))
               (not (eq-closed-p queue)))
      (bt:condition-wait (eq-condvar queue) (eq-lock queue)
                         :timeout timeout))
    (multiple-value-prog1 (values (eq-events queue) (eq-revision queue) (eq-overflow-p queue))
      (setf (eq-overflow-p queue) nil)
      (setf (eq-events queue) nil)
      (setf (eq-tail queue) nil)
      (setf (eq-count queue) 0))))

(defun retire-event-queue (queue &optional successor-budget)
  ;; Lock order: session stream, queue, budget. Transfer a live slot directly
  ;; on reconnect so a late writer cleanup cannot release the new stream.
  (bt:with-lock-held ((eq-lock queue))
    (let* ((budget (eq-budget queue))
           (transfer (and budget (eq budget successor-budget))))
      (when (and budget (not transfer))
        (bt:with-lock-held ((stream-budget-lock budget))
          (decf (stream-budget-used budget))))
      (unless (eq-closed-p queue)
        ;; A disconnected session may live until the next expiry pass.
        ;; Never retain an undeliverable backlog for that entire interval.
        (when budget
          (setf (eq-events queue) nil
                (eq-tail queue) nil
                (eq-count queue) 0))
        (setf (eq-budget queue) nil
              (eq-closed-p queue) t)
        (if (eq-notify queue)
            (funcall (eq-notify queue))
            (bt:condition-notify (eq-condvar queue))))
      transfer)))

(defun close-event-queue (queue)
  "Close QUEUE, release its admission slot once and wake any waiting reader."
  (retire-event-queue queue)
  ;; Detach outside the queue lock: publication takes the session lock first.
  (let ((cleanup (bt:with-lock-held ((eq-lock queue))
                   (shiftf (eq-on-close queue) nil))))
    (when cleanup (funcall cleanup))))
