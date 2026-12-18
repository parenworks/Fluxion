(in-package #:fluxion.db.tests)
(in-suite :db-contract-suite)

(defun outbox-contract ()
  (outbox:install)
  (create-test-collection)
  (signals error (outbox:enqueue "tasks" "a" "created" "first"))
  (signals error
    (db:with-transaction ()
      (db:insert "test_items" '(("name" . "rolled back")))
      (outbox:enqueue "tasks" "a" "created" "rollback")
      (error "rollback")))
  (is (= 0 (outbox:pending-count "tasks")))
  (is (= 0 (item-count)))
  (let ((first-seq nil) (seen nil))
    (db:with-transaction ()
      (db:insert "test_items" '(("name" . "committed")))
      (multiple-value-bind (seq new) (outbox:enqueue "tasks" "a" "created" "first")
        (is (plusp seq))
        (is-true new)
        (setf first-seq seq))
      (is (< first-seq (outbox:enqueue "tasks" "b" "changed" "second's ?")))
      (outbox:enqueue "audit" "a" "created" "")
      (signals error (outbox:deliver-next "tasks" #'list)))
    (outbox:install)
    (is (= 2 (outbox:pending-count "tasks")))
    (signals outbox:event-key-conflict
      (db:with-transaction ()
        (db:insert "test_items" '(("name" . "different")))
        (outbox:enqueue "tasks" "a" "created" "different")))
    (is (= 1 (item-count)))
    (flet ((accept (&rest args) (push args seen)))
      (signals error
        (outbox:deliver-next "tasks" (lambda (&rest args)
                                        (push args seen)
                                        (error "receiver unavailable"))
                             :retry-seconds 600))
      (is (null (outbox:deliver-next "tasks" #'accept)))
      (is (eq :delivered (outbox:deliver-next "audit" #'accept)))
      ;; Advance the failed head to eligibility without a timing-dependent sleep.
      (fluxion.rdb:sql "UPDATE fluxion_outbox SET available_at = 0
                        WHERE stream = 'tasks' AND event_key = 'a' RETURNING seq")
      (is (eq :delivered (outbox:deliver-next "tasks" #'accept)))
      (is (eq :delivered (outbox:deliver-next "tasks" #'accept)))
      (is (equal '(("a" "created" "first" 1) ("a" "created" "" 1)
                   ("a" "created" "first" 2) ("b" "changed" "second's ?" 1))
                 (reverse seen)))
      (is (equal (list first-seq nil)
                 (multiple-value-list
                  (db:with-transaction () (outbox:enqueue "tasks" "a" "created" "first")))))
      (is (null (outbox:deliver-next "tasks" #'accept)))
      (is (= 0 (outbox:pending-count "tasks"))))))

(test sqlite-outbox-contract
  (with-test-db (outbox-contract)))

(test sqlite-outbox-pins-backend-across-default-change
  ;; Start without a thread-local binding, as an application using CONNECT
  ;; at startup would. Restore the process default even on a failed check.
  (let ((previous db:*backend*)
        (a (fluxion.db.sqlite:make-sqlite-backend))
        (b (fluxion.db.sqlite:make-sqlite-backend)))
    (unwind-protect
         (progn
           (db:connect a)
           (create-test-collection)
           (outbox:install)
           (catch 'rollback
             (db:with-transaction ()
               (outbox:enqueue "tasks" "1" "created" "message")
               (bt:join-thread
                (bt:make-thread (lambda () (db:connect b) (create-test-collection))))
               (is (eq a (db:current-backend)))
               (db:insert "test_items" '(("name" . "rolled back")))
               (throw 'rollback nil)))
           (let ((db:*backend* a))
             (is (zerop (item-count)))
             (is (zerop (outbox:pending-count "tasks"))))
           (let ((db:*backend* b))
             (is (zerop (item-count)))))
      (db:disconnect b)
      (db:disconnect a)
      (setf db:*backend* previous))))

(defun outbox-concurrent-delivery ()
  (outbox:install)
  (db:with-transaction ()
    (outbox:enqueue "slow" "1" "created" "first")
    (outbox:enqueue "slow" "2" "created" "second")
    (outbox:enqueue "fast" "1" "created" "independent"))
  (let* ((backend db:*backend*)
         (started (bt:make-semaphore))
         (resume (bt:make-semaphore))
         (worker
           (bt:make-thread
            (lambda ()
              (let ((db:*backend* backend))
                (handler-case
                    (outbox:deliver-next
                     "slow" (lambda (&rest args)
                              (declare (ignore args))
                              (bt:signal-semaphore started)
                              (unless (bt:wait-on-semaphore resume :timeout 5)
                                (error "Worker held the backend lock during delivery"))))
                  (error (e) e)))))))
    (unwind-protect
         (progn
           (is (bt:wait-on-semaphore started :timeout 5))
           (is (null (outbox:deliver-next "slow" #'list)))
           (is (eq :delivered (outbox:deliver-next "fast" #'list))))
      (bt:signal-semaphore resume)
      (is (eq :delivered (bt:join-thread worker))))
    (is (eq :delivered
            (outbox:deliver-next "slow" (lambda (key &rest ignored)
                                           (declare (ignore ignored))
                                           (is (string= key "2"))))))))

(test sqlite-outbox-independent-streams
  (with-test-db (outbox-concurrent-delivery)))

(defun outbox-lease-contract (other)
  (outbox:install)
  (db:with-transaction () (outbox:enqueue "lease" "key" "test" "message"))
  (let ((attempts nil))
    (flet ((take-over (key topic payload attempt)
             (declare (ignore key topic payload))
             (push attempt attempts)
             (let ((db:*backend* other))
               (is (null (outbox:deliver-next "lease" #'list)))
               (fluxion.rdb:sql "UPDATE fluxion_outbox SET available_at = 0
                                 WHERE stream = 'lease' RETURNING seq")
               (signals error
                 (outbox:deliver-next "lease"
                                      (lambda (k kind body n)
                                        (declare (ignore k kind body))
                                        (push n attempts)
                                        (error "newer worker failed"))
                                      :retry-seconds 0)))))
      (is (eq :superseded (outbox:deliver-next "lease" #'take-over))))
    (is (= 1 (outbox:pending-count "lease")))
    (is (eq :delivered (outbox:deliver-next "lease"
                                             (lambda (k kind body n)
                                               (declare (ignore k kind body))
                                               (push n attempts)))))
    (is (equal '(3 2 1) attempts))))

(test sqlite-outbox-lease-fencing
  (uiop:with-temporary-file (:pathname path :stream file)
    (close file)
    (let ((db:*backend* nil)
          (first (fluxion.db.sqlite:make-sqlite-backend :database (namestring path)))
          (second (fluxion.db.sqlite:make-sqlite-backend :database (namestring path))))
      (db:with-connection (first)
        (db:with-connection (second)
          (let ((db:*backend* first))
            (outbox-lease-contract second)))))))

(test outbox-survives-failed-after-commit
  (with-test-db
    (outbox:install)
    (create-test-collection)
    (let* ((reads 0)
           (query (rq:make-reactive-query (lambda () (incf reads) (item-count)))))
      (unwind-protect
           (progn
             (signals error
               (db:with-transaction ()
                 (db:insert "test_items" '(("name" . "committed")))
                 (outbox:enqueue "task" "id" "created" "value")
                 (db:after-commit (lambda () (error "failed after commit")))))
             (is (= 1 (cells:cell-value query)))
             (is (eq :delivered (outbox:deliver-next "task" #'list)))
             (is (= 2 reads)))
        (cells:dispose query)))))
