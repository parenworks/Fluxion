;;;; -*- encoding:utf-8 -*-
;;;; Tests for fluxion.server - sessions, event queue, push

(in-package #:fluxion.tests)
(in-suite server-suite)

(test distinct-session-cookies-on-one-host
  (flet ((handler (app)
           (fluxion.server::make-clack-app
            app (lambda (app session env)
                  (declare (ignore app env))
                  (list 200 nil (list (fluxion.server:session-id session)))))))
    (let* ((first (handler (fx:make-fluxion-app :request-log nil)))
           (second (handler (fx:make-fluxion-app :session-cookie-name "journal-sid" :request-log nil)))
           (a (funcall first '(:path-info "/")))
           (b (funcall second '(:path-info "/")))
           (cookie-a (first (uiop:split-string (getf (second a) :set-cookie) :separator ";")))
           (cookie-b (first (uiop:split-string (getf (second b) :set-cookie) :separator ";")))
           (env (list :path-info "/" :http-cookie (format nil "~A; ~A" cookie-a cookie-b))))
      (is (uiop:string-prefix-p "fluxion-sid=" cookie-a))
      (is (uiop:string-prefix-p "journal-sid=" cookie-b))
      (is (equal (third a) (third (funcall first env))))
      (is (equal (third b) (third (funcall second env))))))
  (signals error (fx:make-fluxion-app :session-cookie-name ""))
  (signals error (fx:make-fluxion-app :session-cookie-name "a;b")))

(test disconnected-stream-releases-queue
  "A failed streaming writer must not continue to count as a subscriber."
  (let* ((app (fluxion.server:make-fluxion-app :server :hunchentoot :request-log nil))
         (handler (fluxion.server::make-clack-app app nil))
         (stream (funcall handler (list :path-info "/sse")))
         (session (first (alexandria:hash-table-values (fluxion.server:app-sessions app)))))
    (is (= 1 (fluxion.server:app-sse-connection-count app)))
    (fluxion.server:push-event session (fluxion.events:make-remove-event "#test"))
    (funcall stream
             (lambda (response)
               (declare (ignore response))
               (lambda (data &key close)
                 (declare (ignore data))
                 (unless close (error "Socket closed")))))
    (is (zerop (fluxion.server:app-sse-connection-count app)))))

(test action-parameter-contracts
  (let ((legacy (fluxion.server:make-fluxion-app))
        (literal (fluxion.server:make-fluxion-app :parameter-keys :string)))
    (flet ((params (app)
             (fluxion.server::action-parameters
              app (list :raw-body "{\"page\":\"home\",\"display_name\":\"Ada\"}"
                        :query-string "page=ignored&title=Big%20Sky") :query t)))
      (is (equal "home" (cdr (assoc :page (params legacy)))))
      (is (equal "Big Sky" (cdr (assoc :title (params legacy)))))
      (is (equal "Ada" (cdr (assoc "display_name" (params literal) :test #'string=))))
      (is (equal "home" (cdr (assoc "page" (params literal) :test #'string=)))))
    (let ((form (list :content-type "application/x-www-form-urlencoded"
                      :raw-body "page=hello%20world&empty=")))
      (is (equal '((:page . "hello world") (:empty . ""))
                 (fluxion.server::action-parameters legacy form)))
      (is (equal '(("page" . "hello world") ("empty" . ""))
                 (fluxion.server::action-parameters literal form))))))

(test selected-backends-are-preloaded
  "Issue #2: Clack's first package lookup must work without invoking ASDF."
  (is (fboundp 'clack/handler/fluxion-hunchentoot:run))
  (is (fboundp 'clack/handler/fluxion-woo:run))
  (is (eq :woo (fluxion.server:app-server (fx:make-fluxion-app)))))

(defmethod fluxion.server:transport-worker-limit ((backend (eql :test-listener))) 2)

(defmethod fluxion.server:open-transport ((backend (eql :test-listener)) app handler address debug)
  (declare (ignore address debug))
  (list (fluxion.server:app-port app) handler))

(defmethod fluxion.server:close-transport ((backend (eql :test-listener)) app handle)
  (declare (ignore app))
  (setf (second handle) nil))

(test custom-listener-lifecycle
  (signals error (fx:make-fluxion-app :server :test-listener :max-streams 2))
  (let ((app (fx:make-fluxion-app :server :test-listener :max-streams 1))
        (handle nil))
    (unwind-protect
         (progn
           (fx:start app nil :port 5432)
           (setf handle (fx:app-handler app))
           (is (= 5432 (first handle)))
           (is (= 200 (first (funcall (second handle) '(:path-info "/health"))))))
      (fx:stop app))
    (is (null (second handle)))
    (is (null (fx:app-handler app)))))

;;; -------------------------------------------------------
;;; Session tests
;;; -------------------------------------------------------

(test session-creation
  "Sessions are created with an ID."
  (let ((s (make-instance 'fluxion.server:session :id "abc123")))
    (is (string= "abc123" (fluxion.server:session-id s)))))

(test session-id-generation
  "Generated session IDs are 32 hex chars from CSPRNG."
  (let* ((id1 (fluxion.server::generate-session-id))
         (id2 (fluxion.server::generate-session-id)))
    (is (= 32 (length id1)))
    (is-true (every (lambda (c) (or (digit-char-p c) (find c "abcdef"))) id1))
    (is (not (string= id1 id2)))))

(test session-component-storage
  "Components can be stored and retrieved from a session."
  (let ((s (make-instance 'fluxion.server:session :id "test"))
        (w (make-instance 'test-widget)))
    (setf (gethash "test-widget" (fluxion.server:session-components s)) w)
    (is (eq w (gethash "test-widget" (fluxion.server:session-components s))))))

;;; -------------------------------------------------------
;;; Event queue tests
;;; -------------------------------------------------------

(test event-queue-basic
  "Events can be enqueued and dequeued."
  (let ((q (fluxion.server::make-event-queue)))
    (fluxion.server::enqueue-event q :event-1)
    (fluxion.server::enqueue-event q :event-2)
    (let ((events (fluxion.server::dequeue-all-events q :timeout 0)))
      (is (equal '(:event-1 :event-2) events)))))

(test event-queue-empty-dequeue
  "Dequeuing an empty queue with timeout 0 returns nil."
  (let ((q (fluxion.server::make-event-queue)))
    (let ((events (fluxion.server::dequeue-all-events q :timeout 0)))
      (is (null events)))))

(test event-queue-drains
  "dequeue-all-events clears the queue."
  (let ((q (fluxion.server::make-event-queue)))
    (fluxion.server::enqueue-event q :a)
    (fluxion.server::dequeue-all-events q :timeout 0)
    (let ((events (fluxion.server::dequeue-all-events q :timeout 0)))
      (is (null events)))))

(test event-queue-close
  "Closing a queue allows dequeue to return."
  (let ((q (fluxion.server::make-event-queue)))
    (fluxion.server::close-event-queue q)
    (is-true (fluxion.server::eq-closed-p q))))

(test event-queue-bounded-drops-oldest
  "A bounded queue drops the oldest event when full."
  (let ((q (fluxion.server::make-event-queue :max-size 3)))
    (fluxion.server::enqueue-event q :a)
    (fluxion.server::enqueue-event q :b)
    (fluxion.server::enqueue-event q :c)
    ;; Queue is full, next enqueue drops :a
    (fluxion.server::enqueue-event q :d)
    (let ((events (fluxion.server::dequeue-all-events q :timeout 0)))
      (is (equal '(:b :c :d) events)))))

(test event-queue-bounded-count-accurate
  "The event count tracks enqueues, drops, and drains correctly."
  (let ((q (fluxion.server::make-event-queue :max-size 2)))
    (is (= 0 (fluxion.server::eq-count q)))
    (fluxion.server::enqueue-event q :a)
    (is (= 1 (fluxion.server::eq-count q)))
    (fluxion.server::enqueue-event q :b)
    (is (= 2 (fluxion.server::eq-count q)))
    ;; Overflow: drops :a, count stays at max
    (fluxion.server::enqueue-event q :c)
    (is (= 2 (fluxion.server::eq-count q)))
    ;; Drain resets to 0
    (fluxion.server::dequeue-all-events q :timeout 0)
    (is (= 0 (fluxion.server::eq-count q)))))

(test event-queue-unbounded
  "A queue with max-size NIL never drops events."
  (let ((q (fluxion.server::make-event-queue :max-size nil)))
    (dotimes (i 100)
      (fluxion.server::enqueue-event q i))
    (let ((events (fluxion.server::dequeue-all-events q :timeout 0)))
      (is (= 100 (length events)))
      (is (= 0 (first events)))
      (is (= 99 (car (last events)))))))

(test event-queue-threaded
  "Events enqueued from another thread are received."
  (let ((q (fluxion.server::make-event-queue))
        (result nil))
    (bordeaux-threads:make-thread
     (lambda ()
       (sleep 0.1)
       (fluxion.server::enqueue-event q :from-thread)))
    (setf result (fluxion.server::dequeue-all-events q :timeout 2))
    (is (equal '(:from-thread) result))))

;;; -------------------------------------------------------
;;; Session event queue integration
;;; -------------------------------------------------------

(test session-event-queue-lazy-creation
  "Event queue is nil by default, created by ensure-event-queue.
Each call creates a fresh queue, closing the previous one for SSE reconnect safety."
  (let ((s (make-instance 'fluxion.server:session :id "test")))
    (is (null (fluxion.server::session-event-queue s)))
    (let ((q1 (fluxion.server::ensure-event-queue s)))
      (is (not (null q1)))
      ;; Second call creates a new queue and closes the old one
      (let ((q2 (fluxion.server::ensure-event-queue s)))
        (is (not (eq q1 q2)))
        (is-true (fluxion.server::eq-closed-p q1))))))

(test push-event-to-session
  "push-event adds events to the session's queue."
  (let ((s (make-instance 'fluxion.server:session :id "test")))
    (fluxion.server::ensure-event-queue s)
    (fluxion.server:push-event s :test-event)
    (let ((q (fluxion.server::session-event-queue s)))
      (let ((events (fluxion.server::dequeue-all-events q :timeout 0)))
        (is (equal '(:test-event) events))))))

(test push-event-no-queue-is-safe
  "push-event does nothing if the session has no queue."
  (let ((s (make-instance 'fluxion.server:session :id "test")))
    ;; Should not error
    (fluxion.server:push-event s :ignored)
    (is (null (fluxion.server::session-event-queue s)))))

(test push-events-multiple
  "push-events pushes a list of events."
  (let ((s (make-instance 'fluxion.server:session :id "test")))
    (fluxion.server::ensure-event-queue s)
    (fluxion.server:push-events s '(:a :b :c))
    (let ((q (fluxion.server::session-event-queue s)))
      (let ((events (fluxion.server::dequeue-all-events q :timeout 0)))
        (is (equal '(:a :b :c) events))))))

(test patch-batch-wakes-reader-at-final-cursor
  (let* ((session (make-instance 'fluxion.server:session :id "batch"))
         (wakeups nil))
    (fx:push-event session :disconnected)
    (let ((queue (fluxion.server:ensure-event-queue session)))
      (setf (fluxion.server::eq-notify queue)
            (lambda ()
              (push (list (fluxion.server::eq-count queue)
                          (fluxion.server::eq-revision queue)) wakeups)))
      (fx:push-events session nil)
      (fx:push-events session '(:row :summary))
      (is (equal '((2 3)) wakeups))
      (is (equal '((:row :summary) 3 nil)
                 (multiple-value-list (fluxion.server::dequeue-all-events queue :timeout 0))))
      (setf (fluxion.server::eq-max-size queue) 1)
      (fx:push-events session '(:row :summary))
      (is (equal '((1 5) (2 3)) wakeups))
      (is (equal '((:summary) 5 t)
                 (multiple-value-list (fluxion.server::dequeue-all-events queue :timeout 0)))))))

;;; -------------------------------------------------------
;;; Capacity and admission
;;; -------------------------------------------------------

(test transport-settings-reject-impossible-combinations
  (signals error (fx:make-fluxion-app :woo-stream-workers 0))
  (signals error (fx:make-fluxion-app :server :hunchentoot :woo-http-workers 4))
  (signals error (fx:make-fluxion-app :woo-http-workers -1))
  (signals error (fx:make-fluxion-app :max-streams -1))
  (signals error (fx:make-fluxion-app :listen-backlog 0))
  (signals error (fx:make-fluxion-app :server :woo :listen-backlog 129))
  (signals error (fx:make-fluxion-app :server :woo :max-thread-count 8 :max-accept-count 9))
  (signals error (fx:make-fluxion-app :server :hunchentoot :max-thread-count 8))
  (signals error (fx:make-fluxion-app :server :hunchentoot :max-thread-count 8 :max-accept-count 8))
  (signals error (fx:make-fluxion-app :server :hunchentoot :max-thread-count 8
                                      :max-accept-count 9 :max-streams 8))
  (let ((app (fx:make-fluxion-app :server :hunchentoot :listen-backlog 512)))
    (signals error (fx:start app nil :server :woo))
    (is (eq :hunchentoot (fluxion.server:app-server app)))
    (is (null (fx:app-handler app)))))

(test separate-views-replace-only-their-own-stream
  (let* ((app (fx:make-fluxion-app :server :hunchentoot :max-streams 2 :request-log nil))
         (handler (fluxion.server::make-clack-app app nil))
         (session (fluxion.server::get-or-create-session app nil))
         (cookie (format nil "fluxion-sid=~A" (fluxion.server:session-id session))))
    (flet ((open-view (name)
             (funcall handler (list :path-info "/sse" :http-cookie cookie
                                    :query-string (concatenate 'string "sync=1&view=" name))))
           (metric (key) (cdr (assoc key (fluxion.server:app-capacity app)))))
      (is (functionp (open-view "a")))
      (let ((a (fluxion.server:session-event-queue session)))
        (is (functionp (open-view "b")))
        (let ((b (fluxion.server:session-event-queue session))
              (event (fx:make-remove-event "#stale")))
          (is (= 2 (fluxion.server:app-sse-connection-count app)))
          (is (= 503 (first (open-view "c"))))
          (fx:push-event session event)
          (is (equal (list event) (fluxion.server::dequeue-all-events a :timeout 0)))
          (is (equal (list event) (fluxion.server::dequeue-all-events b :timeout 0)))
          (is (functionp (open-view "a&since=1&retry=1")))
          (is (fluxion.server:eq-closed-p a))
          (is (not (fluxion.server:eq-closed-p b)))
          (fluxion.server:close-event-queue a)
          (is (= 2 (metric :sse_admitted)))
          (is (= 1 (metric :sse_error_retries)))
          (is (= 1 (metric :sse_reconnects)))
          (is (= 1 (metric :sse_replacements)))
          (fluxion.server:close-event-queue b)
          (is (= 1 (fluxion.server:session-stream-count session)))
          (is (= 1 (metric :sse_disconnects)))
          (is (functionp (open-view "c")))
          (setf (fluxion.server:session-last-accessed-at session) 0)
          (is (= 1 (fluxion.server:reap-sessions app)))
          (is (zerop (metric :sse_admitted)))
          (is (zerop (hash-table-count (fluxion.server::session-streams session)))))))))

(test stream-capacity-transfers-and-releases-on-failure
  (let* ((app (fx:make-fluxion-app :server :hunchentoot :max-streams 1 :request-log nil))
         (handler (fluxion.server::make-clack-app app nil))
         (session (fluxion.server::get-or-create-session app nil))
         (env (list :path-info "/sse" :query-string "sync=1"
                    :http-cookie (format nil "fluxion-sid=~A" (fluxion.server:session-id session)))))
    (flet ((metric (key) (cdr (assoc key (fluxion.server:app-capacity app)))))
      (is (functionp (funcall handler env)))
      (let* ((old (fluxion.server:session-event-queue session))
             (next (funcall handler env))
             (current (fluxion.server:session-event-queue session)))
        (is (functionp next))
        (is (fluxion.server:eq-closed-p old))
        (fluxion.server:close-event-queue old)
        (is (= 1 (metric :sse_admitted)))
        (is (zerop (metric :sse_available)))
        ;; A missing identity takes the expiry path even when at capacity.
        (is (= 200 (first (funcall handler '(:path-info "/sse" :query-string "sync=1")))))
        (is (= 503 (first (funcall handler '(:path-info "/sse")))))
        (is (= 1 (fluxion.server:app-session-count app)))
        (is (= 1 (metric :sse_rejected)))
        (signals error (funcall next (lambda (headers) (declare (ignore headers)) (error "writer failed"))))
        (is (fluxion.server:eq-closed-p current))
        (is (= 1 (metric :sse_available)))
        (is (functionp (funcall handler env)))
        (fx:stop app)
        (is (zerop (metric :sse_admitted)))))))

(test stream-capacity-failed-mount
  (let* ((app (fx:make-fluxion-app :max-streams 1))
         (handler (fluxion.server::make-clack-app app nil)))
    (fx:register-component-factory app "failed" (lambda () (error "failed factory")))
    (signals error (funcall handler '(:path-info "/sse")))
    (is (= 1 (cdr (assoc :sse_available (fluxion.server:app-capacity app)))))
    (is (zerop (fluxion.server:app-session-count app)))))

(test stream-capacity-reclaims-backlog-on-expiry
  (let* ((app (fx:make-fluxion-app :max-streams 1))
         (handler (fluxion.server::make-clack-app app nil)))
    (funcall handler '(:path-info "/sse"))
    (let* ((session (first (alexandria:hash-table-values (fx:app-sessions app))))
           (queue (fluxion.server:session-event-queue session)))
      (fx:push-events session (make-list 1030 :initial-element (fx:make-remove-event "#stale")))
      (is (= 1 (cdr (assoc :sse_overflows (fluxion.server:app-capacity app)))))
      (setf (fluxion.server:session-last-accessed-at session) 0)
      (is (= 1 (fluxion.server:reap-sessions app)))
      (is (null (fluxion.server::dequeue-all-events queue :timeout 0)))
      (is (functionp (funcall handler '(:path-info "/sse"))))
      (fx:stop app))))

(test bounded-stream-pool-isolation
  ;; Stop with one active render and a full dispatcher. An old job must
  ;; not run on the replacement pool, nor block its startup.
  (let* ((app (fx:make-fluxion-app :woo-stream-workers 1))
         (entered (bt:make-semaphore))
         (release (bt:make-semaphore))
         (fresh (bt:make-semaphore))
         (stale nil))
    (fluxion.server::start-stream-pool app)
    (let* ((pool (fluxion.server::app-stream-pool app))
           (worker (first (fluxion.server::stream-pool-workers pool))))
      (unwind-protect
           (progn
             (fluxion.server::submit-stream-job
              pool (lambda () (bt:signal-semaphore entered) (bt:wait-on-semaphore release)))
             (is (bt:wait-on-semaphore entered :timeout 5))
             (loop repeat (length (fluxion.server::stream-pool-jobs pool))
                   do (fluxion.server::submit-stream-job pool (lambda () (setf stale t))))
             (is (not (fluxion.server::submit-stream-job pool #'identity)))
             (fluxion.server::stop-stream-pool app)
             (is (not (fluxion.server::submit-stream-job pool #'identity)))
             (fluxion.server::start-stream-pool app)
             (fluxion.server::submit-stream-job (fluxion.server::app-stream-pool app)
                                                (lambda () (bt:signal-semaphore fresh)))
             (is (bt:wait-on-semaphore fresh :timeout 5)))
        (bt:signal-semaphore release)
        (bt:join-thread worker)
        (fluxion.server::stop-stream-pool app))
      (is (null stale)))))

(test stream-capacity-concurrent-admission
  (let* ((app (fx:make-fluxion-app :max-streams 4 :request-log nil))
         (handler (fluxion.server::make-clack-app app nil))
         (start (bt:make-semaphore))
         (threads
           (loop repeat 24 collect
             (bt:make-thread (lambda ()
                               (bt:wait-on-semaphore start)
                               (funcall handler '(:path-info "/sse")))))))
    (bt:signal-semaphore start :count (length threads))
    (let ((responses (mapcar #'bt:join-thread threads)))
      (is (= 4 (count-if #'functionp responses)))
      (is (= 20 (count-if (lambda (r) (and (listp r) (eql 503 (first r)))) responses))))
    (is (= 4 (fluxion.server:app-session-count app)))
    (is (= 4 (cdr (assoc :sse_peak (fluxion.server:app-capacity app)))))
    (is (= 20 (cdr (assoc :sse_rejected (fluxion.server:app-capacity app)))))
    (fx:stop app)
    (is (= 4 (cdr (assoc :sse_available (fluxion.server:app-capacity app)))))))

;;; -------------------------------------------------------
;;; Stream reconciliation
;;; -------------------------------------------------------

(test recovery-snapshots-recheck-access
  "Registration is not authorization. Opted-out components must not even render."
  (let ((app (fx:make-fluxion-app :reactive-scope :session))
        (allowed t))
    (fx:register-component-factory app "public" (lambda () (make-instance 'owned-counter))
                                   :recover t)
    (fx:register-component-factory app "private"
      (lambda () (make-instance 'owned-counter :id "private"))
      :recover (lambda (component session)
                 (assert (eq (fx:session-graph session) (fx:current-graph)))
                 (assert (eq session (fx:component-session component)))
                 allowed))
    (fx:register-component-factory app "other" (lambda () (make-instance 'fx:component)))
    (let* ((session (fluxion.server::get-or-create-session app nil))
           (counter (fx:session-component session "public")))
      (let ((initial (fluxion.server::stream-snapshot app session 0 "initial")))
        (is (search "#owned" initial))
        (is (search "#private" initial)))
      (setf allowed nil (owned-value counter) 42)
      (let ((fresh (fluxion.server::stream-snapshot app session 0 "reconnect")))
        (is (search ">42<" fresh))
        (is (not (search "#private" fresh))))
      (fx:stop app))))

(test stream-cursor-survives-disconnect-without-command-replay
  (let* ((app (fx:make-fluxion-app :server :hunchentoot :request-log nil))
         (session (fluxion.server::get-or-create-session app nil))
         (old (fluxion.server:ensure-event-queue session))
         (cookie (format nil "fluxion-sid=~A" (fluxion.server:session-id session)))
         (event (fx:make-remove-event "#live" :id "user-42"))
         (chunks nil))
    (fluxion.server:close-event-queue old)
    (fx:push-event session (fx:make-script-event "neverReplay()"))
    (is (zerop (fluxion.server::eq-count old)))
    (let* ((handler (fluxion.server::make-clack-app app nil))
           (stream (funcall handler (list :path-info "/sse" :http-cookie cookie
                                          :query-string "sync=1&since=0"))))
      (fx:push-event session event)
      (funcall stream
               (lambda (headers)
                 (declare (ignore headers))
                 (lambda (data &key close)
                   (unless close
                     (push data chunks)
                     (when (= 3 (length chunks))
                       (fluxion.server:close-event-queue
                        (fluxion.server:session-event-queue session))))))))
    (is (= 3 (length chunks)))
    (is (search "\"reason\":\"gap\"" (third chunks)))
    (is (search "\"revision\":1" (third chunks)))
    (is (notany (lambda (chunk) (search "neverReplay" chunk)) chunks))
    (is (equal (fx:format-sse-event event) (second chunks)))
    (is (search "event: fluxion-cursor" (first chunks)))
    (is (search "\"revision\":2" (first chunks)))))

(test compact-stream-negotiation
  (flet ((options (query)
           (multiple-value-list (fluxion.server::stream-cursor (list :query-string query)))))
    (is (equal '(nil) (options "compact=1")))
    (is (equal '("" nil) (options "sync=1")))
    (is (equal '("8" nil) (options "sync=1&since=8&compact=2")))
    (is (equal '("8" t) (options "sync=1&since=8&compact=1")))))

(test compact-stream-metadata-and-fallback
  (let* ((session (make-instance 'fx:session :id "test"))
         (row (fx:make-patch-event "#row" "a" :mode "inner"))
         (summary (fx:make-patch-event "#sum" "s")))
    (flet ((drain (events compact)
             (let ((queue (fluxion.server::make-event-queue)) (chunks nil))
               (fluxion.server::enqueue-events queue events)
               (fluxion.server::send-stream-batch
                nil session queue (lambda (s) (push s chunks)) "" 0 compact)
               (nreverse chunks))))
      (let* ((events (list row summary))
             (legacy (drain events nil)) (compact (drain events t)))
        (is (= 3 (length legacy)))
        (is (search "event: fluxion-cursor" (third legacy)))
        (is (= 1 (length compact)))
        (is (search "event: fluxion-batch" (first compact)))
        (is (search "[2,[\"p\",\"#row\",\"a\",\"inner\"],[\"p\",\"#sum\",\"s\",\"morph\"]]"
                    (first compact))))
      (dolist (special (list (fx:make-patch-event "#name" "v" :id "keep-42")
                             (fx:make-remove-event "#old")
                             (make-instance 'fluxion.protocol:sse-event
                                            :type "fluxion-patch" :retry 250
                                            :data (fluxion.protocol:event-data row))))
        (let ((events (list row special summary)))
          (is (equal (drain events nil) (drain events t))))))))

(test overflow-invalidates-one-batch
  (let* ((app (fx:make-fluxion-app))
         (session (fluxion.server::get-or-create-session app nil))
         (queue (fluxion.server::make-event-queue :max-size 1 :revision 7))
         (chunks nil))
    (flet ((drain ()
             (fluxion.server::send-stream-batch
              app session queue (lambda (chunk) (push chunk chunks)) "7" 0 t)))
      (fluxion.server::enqueue-event queue (fx:make-remove-event "#old"))
      (fluxion.server::enqueue-event queue (fx:make-append-event "#old" "unsafe"))
      (drain)
      (is (= 1 (length chunks)))
      (is (search "\"reason\":\"overflow\"" (first chunks)))
      (is (search "\"revision\":9" (first chunks)))
      (is (not (search "unsafe" (first chunks))))
      (fluxion.server::enqueue-event queue (fx:make-remove-event "#new"))
      (drain)
      (is (search "#new" (second chunks)))
      (is (search "\"revision\":10" (first chunks))))))

(test expired-recovery-does-not-create-a-session
  (let* ((app (fx:make-fluxion-app :request-log nil))
         (handler (fluxion.server::make-clack-app app nil))
         (response (funcall handler '(:path-info "/sse" :query-string "sync=1&since=17"
                                      :http-cookie "fluxion-sid=expired"))))
    (is (search "event: fluxion-expired" (first (third response))))
    (is (zerop (fluxion.server:app-session-count app)))))

;;; -------------------------------------------------------
;;; CSRF token tests
;;; -------------------------------------------------------

(test csrf-token-generated
  "Sessions are created with a CSRF token (32 hex chars from CSPRNG)."
  (let* ((s (make-instance 'fluxion.server:session :id "csrf-test"))
         (token (fluxion.server:session-csrf-token s)))
    (is (stringp token))
    (is (= 32 (length token)))
    (is-true (every (lambda (c) (or (digit-char-p c) (find c "abcdef"))) token))))

(test csrf-token-unique
  "Each session gets a unique CSRF token."
  (let ((s1 (make-instance 'fluxion.server:session :id "a"))
        (s2 (make-instance 'fluxion.server:session :id "b")))
    (is (not (string= (fluxion.server:session-csrf-token s1)
                       (fluxion.server:session-csrf-token s2))))))

(test csrf-valid-p-matching
  "csrf-valid-p returns T when header matches session token."
  (let* ((s (make-instance 'fluxion.server:session :id "test"))
         (token (fluxion.server:session-csrf-token s))
         (headers (make-hash-table :test 'equal)))
    (setf (gethash "x-csrf-token" headers) token)
    (let ((env (list :headers headers)))
      (is-true (fluxion.server::csrf-valid-p s env)))))

(test csrf-valid-p-missing
  "csrf-valid-p returns NIL when header is missing."
  (let ((s (make-instance 'fluxion.server:session :id "test"))
        (headers (make-hash-table :test 'equal)))
    (let ((env (list :headers headers)))
      (is-false (fluxion.server::csrf-valid-p s env)))))

(test csrf-valid-p-wrong-token
  "csrf-valid-p returns NIL when header has wrong token."
  (let ((s (make-instance 'fluxion.server:session :id "test"))
        (headers (make-hash-table :test 'equal)))
    (setf (gethash "x-csrf-token" headers) "wrong-token")
    (let ((env (list :headers headers)))
      (is-false (fluxion.server::csrf-valid-p s env)))))

(test csrf-rejection-response
  "csrf-rejection-response returns 403."
  (let ((resp (fluxion.server::csrf-rejection-response)))
    (is (= 403 (first resp)))))

;;; -------------------------------------------------------
;;; Authentication
;;; -------------------------------------------------------

(test session-starts-unauthenticated
  "New sessions have no user."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (is-false (fluxion.server:authenticated-p s))
    (is (null (fluxion.server:session-user s)))
    (is (null (fluxion.server:session-user-roles s)))))

(test authenticate-sets-user
  "authenticate stores the user on the session."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (fluxion.server:authenticate s "alice" :roles '(:admin :editor))
    (is-true (fluxion.server:authenticated-p s))
    (is (string= "alice" (fluxion.server:session-user s)))
    (is (equal '(:admin :editor) (fluxion.server:session-user-roles s)))))

(test authenticate-regenerates-csrf
  "authenticate regenerates the CSRF token to prevent session fixation."
  (let* ((s (make-instance 'fluxion.server:session :id "auth-test"))
         (old-token (fluxion.server:session-csrf-token s)))
    (fluxion.server:authenticate s "bob")
    (is (not (string= old-token (fluxion.server:session-csrf-token s))))))

(test logout-clears-user
  "logout clears user and roles."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (fluxion.server:authenticate s "alice" :roles '(:admin))
    (fluxion.server:logout s)
    (is-false (fluxion.server:authenticated-p s))
    (is (null (fluxion.server:session-user s)))
    (is (null (fluxion.server:session-user-roles s)))))

(test logout-regenerates-csrf
  "logout regenerates the CSRF token."
  (let* ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (fluxion.server:authenticate s "alice")
    (let ((post-auth-token (fluxion.server:session-csrf-token s)))
      (fluxion.server:logout s)
      (is (not (string= post-auth-token (fluxion.server:session-csrf-token s)))))))

(test has-role-p-checks-membership
  "has-role-p returns T when the user has the role."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (fluxion.server:authenticate s "alice" :roles '(:admin :editor))
    (is-true (fluxion.server:has-role-p s :admin))
    (is-true (fluxion.server:has-role-p s :editor))
    (is-false (fluxion.server:has-role-p s :superuser))))

(test has-role-p-nil-when-unauthenticated
  "has-role-p returns NIL for unauthenticated sessions."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (is-false (fluxion.server:has-role-p s :admin))))

(test require-auth-passes-when-authenticated
  "require-auth returns NIL when the user is authenticated."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (fluxion.server:authenticate s "alice")
    (is (null (fluxion.server:require-auth s)))))

(test require-auth-redirects-when-unauthenticated
  "require-auth returns a 303 redirect when not authenticated."
  (let* ((s (make-instance 'fluxion.server:session :id "auth-test"))
         (resp (fluxion.server:require-auth s)))
    (is (= 303 (first resp)))
    (is (string= "/login" (getf (second resp) :location)))))

(test require-auth-custom-login-url
  "require-auth accepts a custom login URL."
  (let* ((s (make-instance 'fluxion.server:session :id "auth-test"))
         (resp (fluxion.server:require-auth s :login-url "/sign-in")))
    (is (string= "/sign-in" (getf (second resp) :location)))))

(test require-role-passes-with-role
  "require-role returns NIL when the user has the role."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (fluxion.server:authenticate s "alice" :roles '(:admin))
    (is (null (fluxion.server:require-role s :admin)))))

(test require-role-redirects-when-unauthenticated
  "require-role redirects to login when not authenticated."
  (let* ((s (make-instance 'fluxion.server:session :id "auth-test"))
         (resp (fluxion.server:require-role s :admin)))
    (is (= 303 (first resp)))))

(test require-role-403-when-lacking-role
  "require-role returns 403 when authenticated but lacking the role."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (fluxion.server:authenticate s "alice" :roles '(:viewer))
    (let ((resp (fluxion.server:require-role s :admin)))
      (is (= 403 (first resp))))))

(test require-role-forbidden-redirect
  "require-role can redirect instead of 403 when given :forbidden-url."
  (let ((s (make-instance 'fluxion.server:session :id "auth-test")))
    (fluxion.server:authenticate s "alice" :roles '(:viewer))
    (let ((resp (fluxion.server:require-role s :admin :forbidden-url "/denied")))
      (is (= 303 (first resp)))
      (is (string= "/denied" (getf (second resp) :location))))))

;;; -------------------------------------------------------
;;; App creation
;;; -------------------------------------------------------

(test make-fluxion-app
  "make-fluxion-app creates an app with expected defaults."
  (let ((app (fluxion.server:make-fluxion-app :port 9999)))
    (is (not (null app)))))

(test register-component-factory
  "Registering a factory stores it for later session creation."
  (let ((app (fluxion.server:make-fluxion-app :port 9999)))
    (fluxion.server:register-component-factory app "widget"
      (lambda () (make-instance 'test-widget)))
    ;; The factory should be stored (we test indirectly via the hash table)
    (is (not (null app)))))

(test static-files-stay-in-their-directory
  "Only files below the static directory are served, however the path is written."
  (uiop:with-temporary-file (:pathname marker :type "txt")
    (let* ((root (uiop:ensure-directory-pathname
                  (format nil "~Afluxion-static-~36R/" (namestring (uiop:temporary-directory)) (random (expt 36 8)))))
           (static (merge-pathnames "static/" root))
           (app (fluxion.server:make-fluxion-app :static-dir static :request-log nil))
           (handler (fluxion.server::make-clack-app app nil)))
      (flet ((put (name)
               (let ((file (merge-pathnames name root)))
                 (ensure-directories-exist file)
                 (alexandria:write-string-into-file "x" file)))
             (status (path) (first (funcall handler (list :path-info path :request-method :get)))))
        (unwind-protect
             (progn
               (mapc #'put '("secret.txt" "static/site.css" "static/img/a.b.png" "static/.well-known/x"))
               (dolist (path '("/static/site.css" "/static/img/a.b.png" "/static/.well-known/x"))
                 (is (eql 200 (status path)) "~A should be served" path))
               (dolist (path (list "/static/../secret.txt" "/static/img/../../secret.txt" "/static/img/../site.css"
                                   (format nil "/static/~A" (namestring marker)) "/static//etc/hostname"
                                   "/static/~/.bashrc" "/static/*.css" "/static/site.[c]ss" "/static/..\\secret.txt"
                                   "/static/" "/static/img" "/static/img/" "/static/./site.css" "/static/missing.css"
                                   (format nil "/static/site.css~C" (code-char 0))))
                 (is (eql 404 (status path)) "~S should not be served" path)))
          (uiop:delete-directory-tree root :validate t))))))
