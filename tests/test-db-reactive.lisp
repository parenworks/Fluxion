(in-package #:fluxion.db.tests)
(in-suite :db-contract-suite)

(defun item-count ()
  (db:count "test_items" (db:query :all)))

(defun projection-contract ()
  (create-test-collection)
  (db:create "test_users" '((name :text)))
  (cells:with-graph ((cells:make-graph))
    (let* ((reads 0) (observed nil)
           (items (rq:make-reactive-query (lambda () (incf reads) (item-count))
                                          :depends-on '("test_items")))
           (users (rq:make-reactive-query
                   (lambda () (db:count "test_users" (db:query :all)))
                   :depends-on '("test_users")))
           (pair (cells:make-computed
                  (lambda () (list (cells:cell-value items) (cells:cell-value users))))))
      (cells:watch pair (lambda (new old) (declare (ignore old)) (push new observed)))
      (signals error
        (db:with-transaction ()
          (db:insert "test_items" '(("name" . "cancelled")))
          (db:invalidate-queries)
          (error "rollback")))
      (is (= 1 reads))
      (is (= 0 (item-count)))
      (db:with-transaction ()
        (db:insert "test_items" '(("name" . "first")))
        (db:insert "test_items" '(("name" . "second")))
        (db:insert "test_users" '(("name" . "Alice")))
        (is (null observed))
        (db:after-commit (lambda () (is (equal '((2 1)) observed)))))
      (is (= 2 reads))
      (is (= 1 (cells:graph-epoch)))
      (db:insert "test_users" '(("name" . "Bob")))
      (is (= 2 reads))
      (db:update "test_items" (db:query :all) '(("name" . "renamed")))
      (is (= 3 reads))
      (is (= 1 (cells:cell-version items)))
      (is (equal '((2 2) (2 1)) observed))
      (db:remove "test_items" (db:query :all))
      (is (equal '(0 2) (cells:cell-value pair)))
      (cells:dispose users)
      (cells:dispose items))))

(test sqlite-projection-contract
  (with-test-db (projection-contract)))

(test trace-only-committed-projections
  (with-test-db
    (create-test-collection)
    (let ((query (rq:make-reactive-query #'item-count :depends-on '("test_items"))))
      (unwind-protect
           (cells:with-reactive-trace (log)
             (signals error
               (db:with-transaction ()
                 (db:insert "test_items" '(("name" . "rollback")))
                 (error "abort")))
             (db:with-transaction ()
               (db:insert "test_items" '(("name" . "first")))
               (db:insert "test_items" '(("name" . "second")))
               (is (null (cells:trace-events log))))
             (let ((events (cells:trace-events log)))
               (is (equal '(:projection :write) (mapcar (lambda (e) (getf e :kind)) events)))
               (is (equal '(1) (getf (second events) :causes))))
             (is (= 2 (cells:cell-value query))))
        (cells:dispose query)))))

(test projection-lifetime-and-graph-isolation
  (with-test-db
    (create-test-collection)
    (let* ((owner (cells:make-resource-scope))
           (graph (cells:make-graph))
           (query (cells:with-graph (graph)
                    (rq:make-reactive-query #'item-count :owner owner)))
           (other (rq:make-reactive-query #'item-count))
           (cells:*pending-events* (list nil)))
      (cells:watch query (lambda (new old)
                           (declare (ignore old))
                           (cells:collect-event new)))
      (db:insert "test_items" '(("name" . "one")))
      (is (= 1 (cells:cell-value query) (cells:cell-value other)))
      (is (null (cells:drain-pending-events)))
      (is (eq graph (cells:graph-of query)))
      (signals error (db:with-transaction () (rq:refresh-query query)))
      (signals error (db:with-transaction () (rq:make-reactive-query #'item-count)))
      (signals error (cells:with-transaction (rq:refresh-query query)))
      (cells:dispose owner)
      (is (cells:disposed-p query))
      (signals error (rq:make-reactive-query #'item-count :owner owner))
      (db:empty "test_items")
      (is (= 1 (cells:cell-value query)))
      (is (= 0 (cells:cell-value other)))
      (db:disconnect db:*backend*)
      (is (cells:disposed-p other)))))

(defclass item-badge (fx:component)
  ((total :accessor badge-total))
  (:default-initargs :id "items"))

(defmethod fx:component-mounted ((badge item-badge) session)
  (let ((id (fluxion.server:session-id session)))
    (setf (badge-total badge)
          (rq:make-reactive-query
           (lambda () (db:count "test_items" (db:query (:= name id))))
           :depends-on '("test_items") :owner badge))
    (cells:make-effect (list (badge-total badge))
                       (lambda (total)
                         (declare (ignore total))
                         (fx:push-component-patch session badge))
                       :owner badge)))

(defmethod fx:render ((badge item-badge))
  (format nil "<b id=\"items\">~D</b>" (cells:cell-value (badge-total badge))))

(test projection-session-delivery
  (with-test-db
    (create-test-collection)
    (let ((app (fx:make-fluxion-app :reactive-scope :session)))
      (fx:register-component-factory app "items" (lambda () (make-instance 'item-badge)))
      (flet ((mount (id)
               (fluxion.server::mount-session app (make-instance 'fx:session :id id))))
        (let* ((a (mount "a")) (b (mount "b"))
               (qa (fluxion.server:ensure-event-queue a))
               (qb (fluxion.server:ensure-event-queue b))
               (total (badge-total (fx:session-component a "items"))))
          (unwind-protect
               (progn
                 (db:with-transaction ()
                   (db:insert "test_items" '(("name" . "a")))
                   (db:insert "test_items" '(("name" . "a")))
                   (is (null (fluxion.server::dequeue-all-events qa :timeout 0))))
                 (let ((events (fluxion.server::dequeue-all-events qa :timeout 0)))
                   (is (= 1 (length events)))
                   (is (equal "<b id=\"items\">2</b>"
                              (cdr (assoc "fragment" (fluxion.protocol:event-data (first events))
                                          :test #'string=)))))
                 (is (null (fluxion.server::dequeue-all-events qb :timeout 0))))
            (fluxion.server::stop-app-sessions app))
          (is (cells:disposed-p total)))))))

(test projection-read-failure-after-commit
  (with-test-db
    (create-test-collection)
    (let* ((fail nil) (hook nil) (failed-reads 0)
           (query (rq:make-reactive-query
                   (lambda () (when fail (error "read failed")) (item-count))))
           (healthy (rq:make-reactive-query #'item-count)))
      (signals error (rq:make-reactive-query
                      (lambda () (incf failed-reads) (error "initial read failed"))))
      (setf fail t)
      (signals rq:projection-refresh-error
        (db:with-transaction ()
          (db:insert "test_items" '(("name" . "committed")))
          (db:after-commit (lambda () (setf hook t)))))
      (is (eq t hook))
      (is (= 1 (item-count) (cells:cell-value healthy) failed-reads))
      (is (= 0 (cells:cell-value query)))
      (setf fail nil)
      (rq:refresh-query query)
      (is (= 1 (cells:cell-value query))))))

(test projection-external-writer
  (uiop:with-temporary-file (:pathname file :stream stream)
    (close stream)
    (let* ((db:*backend* nil)
           (reader (fluxion.db.sqlite:make-sqlite-backend :database (namestring file)))
           (writer (fluxion.db.sqlite:make-sqlite-backend :database (namestring file))))
      (db:with-connection (reader)
        (create-test-collection)
        (let ((query (rq:make-reactive-query #'item-count :depends-on '("test_items"))))
          (let ((db:*backend* nil))
            (db:with-connection (writer)
              (db:insert "test_items" '(("name" . "external")))))
          (is (zerop (cells:cell-value query)))
          (db:invalidate-queries "test_items")
          (is (= 1 (cells:cell-value query)))
          (fluxion.rdb:sql-execute "INSERT INTO test_items (name) VALUES (?)" "raw")
          (is (= 2 (cells:cell-value query))))))))

(test projection-late-reader
  (with-test-db
    (create-test-collection)
    (let* ((started (bt:make-semaphore)) (resume (bt:make-semaphore))
           (backend db:*backend*)
           (query (rq:make-reactive-query
                   (lambda ()
                     (let ((count (item-count)))
                       (when (= count 1)
                         (bt:signal-semaphore started)
                         (unless (bt:wait-on-semaphore resume :timeout 5)
                           (error "Concurrent writer blocked")))
                       count))))
           (seen nil))
      (cells:watch query (lambda (new old) (declare (ignore old)) (push new seen)))
      (let ((thread (bt:make-thread
                     (lambda ()
                       (let ((db:*backend* backend))
                         (db:with-transaction ()
                           (db:insert "test_items" '(("name" . "slow")))))))))
        (unwind-protect
             (progn
               (is (bt:wait-on-semaphore started :timeout 5))
               (db:insert "test_items" '(("name" . "fast"))))
          (bt:signal-semaphore resume)
          (bt:join-thread thread)))
      (is (= 2 (cells:cell-value query)))
      (is (equal '(2) seen)))))

(test projection-durable-revisions
  (with-test-db
    (let* ((revision 7) (value "current")
           (query (rq:make-reactive-query (lambda () (values value revision)) :versioned t)))
      (setf revision 9)
      (rq:refresh-query query)
      (setf value "stale" revision 8)
      (rq:refresh-query query)
      (is (equal "current" (cells:cell-value query)))
      (is (zerop (cells:cell-version query)))
      (setf value "fresh" revision 10)
      (rq:refresh-query query)
      (is (equal "fresh" (cells:cell-value query))))))

(test projection-overlapping-setup-and-disposal
  (with-test-db
    (create-test-collection)
    (let ((backend db:*backend*) (result nil)
          (started (bt:make-semaphore)) (resume (bt:make-semaphore)))
      (flet ((paused-read ()
               (let ((value (item-count)))
                 (bt:signal-semaphore started)
                 (unless (bt:wait-on-semaphore resume :timeout 5)
                   (error "Timed out waiting to finish projection"))
                 value)))
        (let ((thread (bt:make-thread
                       (lambda ()
                         (setf result (rq:make-reactive-query #'paused-read :backend backend))))))
          (unwind-protect
               (progn
                 (is (bt:wait-on-semaphore started :timeout 5))
                 (db:insert "test_items" '(("name" . "raced initial read")))
                 (bt:signal-semaphore resume)
                 ;; Setup must reread rather than install its stale initial value.
                 (is (bt:wait-on-semaphore started :timeout 5)))
            (bt:signal-semaphore resume)
            (bt:join-thread thread)))
        (is (= 1 (cells:cell-value result)))
        (let ((thread (bt:make-thread
                       (lambda ()
                         (let ((db:*backend* backend))
                           (db:insert "test_items" '(("name" . "after disposal"))))))))
          (unwind-protect
               (progn
                 (is (bt:wait-on-semaphore started :timeout 5))
                 (cells:dispose result))
            (bt:signal-semaphore resume)
            (bt:join-thread thread)))
        (is (= 1 (cells:cell-value result)))
        (is (= 2 (item-count)))))))

(test sqlite-projection-cannot-see-uncommitted-writes
  (with-test-db
    (create-test-collection)
    (let* ((backend db:*backend*) (worker nil) (attempt (bt:make-semaphore))
           (query (rq:make-reactive-query #'item-count)))
      (unwind-protect
           (catch 'abort
             (db:with-transaction ()
               (db:insert "test_items" '(("name" . "not committed")))
               (setf worker
                     (bt:make-thread
                      (lambda ()
                        (let ((db:*backend* backend))
                          (bt:signal-semaphore attempt)
                          (rq:refresh-query query)))))
               (is (bt:wait-on-semaphore attempt :timeout 5))
               (throw 'abort nil)))
        (when worker (bt:join-thread worker)))
      (is (zerop (cells:cell-version query)))
      (is (zerop (cells:cell-value query))))))
