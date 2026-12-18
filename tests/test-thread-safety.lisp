;;;; -*- encoding:utf-8 -*-
;;;; Fluxion tests - Thread safety for the cell graph
;;;;
;;;; These tests verify that concurrent reads and writes to cells
;;;; produce correct results under contention.

(in-package #:fluxion.tests)

(in-suite thread-safety-suite)

(test independent-graph-progress
  "An unrelated update must finish while the first graph is still settling."
  (let* ((entered (bt:make-semaphore))
         (release (bt:make-semaphore))
         (finished (bt:make-semaphore))
         (slow (fluxion:make-cell 0))
         (fast (fluxion:with-graph ((fluxion:make-graph)) (fluxion:make-cell 0)))
         (derived (fluxion:make-computed
                   (lambda ()
                     (when (plusp (fluxion:cell-value slow))
                       (bt:signal-semaphore entered)
                       (bt:wait-on-semaphore release))
                     (1+ (fluxion:cell-value slow)))))
         (worker (bt:make-thread (lambda () (setf (fluxion:cell-value slow) 1))))
         (other nil))
    (unwind-protect
         (progn
           (is (bt:wait-on-semaphore entered :timeout 5))
           (setf other (bt:make-thread
                        (lambda ()
                          (setf (fluxion:cell-value fast) 42)
                          (bt:signal-semaphore finished))))
           (is (bt:wait-on-semaphore finished :timeout 5)))
      (bt:signal-semaphore release)
      (bt:join-thread worker)
      (when other (bt:join-thread other)))
    (is (= 2 (fluxion:cell-value derived)))
    (is (= 42 (fluxion:cell-value fast)))))

(test cross-graph-boundaries
  "Reject a second lock before mutation or attaching partially installed edges."
  (let* ((home (fluxion:current-graph))
         (graph (fluxion:make-graph))
         (source (fluxion:with-graph (graph) (fluxion:make-cell 0)))
         (foreign (fluxion:make-cell 10))
         (observed nil))
    (signals fluxion:graph-mismatch
      (fluxion:make-computed (lambda () (fluxion:cell-value source))))
    (signals fluxion:graph-mismatch
      (fluxion:make-propagator :inputs (list source) :fn #'identity :outputs (list foreign)))
    (signals fluxion:graph-mismatch
      (fluxion:watch source #'list :target foreign))
    (is (null (fluxion.cells:cell-watchers source)))
    (fluxion:with-graph (graph)
      (fluxion:with-transaction
        (signals fluxion:graph-mismatch (setf (fluxion:cell-value foreign) 99))
        (signals fluxion:graph-mismatch (fx:cell-snapshot foreign))
        (signals fluxion:graph-mismatch (fx:graph-epoch home))
        (signals fluxion:graph-mismatch (fluxion:with-graph (home) (fluxion:with-transaction nil)))
        (setf (fluxion:cell-value source) 1)))
    (is (= 10 (fluxion:cell-value foreign)))
    (fluxion:watch source (lambda (new old)
                            (push (list (fluxion:current-graph) new old) observed)))
    (setf (fluxion:cell-value source) 2)
    (is (equal (list (list graph 2 1)) observed))
    (is (eq home (fluxion:current-graph)))))

(test nondefault-graph-contention
  "Worker threads explicitly select the same graph for read-modify-write."
  (let* ((graph (fluxion:make-graph))
         (source (fluxion:with-graph (graph) (fluxion:make-cell 0)))
         (output (fluxion:with-graph (graph) (fluxion:make-cell 0)))
         (link (fluxion:make-propagator :inputs (list source)
                                       :outputs (list output) :fn #'1+)))
    (is (eq graph (fluxion:graph-of link)))
    (let ((workers (loop repeat 4 collect
                     (bt:make-thread
                      (lambda ()
                        (fluxion:with-graph (graph)
                          (loop repeat 500 do
                            (fluxion:with-transaction (incf (fluxion:cell-value source))))))))))
      (mapc #'bt:join-thread workers))
    (is (= 2001 (fluxion:cell-value output)))
    (is (= 2001 (fx:graph-epoch graph)))
    (is (= 2000 (fx:cell-version source)))
    (is (= (fx:cell-changed-at source) (fx:cell-changed-at output)))
    (fluxion:remove-propagator link)
    (setf (fluxion:cell-value source) 0)
    (is (= 2001 (fluxion:cell-value output)))))

(test dynamic-foreign-dependency
  "A branch switch cannot silently rewire to a cell from another graph."
  (let* ((other (fluxion:with-graph ((fluxion:make-graph)) (fluxion:make-cell 8)))
         (local (fluxion:make-cell 4))
         (switch (fluxion:make-cell nil))
         (value (fluxion:make-computed
                 (lambda ()
                   (fluxion:cell-value (if (fluxion:cell-value switch) other local))))))
    (signals fluxion:graph-mismatch (setf (fluxion:cell-value switch) t))
    (is (null (fluxion.cells:cell-watchers other)))
    ;; Transactions do not roll back the source. Restore a valid branch.
    (setf (fluxion:cell-value switch) nil
          (fluxion:cell-value local) 12)
    (is (= 12 (fluxion:cell-value value)))))

;;; -------------------------------------------------------
;;; Helpers
;;; -------------------------------------------------------

(defun make-threads (n fn)
  "Spawn N threads each running FN. Returns a list of threads."
  (loop for i below n
        collect (bt:make-thread (lambda () (funcall fn))
                                :name (format nil "test-thread-~D" i))))

(defun join-all (threads)
  "Join all threads and return."
  (dolist (th threads)
    (bt:join-thread th)))

;;; -------------------------------------------------------
;;; Tests
;;; -------------------------------------------------------

(test concurrent-writers-single-cell
  "Multiple threads writing to one cell should not corrupt state."
  (let ((c (fluxion.cells:make-cell 0 :name "counter"))
        (n-threads 8)
        (n-writes 1000))
    (let ((threads
            (loop for i below n-threads
                  collect (bt:make-thread
                           (lambda ()
                             (dotimes (_ n-writes)
                               (fluxion.cells:with-cell-lock
                                 (let ((v (fluxion.cells:cell-value c)))
                                   (setf (fluxion.cells:cell-value c) (1+ v))))))
                           :name (format nil "writer-~D" i)))))
      (join-all threads))
    (is (= (* n-threads n-writes) (fluxion.cells:cell-value c)))))

(test concurrent-writers-with-transaction
  "Multiple threads using with-transaction on the same cell."
  (let ((c (fluxion.cells:make-cell 0 :name "tx-counter"))
        (n-threads 8)
        (n-writes 500))
    (let ((threads
            (loop for i below n-threads
                  collect (bt:make-thread
                           (lambda ()
                             (dotimes (_ n-writes)
                               (fluxion.cells:with-transaction
                                 (let ((v (fluxion.cells:cell-value c)))
                                   (setf (fluxion.cells:cell-value c) (1+ v))))))
                           :name (format nil "tx-writer-~D" i)))))
      (join-all threads))
    (is (= (* n-threads n-writes) (fluxion.cells:cell-value c)))))

(test concurrent-read-write
  "Readers never see a partially updated state."
  (let ((a (fluxion.cells:make-cell 0 :name "a"))
        (b (fluxion.cells:make-cell 0 :name "b"))
        (bad-reads (list 0))
        (stop-flag (list nil))
        (n-writes 2000))
    ;; Writer: always sets a and b to the same value inside a transaction
    (let ((writer (bt:make-thread
                   (lambda ()
                     (dotimes (i n-writes)
                       (fluxion.cells:with-transaction
                         (setf (fluxion.cells:cell-value a) i)
                         (setf (fluxion.cells:cell-value b) i)))
                     (setf (car stop-flag) t))
                   :name "writer"))
          ;; Reader: checks a == b under the lock
          (readers (loop for r below 4
                         collect (bt:make-thread
                                  (lambda ()
                                    (loop until (car stop-flag) do
                                      (fluxion.cells:with-cell-lock
                                        (let ((va (slot-value a 'fluxion.cells::value))
                                              (vb (slot-value b 'fluxion.cells::value)))
                                          (unless (= va vb)
                                            (incf (car bad-reads)))))))
                                  :name (format nil "reader-~D" r)))))
      (bt:join-thread writer)
      (join-all readers))
    (is (= 0 (car bad-reads)))))

(test concurrent-watchers-fire-correctly
  "Watchers accumulate the correct total even under concurrent writes."
  (let ((c (fluxion.cells:make-cell 0 :name "watched" :test (constantly nil)))
        (fire-count (list 0))
        (lock (bt:make-lock "fire-lock"))
        (n-threads 4)
        (n-writes 500))
    (fluxion.cells:watch c
      (lambda (new old)
        (declare (ignore new old))
        (bt:with-lock-held (lock)
          (incf (car fire-count)))))
    (let ((threads
            (loop for i below n-threads
                  collect (bt:make-thread
                           (lambda ()
                             (dotimes (j n-writes)
                               (setf (fluxion.cells:cell-value c) j)))
                           :name (format nil "watcher-writer-~D" i)))))
      (join-all threads))
    (is (= (* n-threads n-writes) (car fire-count)))))

(test concurrent-computed-cell
  "Computed cells recompute correctly under concurrent source writes."
  (let* ((a (fluxion.cells:make-cell 0 :name "src-a"))
         (b (fluxion.cells:make-cell 0 :name "src-b"))
         (sum (fluxion.cells:make-computed
               (lambda ()
                 (+ (fluxion.cells:cell-value a)
                    (fluxion.cells:cell-value b)))
               :name "sum"))
         (n-writes 1000))
    (declare (ignore sum))
    ;; Two threads writing to a and b respectively
    (let ((t1 (bt:make-thread
               (lambda ()
                 (dotimes (i n-writes)
                   (setf (fluxion.cells:cell-value a) i)))
               :name "src-a-writer"))
          (t2 (bt:make-thread
               (lambda ()
                 (dotimes (i n-writes)
                   (setf (fluxion.cells:cell-value b) i)))
               :name "src-b-writer")))
      (bt:join-thread t1)
      (bt:join-thread t2))
    ;; After both finish, sum must equal a + b
    (is (= (+ (fluxion.cells:cell-value a)
              (fluxion.cells:cell-value b))
            (fluxion.cells:cell-value sum)))))

(test concurrent-transaction-isolation
  "Computed cells derived from multiple sources see consistent state
even when multiple threads write to the sources concurrently.
Exercise dependency tracking and transaction isolation together."
  (let* ((a (fluxion.cells:make-cell 0 :name "iso-a"))
         (b (fluxion.cells:make-cell 0 :name "iso-b"))
         (diff (fluxion.cells:make-computed
                (lambda ()
                  (- (fluxion.cells:cell-value a)
                     (fluxion.cells:cell-value b)))
                :name "diff"))
         (mismatches (list 0))
         (lock (bt:make-lock "mismatch-lock")))
    ;; Watch the computed cell: it should always be 0 after a transaction
    ;; that sets a and b to the same value
    (fluxion.cells:watch diff
      (lambda (new old)
        (declare (ignore old))
        (unless (zerop new)
          (bt:with-lock-held (lock)
            (incf (car mismatches))))))
    ;; Two threads each set a=v, b=v inside a transaction
    (let ((threads
            (loop for t-id below 2
                  collect (bt:make-thread
                           (lambda ()
                             (dotimes (i 500)
                               (let ((v (+ (* t-id 1000) i)))
                                 (fluxion.cells:with-transaction
                                   (setf (fluxion.cells:cell-value a) v)
                                   (setf (fluxion.cells:cell-value b) v)))))
                           :name (format nil "iso-writer-~D" t-id)))))
      (join-all threads))
    (is (= 0 (car mismatches)))))

(test watch-unwatch-under-contention
  "Adding and removing watchers while other threads write doesn't crash."
  (let ((c (fluxion.cells:make-cell 0 :name "churn" :test (constantly nil)))
        (n-cycles 200))
    ;; Writer thread
    (let ((writer (bt:make-thread
                   (lambda ()
                     (dotimes (i (* n-cycles 5))
                       (setf (fluxion.cells:cell-value c) i)))
                   :name "churn-writer"))
          ;; Watcher churn thread
          (churner (bt:make-thread
                    (lambda ()
                      (dotimes (_ n-cycles)
                        (let ((w (fluxion.cells:watch c
                                   (lambda (n o) (declare (ignore n o))))))
                          (fluxion.cells:unwatch c w))))
                    :name "watcher-churner")))
      (bt:join-thread writer)
      (bt:join-thread churner))
    ;; If we get here without crashing, the test passes
    (is (numberp (fluxion.cells:cell-value c)))))
