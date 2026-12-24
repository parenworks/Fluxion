;;;; Each invocation starts from an image without either handler preloaded.
(defparameter *system* (uiop:getenv "FX_SYSTEM"))
(asdf:load-system *system*)

(defun check-packages ()
  (let ((woo (member *system* '("fluxion" "fluxion/woo") :test #'equal))
        (hunch (equal *system* "fluxion/hunchentoot")))
    (flet ((check (name expected)
             (assert (eq (not (null expected)) (not (null (find-package name))))
                     () "~A: unexpected load state for ~A" *system* name)))
      (check :woo woo)
      (check :lev woo)
      (check :hunchentoot hunch)
      (check :clack.handler.hunchentoot hunch)
      (check :clack (not (equal *system* "fluxion/core"))))))

(check-packages)
(when (find-package :woo)
  (load "tools/woo-check.lisp"))
(cond
  ((equal *system* "fluxion/core")
   (assert (search "fluxion-remove" (fx:format-sse-event (fx:make-remove-event "#a")))))
  ((equal *system* "fluxion/web")
   ;; Exercise the OS random source before optional auth loads full Ironclad.
   (let ((session (fluxion.server::get-or-create-session (fx:make-fluxion-app) nil)))
     (assert (= 32 (length (fluxion.server:session-id session)) (length (fx:session-csrf-token session)))))
   (mapc #'asdf:load-system '("fluxion/api" "fluxion/client" "fluxion/auth" "fluxion/session-db"))
   (assert (= 200 (first (fluxion.server:health-response (fx:make-fluxion-app))))))
  (t
   (asdf:load-system "dexador")
   (let* ((app (fx:make-fluxion-app :port 24004 :request-log nil))
          (expected (if (equal *system* "fluxion/hunchentoot") :hunchentoot :woo)))
     (assert (eq expected (fluxion.server:app-server app)))
     (unwind-protect
          (progn
            (fx:start app (when (eq expected :woo) 'woo-probe) :debug nil)
            (loop repeat 50
                  for body = (ignore-errors (uiop:symbol-call :dexador :get
                                                             "http://127.0.0.1:24004/health"
                                                             :keep-alive nil :read-timeout 2))
                  when (and body (search (symbol-name expected) body :test #'char-equal))
                    return t
                  do (sleep 0.1)
                  finally (error "~A never served the expected /health" *system*))
            (when (eq expected :woo)
              (let ((body (uiop:symbol-call :dexador :get "http://127.0.0.1:24004/probe"
                                            :keep-alive nil :read-timeout 5)))
                (assert (equal body (format nil "data: first~%~%data: second~%~%")))
                (assert (funcall 'woo-probe-passed-p)))))
       (fx:stop app)))))
(check-packages)
(format t "~&PASS ~A isolation~%" *system*)
