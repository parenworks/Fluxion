;;;; Only loaded by tools/test-browser inside the private network namespace.

(in-package #:fluxion.examples.counter)

(defclass overflow-probe (component)
  ((armed :initform nil :accessor armed-p)))

(defun probe-row (item)
  (spinneret:with-html-string
    (:span (second item))
    (:input :type "text" :data-fluxion-draft "note" :value (second item))
    (:button :data-on-click "/test/clear-rows" "Clear")))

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
  (register-component-factory app "rows"
    (lambda ()
      (make-keyed-collection :id "rows" :source (make-cell '((1 "one") (2 "two") (3 "three")))
                             :key #'first :render #'probe-row))
    :recover t)
  (flet ((set-rows (path items)
           (register-action app path
             (lambda (app params)
               (declare (ignore app params))
               (let ((rows (session-component *current-session* "rows")))
                 (setf (cell-value (collection-source rows)) items))
               nil))))
    (set-rows "/test/move" '((2 "two") (3 "three") (1 "one")))
    (set-rows "/test/insert" '((4 "four") (2 "revised") (1 "one")))
    (set-rows "/test/reorder" '((2 "again") (4 "four") (1 "one")))
    (set-rows "/test/delete" '((1 "one") (4 "four")))
    (set-rows "/test/add-one" '((1 "one") (5 "five") (4 "four")))
    (set-rows "/test/clear-rows" nil))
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
