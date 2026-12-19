(in-package #:cl-user)

;; LOAD-ASD alone can lose to an older checkout in ASDF's source registry
;; when Quicklisp resolves a secondary system such as fluxion/client.
(defun prefer-local-system (name root)
  (let ((directory (truename (uiop:ensure-directory-pathname root))))
    (push directory asdf:*central-registry*)
    (unless (and (probe-file (merge-pathnames (format nil "~A.asd" name) directory))
                 (equal directory (truename (asdf:system-source-directory name))))
      (error "Could not load ~A from ~A" name directory))))

(when (uiop:getenv "FLUXION_ROOT")
  (prefer-local-system "fluxion" (uiop:getenv "FLUXION_ROOT")))
(prefer-local-system "fieldnotes" "./")

(defun load-app-system (system)
  (if (find-package :quicklisp)
      (uiop:symbol-call :quicklisp :quickload system)
      (asdf:load-system system)))

(defparameter *output*
  (truename (format nil "dist/~A/" (uiop:getenv "FIELDNOTES_APP"))))

(defun assets ()
  (load-app-system "fluxion/client")
  (uiop:symbol-call :fluxion.client :build-client
                    :output-path (merge-pathnames "static/fluxion.js" *output*)))

(defun launch (build)
  (let ((board (equal (uiop:getenv "FIELDNOTES_APP") "board")))
    (load-app-system (if board "fieldnotes/board" "fieldnotes"))
    (let ((entry (symbol-function (find-symbol "MAIN" (if board :fieldnotes.board :fieldnotes)))))
      (if build
          (sb-ext:save-lisp-and-die (merge-pathnames "server" *output*) :executable t
            :save-runtime-options t
            :toplevel (lambda ()
                        (sb-ext:disable-debugger)
                        (with-simple-restart (abort "Exit Fieldnotes")
                          (funcall entry (merge-pathnames "static/" (uiop:pathname-directory-pathname
                                                                     sb-ext:*runtime-pathname*)))
                          (sb-ext:exit :code 0))
                        (sb-ext:exit :code 1)))
          (funcall entry (merge-pathnames "static/" *output*))))))
