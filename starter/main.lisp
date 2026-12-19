(defpackage #:fieldnotes
  (:use #:cl #:fluxion)
  (:export #:main))
(in-package #:fieldnotes)

(defcomponent tally
  :id "tally"
  :slots ((value :cell t :initform 0 :accessor tally-value))
  :render (spinneret:with-html-string
            (:section :id "tally"
              (:h1 "Session tally")
              (:output (princ-to-string (tally-value self)))
              (:button :data-on-click "/action/tally/add" "Add one"))))

(defaction tally :add (counter)
  (with-transaction (incf (tally-value counter)))
  nil)

(defun page (session body)
  (list 200 '(:content-type "text/html; charset=utf-8")
        (list (render-page
               :title "Fieldnotes" :csrf-token (session-csrf-token session)
               :head-html "<link rel='icon' href='data:,'>
                           <link rel='stylesheet' href='/static/site.css'>
                           <meta name='fluxion-stream' content='compact-v1'>"
               :body-html (spinneret:with-html-string
                            (:main (:header "Fieldnotes") (:raw body)))))))

(defun install (app)
  (register-component-factory app "tally" (lambda () (make-instance 'tally)) :recover t)
  (lambda (app session env)
    (declare (ignore app env))
    (page session (render (session-component session "tally")))))

(defvar *stopping* nil)

(defun serve (install static)
  (let* ((port (parse-integer (or (uiop:getenv "PORT") "5000")))
         (ttl (parse-integer (or (uiop:getenv "SESSION_TTL") "3600")))
         (app (make-fluxion-app :port port :server :hunchentoot :listen-backlog 64
                                :max-streams 32 :static-dir static :session-ttl ttl
                                :parameter-keys :string :reactive-scope :session)))
    (check-type port (integer 1 65535))
    (check-type ttl (integer 1 *))
    (assert (probe-file (merge-pathnames "fluxion.js" static)))
    ;; Signal handlers only request shutdown. Release resources on the main thread.
    (setf *stopping* nil)
    (dolist (signal (list sb-unix:sigterm sb-unix:sigint))
      (sb-sys:enable-interrupt signal
        (lambda (&rest args) (declare (ignore args)) (setf *stopping* t))))
    (unwind-protect
         (progn
           (start app (funcall install app) :address "127.0.0.1" :debug nil)
           (format t "~&Fieldnotes http://127.0.0.1:~D/~%" port)
           (finish-output)
           (loop until *stopping* do (sleep 0.2)))
      (stop app))))

(defun main (static)
  (serve #'install static))
