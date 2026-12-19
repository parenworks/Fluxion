;;;; Load the same package set for generation, release checks and API comparisons.
(require :asdf)
(push (truename "./") asdf:*central-registry*)
(dolist (name '("fluxion" "fluxion/client" "fluxion/db-sqlite" "fluxion/db-reactive"
                "fluxion/db-kairos" "fluxion/outbox" "fluxion/config" "fluxion/api"
                "fluxion/db-pg" "fluxion/rdb" "fluxion/session-db" "fluxion/user"
                "fluxion/auth" "fluxion/ban" "fluxion/rate" "fluxion/cache"
                "fluxion/mail" "fluxion/profile" "fluxion/hooks" "fluxion/log" "fluxion/migrate"))
  (asdf:load-system name))
(assert (equal (truename "./") (truename (asdf:system-source-directory "fluxion"))))
(load "tools/generate-docs.lisp")

(in-package #:fluxion.docs)

(defun public-exports ()
  "Sorted external names, including re-exports, for cross-revision comparisons."
  (let (names)
    (dolist (package (list-all-packages))
      (let ((name (package-name package)))
        (when (and (not (equal name "FLUXION.DOCS"))
                   (or (equal name "FLUXION") (uiop:string-prefix-p "FLUXION." name)))
          (do-external-symbols (symbol package)
            (push (format nil "~A:~A" name (symbol-name symbol)) names)))))
    (sort names #'string<)))

(defun check-reference ()
  (dolist (name *packages-to-document*) (assert (find-package name)))
  (dolist (entry (public-exports))
    (let ((name (subseq entry 0 (position #\: entry))))
      (unless (member name *packages-to-document* :test #'equal)
        (error "Package ~A missing from the public reference." name))))
  (unless (equal (generate-to-string)
                 (uiop:read-file-string (asdf:system-relative-pathname "fluxion" "API.org")))
    (error "Stale API.org. Run just docs and review the diff."))
  (format t "~&PASS: API.org matches ~D documented packages.~%" (length *packages-to-document*)))
