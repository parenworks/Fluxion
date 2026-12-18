;;;; Build only inside tools/benchmark-images. Never start the application here.
(in-package #:fluxion.compare)

(defun image-main ()
  (with-simple-restart (abort "Exit the board fixture")
    (run-board)
    (sb-ext:exit :code 0))
  (sb-ext:exit :code 1))

(let ((kind (uiop:getenv "FX_IMAGE")))
  (assert (member kind '("core" "executable" "compressed" "clean") :test #'equal))
  (assert (not (find-package :parenscript)))
  (when (equal kind "clean")
    ;; This fixture has no runtime system discovery or ASDF-relative assets.
    (setf asdf:*central-registry* nil)
    (asdf:clear-configuration)
    (asdf/system-registry:clear-registered-systems))
  (sb-ext:save-lisp-and-die (format nil "/tmp/images/~A" kind)
                            :toplevel #'image-main
                            :executable (not (equal kind "core"))
                            :compression (equal kind "compressed")))
