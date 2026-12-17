;;;; Only invoked by tools/test-postgres inside a private network namespace.
(require :asdf)
(assert (equal "disposable" (uiop:getenv "FLUXION_TEST_CLUSTER")))
(push #p"/tmp/strata/" asdf:*central-registry*)
(asdf:load-system "strata-tests")
(assert (equal (truename "/tmp/strata/") (truename (asdf:system-source-directory "strata"))))
(assert (equal (truename "./") (truename (asdf:system-source-directory "fluxion"))))

;; Supply the fixture backend explicitly. No developer database, VAPID
;; key generation, external notifications or background jobs are needed.
(let ((strata.app:*db-backend*
        (fluxion.db.postgresql:make-postgresql-backend
         :host "127.0.0.1" :port 55432 :user "postgres" :database "strata_test")))
  (fluxion.db:connect strata.app:*db-backend*)
  (unwind-protect
       (progn
         (strata.auth:setup-user-tables)
         (strata.migrations:ensure-schema)
         (unless (every #'identity
                        (mapcar #'fiveam:run!
                                '(strata.tests::strata-model-tests
                                  strata.tests::strata-api-tests
                                  strata.tests::strata-mcp-tests)))
           (error "Strata compatibility check failed.")))
    (fluxion.db:disconnect strata.app:*db-backend*)))
