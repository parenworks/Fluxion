;;;; Loaded only for the two Woo listener checks, each in a fresh image.
(in-package #:cl-user)

(when (uiop:getenvp "FX_WOO_REPO")
  (dolist (system '("woo" "clack-handler-woo"))
    (assert (equal #p"/tmp/woo/" (asdf:system-source-directory system))))
  (assert (eq :external (nth-value 1 (find-symbol "MAKE-EVENT-LOOP-DISPATCHER" :woo)))))

(defvar *woo-probe-passed* nil)

(defun woo-probe-passed-p () *woo-probe-passed*)

(defun woo-probe (app session env)
  (declare (ignore session))
  (let* ((socket (getf env :clack.io))
         (owner (bt:current-thread))
         (queue (fluxion.server::make-event-queue))
         (dispatch (fluxion.server::woo-dispatcher socket))
         ;; Exercise the timer fallback deterministically on the second run.
         (full (and dispatch (equal *system* "fluxion")))
         (submissions 0)
         (writes 0))
    (when (uiop:getenvp "FX_WOO_REPO") (assert dispatch))
    (lambda (respond)
      (let ((writer (funcall respond '(200 (:content-type "text/event-stream")))))
        (fluxion.server::start-woo-stream
         app socket queue
         (lambda (data &key close)
           (assert (eq owner (bt:current-thread)))
           (if close
               (setf *woo-probe-passed* (and (= writes 2)
                                             (or (not dispatch) (= submissions 3))))
               (when (= (incf writes) 2)
                 (fluxion.server::close-event-queue queue)))
           (funcall writer data :close close))
         (lambda ()
           (assert (not (eq owner (bt:current-thread))))
           (loop for text in '("first" "second")
                 collect (babel:string-to-octets (format nil "data: ~A~%~%" text))))
         t 0.25d0
         (when dispatch
           (lambda (callback)
             (incf submissions)
             (if (and full (= submissions 1))
                 (values nil :full)
                 (funcall dispatch callback)))))))))
