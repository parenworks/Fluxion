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
   (graph :initform (current-graph) :reader app-graph)
   (reactive-scope :initarg :reactive-scope :initform :shared
                   :reader app-reactive-scope)
   (session-ttl :initarg :session-ttl
                :accessor app-session-ttl
                :initform 3600
                :documentation "Session time-to-live in seconds. Default 1 hour.")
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
               :initform :woo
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

(defun make-fluxion-app (&key (port 5000) static-dir (session-ttl 3600)
                             (reactive-scope :shared)
                             (parameter-keys :keyword)
                             (session-store (make-instance 'memory-session-store))
                             (session-persistence :manual)
                             (reaper-interval 60) (server :woo) (request-log t))
  "Create a new Fluxion application instance.
SERVER is the Clack backend: :woo (default) or :hunchentoot.
Woo uses libev for async I/O. Install libev-dev to use it.
REQUEST-LOG: when non-nil (default T), logs every request.
REACTIVE-SCOPE: :SHARED uses the application's creation graph (default).
:SESSION selects a fresh graph per session, including restored sessions.
PARAMETER-KEYS: :KEYWORD for legacy actions, :STRING for literal JSON keys.
SESSION-PERSISTENCE :AUTOMATIC restores SESSION-STORE at startup, saves
after request dispatch and collects expired records. Default :MANUAL.
Middleware is added after creation via ADD-MIDDLEWARE."
  (check-type reactive-scope (member :shared :session))
  (check-type parameter-keys (member :keyword :string))
  (check-type session-persistence (member :manual :automatic))
  (when (and (eq session-persistence :automatic) (typep session-store 'memory-session-store))
    (error "Automatic persistence requires a persistent session store."))
  (make-instance 'fluxion-app :port port :static-dir static-dir
                              :reactive-scope reactive-scope
                              :parameter-keys parameter-keys
                              :session-store session-store
                              :session-persistence session-persistence
                              :session-ttl session-ttl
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
  "Publish a batch to the current stream. Disconnected pushes advance the
session cursor but are not retained for replay."
  ;; Queue replacement and publication must agree on the cursor boundary.
  (bt:with-lock-held ((session-stream-lock session))
    (unless (session-closed-p session)
      (let ((queue (session-event-queue session)))
        (dolist (event events)
          (let ((revision (incf (session-stream-revision session))))
            (when queue (enqueue-event queue event revision))))))))

(defun push-event (session event)
  "Publish one SSE event. Delivery is best effort, not a durable log."
  (push-events session (list event)))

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
  (let ((sid (get-session-id-from-env env)))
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
  "Return the number of sessions with active (not closed) event queues."
  (let ((count 0))
    (bt:with-lock-held ((app-session-lock app))
      (maphash (lambda (sid session)
                 (declare (ignore sid))
                 (let ((q (session-event-queue session)))
                   (when (and q (not (eq-closed-p q)))
                     (incf count))))
               (app-sessions app)))
    count))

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
                   (:server . ,(string-downcase (symbol-name (app-server app))))
                   (:port . ,(app-port app))))))))
