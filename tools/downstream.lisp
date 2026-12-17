;;;; Run in a fresh Lisp per application via tools/test-downstream.

(require :asdf)
(defparameter *target* (uiop:getenv "FLUXION_DOWNSTREAM"))
(defparameter *target-dir*
  (truename (format nil "/tmp/app-~A/" *target*)))
(push *target-dir* asdf:*central-registry*)
(push (truename "./") asdf:*central-registry*)
(asdf:load-system "fluxion")
(assert (equal (truename "./") (truename (asdf:system-source-directory "fluxion"))))
(asdf:load-system "dexador")
(asdf:load-system "fiveam")

(defun load-target (system)
  (asdf:load-system system)
  (assert (equal *target-dir* (truename (asdf:system-source-directory system)))))

(defun check-render (package class text)
  (let ((component (make-instance (find-symbol class package))))
    (assert (search text (fluxion.components:render component)))
    (assert (fluxion.components:patch-component component))
    (format t "~&PASS ~A render and patch~%" class)))

(defun check-navigation (package)
  ;; Use the application's own handler, not a test-only parameter reader.
  (let* ((shell (make-instance (find-symbol "APP-SHELL" package)))
         (session (make-instance 'fluxion.server:session :id "test"))
         (app (fluxion.server:make-fluxion-app))
         (params (fluxion.server::action-parameters
                  app (list :raw-body "{\"page\":\"config\"}"))))
    (setf (fluxion.components:component-session shell) session)
    (fluxion.components:handle-action shell :navigate params)
    (assert (equal "config" (uiop:symbol-call package :shell-current-page shell)))
    (format t "~&PASS ~A navigation~%" package)))

(defun check-http (port path text)
  ;; Clack can return while its listener thread is still starting.
  (loop repeat 50
        when (ignore-errors
               (usocket:socket-close (usocket:socket-connect "127.0.0.1" port :timeout 1))
               t)
          return t
        do (sleep 0.1)
        finally (error "~A never listened on port ~D" *target* port))
  (multiple-value-bind (body status)
      (dex:get (format nil "http://127.0.0.1:~D~A" port path) :read-timeout 5)
    (assert (= status 200))
    (assert (search text body :test #'char-equal))
    (format t "~&PASS ~A ~A HTTP ~D~%" *target* path status)))

(cond
  ((equal *target* "cloak")
   (load-target "cloak/web")
   (load-target "cloak/test")
   (assert (fiveam:run! :cloak-tests))
   (check-render :cloak.web "LOGIN-FORM" "IRC Bouncer Admin")
   (check-navigation :cloak.web)
   (unwind-protect
        (progn
          (uiop:symbol-call :cloak.web :start-web-admin "127.0.0.1" 24000)
          (check-http 24000 "/login" "IRC Bouncer Admin")
          (check-http 24000 "/static/fluxion.js" "fluxion"))
     (uiop:symbol-call :cloak.web :stop-web-admin)))
  ((equal *target* "switchyard")
   (load-target "switchyard/cockpit")
   (load-target "switchyard/tests")
   (assert (fiveam:run! :switchyard-tests))
   (check-render :switchyard.cockpit "LOGIN-FORM" "Personal Protocol Machine")
   (check-navigation :switchyard.cockpit))
  ((equal *target* "Observatory")
   (load-target "observatory")
   (check-render :observatory.components "TRANSACTION-DEMO" "Simulate Deployment")
   (unwind-protect
        (progn
          (uiop:symbol-call :observatory :start :port 24002)
          (check-http 24002 "/" "Simulate Deployment"))
     (uiop:symbol-call :observatory :stop)))
  ((equal *target* "sleevenotes.cc")
   (load-target "sleevenotes")
   (check-render :sleevenotes "NOT-FOUND-PAGE" "Page Not Found")
   (unwind-protect
        (progn
          (uiop:symbol-call :sleevenotes :start-site :port 24003)
          (check-http 24003 "/" "sleevenotes"))
     (uiop:symbol-call :sleevenotes :stop-site)))
  ((equal *target* "Strata")
   (load-target "strata")
   (check-render :strata.components.login "LOGIN-COMPONENT" "Sign in to your workspace")
   (let* ((app (uiop:symbol-call :strata.app :make-app))
          (params (fluxion.server::action-parameters
                   app (list :raw-body "{\"display_name\":\"Ada\"}"))))
     (assert (equal "Ada" (cdr (assoc "display_name" params :test #'string=))))
     (format t "~&PASS Strata literal parameters~%")))
  (t (error "Unknown application ~S" *target*)))
