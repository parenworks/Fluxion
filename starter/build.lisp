(in-package #:cl-user)

(let ((root (uiop:getenv "FLUXION_ROOT")))
  (when root
    (asdf:load-asd (truename (merge-pathnames "fluxion.asd" (uiop:ensure-directory-pathname root))))))
(asdf:load-asd (truename "fieldnotes.asd"))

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
