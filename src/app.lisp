;;;; -*- encoding:utf-8 -*-
;;;; Fluxion - Application container, registries, SSE push, health

(in-package #:fluxion.server)

;;; -------------------------------------------------------
;;; Application container
;;; -------------------------------------------------------

(defgeneric app-sessions (app)
  (:documentation "Hash table of active sessions keyed by session-id string."))

(defgeneric app-session-lock (app)
  (:documentation "Lock protecting concurrent access to the session store."))

(defgeneric app-session-ttl (app)
  (:documentation "Session time-to-live in seconds before idle expiry."))

(defgeneric app-reaper-interval (app)
  (:documentation "Seconds between session reaper runs."))

(defgeneric app-handler (app)
  (:documentation "The running Clack handler reference (used for stopping the server)."))

(defgeneric app-server (app)
  (:documentation "Clack server backend keyword (:woo or :hunchentoot)."))

(defgeneric app-started-at (app)
  (:documentation "Universal time when the server was started."))

(defgeneric app-request-log (app)
  (:documentation "When non-nil, every request is logged to *standard-output*."))

(defclass fluxion-app ()
  ((components :initform (make-hash-table :test 'equal)
               :accessor app-components
               :documentation "Registry of global component instances, keyed by component-id.")
   (component-factories :initform (make-hash-table :test 'equal)
                        :accessor app-component-factories
                        :documentation "Factory functions keyed by component-id. Called to create per-session instances.")
   (recovery-policies :initform (make-hash-table :test 'equal)
                      :reader app-recovery-policies)
   (actions    :initform (make-hash-table :test 'equal)
               :accessor app-actions
               :documentation "Registry of action handlers, keyed by URL path string.")
   (sessions   :initform (make-hash-table :test 'equal)
               :accessor app-sessions
               :documentation "Session store, keyed by session-id string.")
   (session-lock :initform (bt:make-lock "fluxion-session-lock")
                 :accessor app-session-lock)
   (session-generation :initform (gensym) :accessor app-session-generation)
   (stream-budget :initarg :stream-budget :initform (make-stream-budget)
                  :reader app-stream-budget)
   (stream-pool :initform nil :accessor app-stream-pool)
   (woo-http-workers :initarg :woo-http-workers :initform nil :reader app-woo-http-workers)
   (woo-stream-workers :initarg :woo-stream-workers :initform 2 :reader app-woo-stream-workers)
   (listen-backlog :initarg :listen-backlog :initform nil :reader app-listen-backlog)
   (max-thread-count :initarg :max-thread-count :initform nil :reader app-max-thread-count)
   (max-accept-count :initarg :max-accept-count :initform nil :reader app-max-accept-count)
   (graph :initform (current-graph) :reader app-graph)
   (reactive-scope :initarg :reactive-scope :initform :shared
                   :reader app-reactive-scope)
   (session-ttl :initarg :session-ttl
                :accessor app-session-ttl
                :initform 3600
                :documentation "Session time-to-live in seconds. Default 1 hour.")
   (session-cookie-name :initarg :session-cookie-name :initform +session-cookie-name+
                        :reader app-session-cookie-name)
   (reaper-thread :initform nil
                  :accessor app-reaper-thread
                  :documentation "Background thread that periodically removes expired sessions.")
   (reaper-stop-flag :initform nil
                     :accessor app-reaper-stop-flag
                     :documentation "When T, the reaper thread exits on its next cycle.")
   (reaper-interval :initarg :reaper-interval
                    :accessor app-reaper-interval
                    :initform 60
                    :documentation "Seconds between session reaper runs. Default 60.")
   (static-dir :initarg :static-dir
               :accessor app-static-dir
               :initform nil
               :documentation "Directory path for serving static files (fluxion.js, etc).")
   (handler    :initform nil
               :accessor app-handler
               :documentation "The running Clack handler (used for stopping).")
   (port       :initarg :port
               :accessor app-port
               :initform 5000)
   (server     :initarg :server
               :accessor app-server
               :initform (default-transport)
               :documentation "Clack server backend. :woo (default) or :hunchentoot.")
   (started-at :initform nil
               :accessor app-started-at
               :documentation "Universal time when the server was started.")
   (request-log :initarg :request-log
                :accessor app-request-log
                :initform t
                :documentation "When non-nil, log every request to *standard-output*.")
   (middleware  :initform nil
               :accessor app-middleware
               :documentation "List of middleware-entry structs applied at start time.")
   (parameter-keys :initarg :parameter-keys
                   :reader app-parameter-keys
                   :initform :keyword
                   :type (member :keyword :string))
   (session-persistence :initarg :session-persistence :initform :manual
                        :reader app-session-persistence)
   (session-store-lock :initform (bt:make-lock "fluxion-session-store")
                       :reader app-session-store-lock)
   (session-store :initarg :session-store
                  :accessor app-session-store
                  :initform (make-instance 'memory-session-store)
                  :documentation "Pluggable session store for persistence. Default is in-memory only."))
  (:documentation "Top-level Fluxion application."))

(defmethod print-object ((app fluxion-app) stream)
  (print-unreadable-object (app stream :type t :identity t)
    (format stream ":~D ~A ~D session~:P"
            (app-port app)
            (string-downcase (symbol-name (app-server app)))
            (hash-table-count (app-sessions app)))))

(defun validate-capacity (server backlog threads accepts streams http-workers)
  (check-type backlog (or null (integer 1 *)))
  (check-type threads (or null (integer 1 *)))
  (check-type accepts (or null (integer 1 *)))
  (check-type streams (or null (integer 0 *)))
  (check-type http-workers (or null (integer 1 *)))
  (when (and http-workers (not (eq server :woo)))
    (error ":WOO-HTTP-WORKERS requires Woo."))
  (when (and backlog (eq server :woo) (> backlog 128))
    (error "Woo supports :LISTEN-BACKLOG up to 128."))
  (when (or threads accepts)
    (unless (eq server :hunchentoot)
      (error ":MAX-THREAD-COUNT and :MAX-ACCEPT-COUNT require Hunchentoot."))
    (unless (and threads accepts (< threads accepts))
      (error "Supply both worker limits, with :MAX-ACCEPT-COUNT > :MAX-THREAD-COUNT.")))
  (when streams
    (let ((workers (or threads (transport-worker-limit server))))
      (when (and workers (>= streams workers))
        (error ":MAX-STREAMS must leave room for actions in ~D ~A threads." workers server)))))

(defun make-fluxion-app (&key (port 5000) static-dir (session-ttl 3600)
                             (session-cookie-name +session-cookie-name+)
                             max-streams listen-backlog max-thread-count max-accept-count
                             woo-http-workers (woo-stream-workers 2)
                             (reactive-scope :shared)
                             (parameter-keys :keyword)
                             (session-store (make-instance 'memory-session-store))
                             (session-persistence :manual)
                             (reaper-interval 60) (server (default-transport)) (request-log t))
  "Create a new Fluxion application instance.
SERVER defaults to :woo unless only the Hunchentoot adapter is loaded.
Woo uses libev for async I/O. Install libev-dev to use it.
MAX-STREAMS caps admitted SSE queues per app (NIL unlimited, 0 disabled).
WOO-HTTP-WORKERS opts into parallel Woo request loops (NIL: backend default).
WOO-STREAM-WORKERS sets the number of shared SSE formatting workers (default 2).
LISTEN-BACKLOG is the requested TCP listen backlog (Woo: 1 to 128).
MAX-THREAD-COUNT and MAX-ACCEPT-COUNT are paired Hunchentoot limits.
Keep MAX-STREAMS below the worker count and the accept count above it.
Omitted transport limits preserve backend defaults.
REQUEST-LOG: when non-nil (default T), logs every request.
REACTIVE-SCOPE: :SHARED uses the application's creation graph (default).
:SESSION selects a fresh graph per session, including restored sessions.
PARAMETER-KEYS: :KEYWORD for legacy actions, :STRING for literal JSON keys.
SESSION-COOKIE-NAME: use distinct names for apps sharing a host, even on different ports.
SESSION-PERSISTENCE :AUTOMATIC restores SESSION-STORE at startup, saves
after request dispatch and collects expired records. Default :MANUAL.
Middleware is added after creation via ADD-MIDDLEWARE."
  (validate-capacity server listen-backlog max-thread-count max-accept-count max-streams
                     woo-http-workers)
  (check-type woo-stream-workers (integer 1 *))
  (check-type reactive-scope (member :shared :session))
  (check-type parameter-keys (member :keyword :string))
  (check-type session-persistence (member :manual :automatic))
  (unless (and (stringp session-cookie-name) (plusp (length session-cookie-name))
               (every (lambda (c) (or (char<= #\a c #\z) (char<= #\A c #\Z)
                                      (char<= #\0 c #\9) (find c "-_.")))
                      session-cookie-name))
    (error "Session cookie names must contain only ASCII letters, digits, hyphens, dots or underscores."))
  (when (and (eq session-persistence :automatic) (typep session-store 'memory-session-store))
    (error "Automatic persistence requires a persistent session store."))
  (make-instance 'fluxion-app :port port :static-dir static-dir
                              :stream-budget (make-stream-budget :limit max-streams)
                              :woo-http-workers woo-http-workers
                              :woo-stream-workers woo-stream-workers
                              :listen-backlog listen-backlog
                              :max-thread-count max-thread-count
                              :max-accept-count max-accept-count
                              :reactive-scope reactive-scope
                              :parameter-keys parameter-keys
                              :session-store session-store
                              :session-persistence session-persistence
                              :session-ttl session-ttl
                              :session-cookie-name (copy-seq session-cookie-name)
                              :reaper-interval reaper-interval
                              :server server
                              :request-log request-log))

;;; -------------------------------------------------------
;;; Component registry
;;; -------------------------------------------------------

(defgeneric register-component (app component)
  (:documentation "Register a global (shared) COMPONENT instance in APP."))

(defmethod register-component ((app fluxion-app) (c component))
  (setf (gethash (component-id c) (app-components app)) c)
  c)

(defgeneric register-component-factory (app id factory-fn &key recover)
  (:documentation "Register a factory function for per-session component creation.
ID is the component-id string. FACTORY-FN is a function of zero arguments
that returns a fresh component instance. RECOVER defaults to NIL. Set it to
T for a public recovery root, or a predicate of (component session) that
authorizes sending its current render on stream open and overflow."))

(defmethod register-component-factory ((app fluxion-app) (id string) factory-fn &key recover)
  (check-type recover (or boolean function))
  (if recover
      (setf (gethash id (app-recovery-policies app)) recover)
      (remhash id (app-recovery-policies app)))
  (setf (gethash id (app-component-factories app)) factory-fn)
  id)

(defgeneric find-component (app id &key session)
  (:documentation "Find a component by ID. Checks session first, then global registry."))

(defmethod find-component ((app fluxion-app) (id string) &key session)
  (or (and session (session-component session id))
      (gethash id (app-components app))))

;;; -------------------------------------------------------
;;; Action registry
;;; -------------------------------------------------------

(defgeneric register-action (app path handler-fn)
  (:documentation
   "Register an action handler function for PATH.
HANDLER-FN is a function of (app env) that should return a list
of SSE events to send, or write directly to an event stream."))

(defmethod register-action ((app fluxion-app) (path string) handler-fn)
  (setf (gethash path (app-actions app)) handler-fn)
  path)

;;; -------------------------------------------------------
;;; SSE streaming
;;; -------------------------------------------------------

(defun sse-headers ()
  "Return standard SSE response headers."
  '(:content-type "text/event-stream"
    :cache-control "no-cache"
    :connection "keep-alive"
    :access-control-allow-origin "*"))

(defun send-event (stream event)
  "Write a single SSE-EVENT to STREAM."
  (write-sse-event event stream))

(defun send-events (stream events)
  "Write a list of SSE-EVENTs to STREAM."
  (dolist (event events)
    (send-event stream event)))

(defun patch (stream component &key (mode "morph"))
  "Convenience: render COMPONENT and write a patch event to STREAM."
  (let ((html (render-to-string component))
        (selector (component-selector component)))
    (send-event stream
                (make-patch-event selector html :mode mode))))

(defun push-events (session events)
  "Publish a batch to every current view. Disconnected pushes advance the
session cursor but are not retained for replay."
  ;; Queue replacement and publication must agree on the cursor boundary.
  (bt:with-lock-held ((session-stream-lock session))
    (unless (session-closed-p session)
      (let ((revision (incf (session-stream-revision session) (length events))))
        (loop for queue being the hash-values of (session-streams session)
              do (enqueue-events queue events revision)))))
  nil)

(defun push-event (session event)
  "Publish one SSE event. Delivery is best effort, not a durable log."
  (push-events session (list event)))

(defmethod component-mounted :after ((collection keyed-collection) (session session))
  (flet ((refresh (&optional ignored)
           (declare (ignore ignored))
           (fluxion.components::refresh-keyed-view
            collection (lambda (event) (push-event session event)))))
    (on-dispose collection
                (lambda ()
                  (bt:with-lock-held ((fluxion.components::collection-lock collection))
                    (setf (fluxion.components::collection-view collection) nil))))
    ;; Subscribe before the initial read, including for shared source cells.
    (make-effect (list (collection-source collection))
                 #'refresh :owner collection)
    (refresh)))

(defgeneric push-component-patch (session component &key mode)
  (:documentation "Re-render COMPONENT and push a patch event to SESSION's SSE stream."))

(defmethod push-component-patch ((session session) (component component)
                                 &key (mode "morph"))
  (with-graph ((session-graph session))
    (mark-dirty component)
    (let ((events (patch-component component :mode mode :force t)))
      (push-events session events))))

;;; -------------------------------------------------------
;;; Session management (app-level)
;;; -------------------------------------------------------

(defun mount-session (app session)
  "Install runtime-only components on a new or restored session."
  (setf (slot-value session 'graph)
        (ecase (app-reactive-scope app)
          (:shared (app-graph app))
          (:session (make-graph))))
  (let ((generation (bt:with-lock-held ((app-session-lock app))
                      (app-session-generation app)))
        (published nil))
    (unless generation (error "Cannot mount a session on a stopped app."))
    (unwind-protect
         (progn
           (with-graph ((session-graph session))
             (maphash (lambda (id factory-fn)
                        (let ((component (funcall factory-fn)))
                          (setf (gethash id (session-components session)) component)
                          (propagate-session component session)
                          (component-mounted component session)))
                      (app-component-factories app)))
           ;; A stop (even followed by a restart) invalidates in-flight mounts.
           (bt:with-lock-held ((app-session-lock app))
             (when (eq generation (app-session-generation app))
               (setf (gethash (session-id session) (app-sessions app)) session
                     published t)))
           (unless published (error "Fluxion stopped during session creation."))
           session)
      (unless published (unmount-session session)))))

(defun stop-app-sessions (app)
  (let ((sessions (bt:with-lock-held ((app-session-lock app))
                    (setf (app-session-generation app) nil)
                    (prog1 (alexandria:hash-table-values (app-sessions app))
                      (clrhash (app-sessions app))))))
    (mapc #'unmount-session sessions)))

(defun restore-sessions (app)
  "Restore active sessions before serving, without remounting existing sessions."
  (let ((store (app-session-store app))
        (ttl (app-session-ttl app))
        (restored 0))
    (store-setup store)
    (gc-sessions store ttl)
    (dolist (session (load-all-sessions store))
      (unless (or (session-expired-p session ttl)
                  (gethash (session-id session) (app-sessions app)))
        (mount-session app session)
        (incf restored)))
    restored))

(defun save-request-session (app session)
  (when (eq :automatic (app-session-persistence app))
    ;; Serialize storage with expiry, without holding the registry during I/O.
    (bt:with-lock-held ((app-session-store-lock app))
      (when (bt:with-lock-held ((app-session-lock app))
              (eq session (gethash (session-id session) (app-sessions app))))
        (store-session (app-session-store app) session)))))

(defun get-or-create-session (app env &key existing-only)
  "Return (values session is-new-p). Creates a new session if needed.
Ensures per-session component instances are created from factories."
  (let ((sid (get-session-id-from-env env (app-session-cookie-name app))))
    (when sid
      (bt:with-lock-held ((app-session-lock app))
        (let ((existing (gethash sid (app-sessions app))))
          (when existing
            (touch-session existing)
            (return-from get-or-create-session (values existing nil)))))))
  (unless existing-only
    (values (mount-session app (make-instance 'session :id (generate-session-id))) t)))

;;; -------------------------------------------------------
;;; Health endpoint
;;; -------------------------------------------------------

(defun app-uptime-seconds (app)
  "Return seconds since the app was started, or 0 if not started."
  (if (app-started-at app)
      (- (get-universal-time) (app-started-at app))
      0))

(defun app-session-count (app)
  "Return the current number of active sessions."
  (hash-table-count (app-sessions app)))

(defun app-sse-connection-count (app)
  "Count live streams, including multiple views of the same session."
  (bt:with-lock-held ((app-session-lock app))
    (loop for session being the hash-values of (app-sessions app)
          sum (session-stream-count session))))

(defun app-capacity (app)
  "Return an alist of configured transport limits and live SSE admission counters.
Missing limits use backend defaults. Counts are per app, not per process."
  (let ((budget (app-stream-budget app)))
    (bt:with-lock-held ((stream-budget-lock budget))
      (let ((limit (stream-budget-limit budget))
            (used (stream-budget-used budget)))
        `((:sse_admitted . ,used)
          (:sse_opens . ,(stream-budget-opens budget))
          (:sse_reconnects . ,(stream-budget-reconnects budget))
          (:sse_error_retries . ,(stream-budget-error-retries budget))
          (:sse_replacements . ,(stream-budget-replacements budget))
          (:sse_disconnects . ,(stream-budget-disconnects budget))
          (:sse_peak . ,(stream-budget-peak budget))
          (:sse_rejected . ,(stream-budget-rejected budget))
          (:sse_overflows . ,(stream-budget-overflows budget))
          ,@(when (app-woo-http-workers app)
              `((:woo_http_workers . ,(app-woo-http-workers app))))
          ,@(when (eq (app-server app) :woo)
              `((:woo_stream_workers . ,(app-woo-stream-workers app))
                (:sse_write_stalls . ,(stream-budget-stalls budget))
                (:sse_write_timeouts . ,(stream-budget-timeouts budget))
                (:sse_dispatch_full . ,(stream-budget-saturated budget))))
          ,@(when limit `((:sse_limit . ,limit) (:sse_available . ,(- limit used))))
          ,@(when (app-listen-backlog app) `((:listen_backlog . ,(app-listen-backlog app))))
          ,@(when (app-max-thread-count app)
              `((:max_thread_count . ,(app-max-thread-count app))
                (:max_accept_count . ,(app-max-accept-count app)))))))))

(defun health-response (app)
  "Return a JSON health check response."
  (let ((uptime (app-uptime-seconds app)))
    (list 200
          '(:content-type "application/json"
            :cache-control "no-cache")
          (list (cl-json:encode-json-to-string
                 `((:status . "ok")
                   (:uptime_seconds . ,uptime)
                   (:uptime_human . ,(format nil "~Dd ~Dh ~Dm ~Ds"
                                             (floor uptime 86400)
                                             (floor (mod uptime 86400) 3600)
                                             (floor (mod uptime 3600) 60)
                                             (mod uptime 60)))
                   (:sessions . ,(app-session-count app))
                   (:sse_connections . ,(app-sse-connection-count app))
                   ,@(app-capacity app)
                   (:server . ,(string-downcase (symbol-name (app-server app))))
                   (:port . ,(app-port app))))))))
