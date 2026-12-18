;;;; Invoked only by tools/test-outbox, with a fresh private /tmp.

(defpackage #:fluxion.outbox.recovery
  (:use #:cl)
  (:local-nicknames (#:db #:fluxion.db) (#:rdb #:fluxion.rdb) (#:outbox #:fluxion.outbox)))
(in-package #:fluxion.outbox.recovery)

(defun receive (key topic payload attempt)
  (assert (and (string= key "42") (string= topic "created") (string= payload "sample")))
  ;; The recipient commits its receipt and its effect together.
  (db:with-transaction ()
    (when (rdb:sql "INSERT INTO receipts (event_key) VALUES (?)
                    ON CONFLICT (event_key) DO NOTHING RETURNING event_key" key)
      (db:insert "effects" (list (cons "payload" payload)))))
  (ecase attempt
    (1 (sb-ext:exit :code 42 :abort t))
    (2 (assert (string= "recover" (uiop:getenv "FLUXION_OUTBOX_TEST"))))))

(let ((stage (uiop:getenv "FLUXION_OUTBOX_TEST")))
  (assert (member stage '("commit" "receive" "recover") :test #'string=))
  (db:with-connection ((fluxion.db.sqlite:make-sqlite-backend :database "/tmp/outbox.db"))
    (outbox:install)
    (cond
      ((string= stage "commit")
       (db:create "items" '((name :text)))
       (db:create "effects" '((payload :text)))
       (rdb:sql-execute "CREATE TABLE receipts (event_key TEXT PRIMARY KEY)")
       (db:with-transaction ()
         (db:insert "items" '(("name" . "sample")))
         (outbox:enqueue "tasks" "42" "created" "sample")
         (db:after-commit (lambda () (sb-ext:exit :code 41 :abort t)))))
      ((string= stage "receive")
       (assert (= 1 (db:count "items" (db:query :all))))
       (assert (= 1 (outbox:pending-count "tasks")))
       (outbox:deliver-next "tasks" #'receive :lease-seconds 2))
      (t
       (assert (= 1 (outbox:pending-count "tasks")))
       (assert (= 1 (db:count "effects" (db:query :all))))
       (assert (loop repeat 60
                     thereis (eq :delivered (outbox:deliver-next "tasks" #'receive))
                     do (sleep 0.1)))
       (assert (zerop (outbox:pending-count "tasks")))
       (assert (= 1 (db:count "items" (db:query :all))))
       (assert (= 1 (db:count "effects" (db:query :all))))))))
