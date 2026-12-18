;;;; SBCL/Linux. The bare probe must not require ASDF, JSON or Fluxion.
(in-package #:cl-user)

(defun memory-sample ()
  (let ((heap (sb-kernel:dynamic-usage)) (rss 0) (pss 0) (private 0))
    (with-open-file (in "/proc/self/smaps_rollup")
      (loop for line = (read-line in nil) while line
            for colon = (position #\: line)
            when colon do
              (let ((key (subseq line 0 colon)))
                (flet ((kib () (parse-integer line :start (1+ colon) :junk-allowed t)))
                  (cond ((equal key "Rss") (setf rss (kib)))
                        ((equal key "Pss") (setf pss (kib)))
                        ((member key '("Private_Clean" "Private_Dirty") :test #'equal)
                         (incf private (kib))))))))
    (assert (and (plusp rss) (plusp pss) (plusp private)))
    (list heap rss pss private)))

(defun measure-memory (name work &key (phase "load") (cycle 0) (units 1))
  (let ((start (sb-ext:get-bytes-consed))
        (cpu (get-internal-run-time))
        (gc sb-ext:*gc-run-time*))
    (funcall work)
    (let* ((allocated (- (sb-ext:get-bytes-consed) start))
           (cpu-us (round (* 1000000 (- (get-internal-run-time) cpu)) internal-time-units-per-second))
           (gc-us (round (* 1000000 (- sb-ext:*gc-run-time* gc)) internal-time-units-per-second))
           (before (memory-sample)))
      ;; Report both sides: collecting can fault in previously untouched core pages.
      (sb-ext:gc :full t)
      (let ((after (memory-sample)))
        (format t "~&MEMORY {\"sbcl\":\"~A\",\"round\":~D,\"name\":\"~A\",\"phase\":\"~A\",~
                   \"cycle\":~D,\"units\":~D,\"allocated\":~D,\"cpuUs\":~D,\"gcUs\":~D,~
                   \"before\":[~{~D~^,~}],\"after\":[~{~D~^,~}]}~%"
                (lisp-implementation-version) (parse-integer (sb-ext:posix-getenv "FX_MEMORY_ROUND"))
                name phase cycle units allocated cpu-us gc-us before after)
        (finish-output)))))

(when (equal (sb-ext:posix-getenv "FX_MEMORY") "bare")
  (measure-memory "sbcl" #'values)
  (sb-ext:exit))

(cond
  ((equal (sb-ext:posix-getenv "FX_MEMORY") "stages")
   (measure-memory "asdf" #'values)
   (dolist (system '("fluxion/lattice" "spinneret" "fluxion/core" "clack" "ironclad/core"
                     "fluxion/web" "fluxion/woo" "fluxion/db-sqlite" "fluxion/client"))
     (measure-memory system (lambda () (asdf:load-system system)))))
  (t
   ;; Match the comparison's normal load order without intermediate collections.
   (measure-memory "application"
                   (lambda ()
                     (mapc #'asdf:load-system '("fluxion" "fluxion/client" "fluxion/db-sqlite"))
                     (uiop:symbol-call :fluxion.client :build-client
                                       :output-path #p"/tmp/static/fluxion.js")))
   (load "tools/memory-workloads.lisp")))
