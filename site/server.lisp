(require :asdf)
(push (truename "../") asdf:*central-registry*)
(unless (equal (truename "../") (truename (asdf:system-source-directory "fluxion")))
  (error "Start the site from its own Fluxion checkout."))
(dolist (system '("fluxion/hunchentoot" "fluxion/client"))
  (if (find-package :quicklisp)
      (uiop:symbol-call :quicklisp :quickload system :silent t)
      (asdf:load-system system)))

(defpackage #:fluxion.site
  (:use #:cl #:fluxion))
(in-package #:fluxion.site)
(load "counter.lisp")

(defun example-html ()
  ;; Show the actual component loaded above, rather than maintaining a copy.
  (let* ((*print-pretty* nil)
         (file (uiop:read-file-string "counter.lisp"))
         (code (subseq file (search "(defcomponent" file))))
    (spinneret:with-html-string
      (:pre (:code
             (cl-ppcre:do-matches-as-strings (token "\"[^\"]*\"|[^\\s()\"]+|[\\s()]+" code)
               (:span :class (cond ((char= #\" (char token 0)) "literal")
                                   ((char= #\: (char token 0)) "keyword")
                                   ((member token '("defcomponent" "defaction" "with-transaction"
                                                    "spinneret:with-html-string" "incf") :test #'equal)
                                    "operator"))
                 token)))))))

(defun insert-html (html marker value)
  (let ((at (search marker html)))
    (unless at (error "Missing template marker: ~A" marker))
    (concatenate 'string (subseq html 0 at) value (subseq html (+ at (length marker))))))

(defparameter *template*
  (insert-html (uiop:read-file-string "index.html") "<!-- source -->" (example-html)))

(defun home (app session env)
  (declare (ignore app env))
  (let ((body (insert-html *template* "<!-- counter -->" (render (session-component session "counter")))))
    (list 200 '(:content-type "text/html; charset=utf-8" :cache-control "no-store"
                :x-frame-options "DENY" :referrer-policy "no-referrer")
          (list (render-page
                 :title "Fluxion - Live interfaces in Common Lisp"
                 :csrf-token (session-csrf-token session)
                 :head-html "<link rel='icon' href='/static/mark.svg'>
<link rel='stylesheet' href='/static/site.css'>
<meta name='description' content='Build live web interfaces in Common Lisp with reactive cells, CLOS components and server-rendered HTML.'>"
                 :body-html body)))))

;; The site serves the checkout's own brand files and runtime, without
;; copying generated assets into the source tree or mounting the repo.
(defun site-routes (handler)
  (let ((runtime (fluxion.client:client-js-string)))
    (lambda (env)
      (let ((path (getf env :path-info))
            (get-p (eq (getf env :request-method) :get)))
        (cond
          ((and get-p (equal path "/static/fluxion.js"))
           (list 200 '(:content-type "application/javascript; charset=utf-8") (list runtime)))
          ((and get-p (member path '("/static/fluxion-dark.svg" "/static/mark.svg") :test #'equal))
           (list 200 '(:content-type "image/svg+xml")
                 (truename (merge-pathnames (file-namestring path) #p"../brand/"))))
          ((and get-p (equal path "/static/social.png"))
           (list 200 '(:content-type "image/png") (truename "../brand/social.png")))
          ((if get-p
               (member path '("/" "/sse" "/static/site.css" "/static/lattice.svg"
                              "/static/space-grotesk.woff2" "/static/ibm-plex-mono.woff2"
                              "/static/space-grotesk-OFL.txt" "/static/ibm-plex-mono-OFL.txt")
                       :test #'equal)
               (and (eq (getf env :request-method) :post) (equal path "/action/counter/add")))
           (funcall handler env))
          (t '(404 (:content-type "text/plain") ("Not found"))))))))

(defvar *stopping* nil)
(let* ((port (parse-integer (or (uiop:getenv "PORT") "5310")))
       (app (make-fluxion-app :server :hunchentoot :port port :static-dir (truename "static/")
                              :session-cookie-name "fluxion-site-sid" :session-ttl 1800
                              :request-log nil :max-streams 64 :reactive-scope :session)))
  (add-middleware app #'site-routes)
  (register-component-factory app "counter" (lambda () (make-instance 'counter)) :recover t)
  (dolist (signal (list sb-unix:sigint sb-unix:sigterm))
    (sb-sys:enable-interrupt signal
      (lambda (&rest args) (declare (ignore args)) (setf *stopping* t))))
  (unwind-protect
       (progn
         (start app #'home :address "127.0.0.1" :debug nil)
         (format t "~&Fluxion site http://127.0.0.1:~D/~%" port)
         (finish-output)
         (loop until *stopping* do (sleep .2)))
    (stop app)))
