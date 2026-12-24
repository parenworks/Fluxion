;;;; -*- encoding:utf-8 -*-
;;;; Fluxion - Clack handler, request dispatch, static files, start/stop

(in-package #:fluxion.server)

;;; -------------------------------------------------------
;;; Request parsing
;;; -------------------------------------------------------

(defgeneric parse-request-body (env)
  (:documentation "Parse the request body from a Clack ENV as a JSON alist.
Returns NIL if no body or parse failure.
Override or wrap with :around methods for custom content types."))

(defmethod parse-request-body (env)
  (let ((body (read-body-as-string env)))
    (when (and body (plusp (length body)))
      (handler-case
          (cl-json:decode-json-from-string body)
        (error () nil)))))

(defun get-request-path (env)
  "Extract the request path from Clack ENV."
  (getf env :path-info "/"))

(defun get-request-method (env)
  "Extract the request method keyword from Clack ENV."
  (getf env :request-method :get))

(defun action-parameters (app env &key query)
  "Decode JSON, forms and optional query parameters. Body fields win on ASSOC."
  (let* ((literal (eq (app-parameter-keys app) :string))
         (cl-json:*json-identifier-name-to-lisp*
           (if literal #'identity cl-json:*json-identifier-name-to-lisp*))
         (cl-json:*identifier-name-to-key*
           (if literal #'identity cl-json:*identifier-name-to-key*))
         (qs (and query (getf env :query-string))))
    (flet ((fields (pairs)
             (if literal pairs
                 (loop for (key . value) in pairs
                       for name = (funcall cl-json:*json-identifier-name-to-lisp* key)
                       collect (cons (funcall cl-json:*identifier-name-to-key* name)
                                     value)))))
      (append (or (fields (parse-form-body env)) (parse-request-body env))
              (when (and qs (plusp (length qs)))
                (fields (quri:url-decode-params qs)))))))

;;; -------------------------------------------------------
;;; Static file serving
;;; -------------------------------------------------------

(defun serve-static-file (filepath content-type)
  "Serve a static file as a Clack response. A NIL FILEPATH is not found."
  (if (and filepath (uiop:file-exists-p filepath))
      (list 200
            (list :content-type content-type)
            (pathname filepath))
      (list 404
            '(:content-type "text/plain")
            '("Not Found"))))

(defun static-pathname (relative directory)
  "The file that RELATIVE, a decoded URL path, names below DIRECTORY, or NIL.
Refuses empty, . and .. segments, so the result cannot be absolute or leave
DIRECTORY, and characters with a special meaning in Lisp pathnames."
  (let ((segments (uiop:split-string relative :separator "/")))
    (unless (or (some (lambda (segment) (member segment '("" "." "..") :test #'string=)) segments)
                (some (lambda (char) (or (find char "\\*?[]~:") (< (char-code char) 32) (= (char-code char) 127)))
                      relative))
      (merge-pathnames (uiop:parse-unix-namestring relative) directory))))

(defun static-file-handler (app env)
  "Handle static file requests under /static/."
  (let* ((path (get-request-path env))
         (relative (subseq path (length "/static/")))
         (static-dir (or (app-static-dir app)
                         (asdf:system-relative-pathname "fluxion" "static/")))
         (filepath (static-pathname relative static-dir)))
    (serve-static-file filepath (and filepath (guess-content-type filepath)))))

(defun serve-favicon (app)
  "Serve a favicon from the app's static directory.
Searches for favicon.ico, favicon.svg, and favicon.png in order."
  (let ((static-dir (or (app-static-dir app)
                        (asdf:system-relative-pathname "fluxion" "static/"))))
    (loop for (name . ctype) in '(("favicon.ico" . "image/x-icon")
                                   ("favicon.svg" . "image/svg+xml")
                                   ("favicon.png" . "image/png"))
          for path = (merge-pathnames name static-dir)
          when (probe-file path)
            return (list 200 (list :content-type ctype) (pathname path))
          finally (return (list 404 '(:content-type "text/plain") '("Not Found"))))))

(defun guess-content-type (filename)
  "Guess content-type from file extension."
  (let ((ext (pathname-type (pathname filename))))
    (cond
      ((string-equal ext "js")    "application/javascript")
      ((string-equal ext "mjs")   "application/javascript")
      ((string-equal ext "css")   "text/css")
      ((string-equal ext "html")  "text/html")
      ((string-equal ext "json")  "application/json")
      ((string-equal ext "png")   "image/png")
      ((string-equal ext "jpg")   "image/jpeg")
      ((string-equal ext "jpeg")  "image/jpeg")
      ((string-equal ext "gif")   "image/gif")
      ((string-equal ext "svg")   "image/svg+xml")
      ((string-equal ext "ico")   "image/x-icon")
      ((string-equal ext "webp")  "image/webp")
      ((string-equal ext "woff")  "font/woff")
      ((string-equal ext "woff2") "font/woff2")
      ((string-equal ext "ttf")   "font/ttf")
      ((string-equal ext "otf")   "font/otf")
      ((string-equal ext "map")   "application/json")
      ((string-equal ext "xml")   "application/xml")
      ((string-equal ext "txt")   "text/plain")
      (t "application/octet-stream"))))

;;; -------------------------------------------------------
;;; CLOS action dispatch
;;; -------------------------------------------------------

(defun parse-action-path (path)
  "Parse a path like /action/component-id/action-name.
Returns (values component-id action-keyword) or NIL."
  (let ((parts (remove "" (uiop:split-string path :separator "/") :test #'string=)))
    (when (and (= (length parts) 3)
               (string-equal (first parts) "action"))
      (values (second parts)
              (intern (string-upcase (third parts)) :keyword)))))

(defun dispatch-component-action (app path params &key session)
  "Try to dispatch PATH as a CLOS component action.
Returns a Clack response or NIL if the path is not an action route."
  (multiple-value-bind (component-id action-keyword)
      (parse-action-path path)
    (when component-id
      (let ((component (find-component app component-id :session session)))
        (if component
            (handler-case
                (let* ((*pending-events* (list nil))
                       (action-events
                         (with-graph ((if (and session (session-component session component-id))
                                          (session-graph session)
                                          (app-graph app)))
                           (fluxion.cells::with-trace-step (:action component)
                             (handle-action component action-keyword params))))
                       (cell-events (drain-pending-events))
                       (events (if (listp action-events)
                                   (append action-events cell-events)
                                   action-events)))
                  (if (listp events)
                      (list 200
                            (sse-headers)
                            (list (with-output-to-string (s)
                                    (send-events s events))))
                      events))
              (error (e)
                (let ((msg (format nil "Action error: ~A" e)))
                  (list 200
                        (sse-headers)
                        (list (with-output-to-string (s)
                                (send-event s (make-script-event
                                               (format nil "fluxionShowError(~A)"
                                                       (cl-json:encode-json-to-string msg))))))))))
            (list 200
                  (sse-headers)
                  (list (with-output-to-string (s)
                          (send-event s (make-script-event
                                         (format nil "fluxionShowError(~A)"
                                                 (cl-json:encode-json-to-string
                                                  (format nil "Component '~A' not found" component-id)))))))))))))

;;; -------------------------------------------------------
;;; Request logging
;;; -------------------------------------------------------

(defun format-log-timestamp ()
  "Return a timestamp string for log output."
  (multiple-value-bind (sec min hour day month year)
      (decode-universal-time (get-universal-time))
    (format nil "~4,'0D-~2,'0D-~2,'0D ~2,'0D:~2,'0D:~2,'0D"
            year month day hour min sec)))

(defun log-request (method path status elapsed-ms)
  "Log a request in structured format."
  (format t "[~A] ~A ~A ~D ~,1Fms~%"
          (format-log-timestamp)
          method path status elapsed-ms))

;;; -------------------------------------------------------
;;; Stream recovery
;;; -------------------------------------------------------

(defun stream-cursor (env)
  "Return a sync cursor and optional compact-v1 support for this connection."
  (let ((query (getf env :query-string)))
    (when query
      (let ((params (quri:url-decode-params query)))
        (when (equal "1" (cdr (assoc "sync" params :test #'string=)))
          (values (or (cdr (assoc "since" params :test #'string=)) "")
                  (equal "1" (cdr (assoc "compact" params :test #'string=)))))))))

(defun stream-control (type data)
  (format-sse-event (make-instance 'sse-event :type type :data data)))

(defun stream-view (env budget)
  ;; An opaque, document-local routing key, never a session credential.
  (let* ((query (getf env :query-string))
         (params (and query (quri:url-decode-params query)))
         (view (cdr (assoc "view" params :test #'equal))))
    (when (equal "1" (cdr (assoc "retry" params :test #'equal)))
      (bt:with-lock-held ((stream-budget-lock budget))
        (incf (stream-budget-error-retries budget))))
    (when (and (stringp view) (<= 1 (length view) 64) (every #'alphanumericp view))
      view)))

(defun send-stream-text (send text)
  (if (streamp send) (write-string text send) (funcall send text)))

(defun send-stream-event (send event)
  ;; Woo serializes directly into one batch. A streaming Clack writer
  ;; instead consumes one complete event string at a time.
  (if (streamp send)
      (write-sse-event event send)
      (funcall send (format-sse-event event))))

(defun stream-snapshot (app session revision reason &optional send)
  ;; Never infer authorization from a client-supplied selector, a cached
  ;; fragment or membership in the factory registry.
  (let ((*current-session* session)
        (patches nil))
    (with-graph ((session-graph session))
      (maphash (lambda (id policy)
                 (let ((component (session-component session id)))
                   (when (and component (not (disposed-p component))
                              (or (eq t policy) (funcall policy component session)))
                     (push (event-data (make-patch-event (component-selector component)
                                                         (render component)))
                           patches))))
               (app-recovery-policies app)))
    (let ((event (make-instance 'sse-event :type "fluxion-sync"
                  :data `(("revision" . ,revision) ("reason" . ,reason)
                          ("patches" . ,(coerce (nreverse patches) 'vector))))))
      (if send (send-stream-event send event) (format-sse-event event)))))

(defun compact-operation (event)
  ;; Preserve application SSE metadata and custom payloads verbatim.
  (unless (or (event-id event) (event-retry event))
    (let ((data (event-data event)))
      (flet ((field (name) (cdr (assoc name data :test #'equal))))
        (cond
          ((typep event 'fluxion.components::keyed-event)
           (let ((edit (fluxion.components::keyed-event-edit event))
                 (selector (field "selector")) (from (field "from"))
                 (rows (field "rows")) (order (field "order")))
             (cond (edit (vector "e" selector from rows edit))
                   (order (vector "k" selector from rows order))
                   (t (vector "k" selector from rows)))))
          ((and (equal (event-type event) +patch-elements+)
                (alexandria:proper-list-p data) (= (length data) 3)
                (every #'consp data)
                (stringp (field "selector")) (stringp (field "fragment"))
                (stringp (field "mode")))
           (vector "p" (field "selector") (field "fragment") (field "mode"))))))))

(defun compact-batch (events revision)
  "Encode a whole drain or fall back as a unit. Never split a cursor boundary."
  (let ((payload (make-array (1+ (length events)))))
    (setf (aref payload 0) revision)
    (loop for event in events for i from 1
          do (setf (aref payload i)
                   (or (compact-operation event) (return-from compact-batch nil))))
    (make-instance 'sse-event :type "fluxion-batch" :data payload)))

(defun send-stream-batch (app session queue send cursor timeout &optional compact)
  (multiple-value-bind (events revision overflow) (dequeue-all-events queue :timeout timeout)
    (cond
      ((eq-closed-p queue) nil)
      ((null events) (send-stream-text send (format nil ": keepalive~%~%")))
      ((and cursor overflow)
       ;; A suffix of deltas is unsafe on a stale DOM. Never replay commands.
       (stream-snapshot app session revision "overflow" send))
      (t
       (let* ((refresh (member :peer-sync events))
              (updates (if refresh (remove :peer-sync events) events))
              (batch (and updates cursor compact (compact-batch updates revision))))
         (if batch
             (send-stream-event send batch)
             (dolist (event updates) (send-stream-event send event)))
         ;; Never copy the initiating tab's scripts, redirects or private response.
         ;; Coalesce invalidations, then apply the normal recovery policies.
         (cond (refresh (stream-snapshot app session revision "peer" send))
               ((and cursor (not batch))
                (send-stream-event send (make-instance 'sse-event :type "fluxion-cursor"
                                                       :data `(("revision" . ,revision)))))))))))

(defmacro with-stream-handoff ((queue) &body body)
  ;; Setup can unwind before Clack invokes its responder, or before Woo
  ;; starts its writer. Only a successful handoff transfers cleanup.
  (let ((done (gensym)))
    `(let ((,done nil))
       (unwind-protect
            (multiple-value-prog1 (progn ,@body) (setf ,done t))
         (unless ,done (close-event-queue ,queue))))))

(defun stream-response (app session env cursor queue revision compact)
  ;; The queue already exists: pushes during connection follow the snapshot.
  (maphash (lambda (id c)
             (declare (ignore id))
             (ignore-errors (component-connected c session)))
           (session-components session))
  (lambda (responder)
    (with-stream-handoff (queue)
      (let* ((writer (funcall responder
                              '(200 (:content-type "text/event-stream"
                                     :cache-control "no-store"
                                     :x-accel-buffering "no"))))
             (initial cursor)
             (last-touch (get-universal-time))
             (interval (max 1 (floor (app-session-ttl app) 2)))
             (period (min 5 interval)))
        (flet ((batch (send timeout)
                 (when (and (not (eq-closed-p queue))
                            (>= (- (get-universal-time) last-touch) interval))
                   (touch-session session)
                   (save-request-session app session)
                   (setf last-touch (get-universal-time)))
                 (cond ((eq-closed-p queue) nil)
                       (initial
                        (setf initial nil)
                        (stream-snapshot app session revision
                                         (cond ((zerop (length cursor)) "initial")
                                               ((string= cursor (write-to-string revision)) "reconnect")
                                               (t "gap"))
                                         send))
                       (t (send-stream-batch app session queue send cursor timeout compact)))))
          (serve-stream (app-server app) app env queue writer #'batch cursor period))))))

(defmethod serve-stream (backend app env queue writer batch initial-p period)
  ;; Blocking Clack transports finalize the response when the request returns.
  (unwind-protect
       (handler-case
           (loop until (eq-closed-p queue) do (funcall batch writer period))
         (stream-error () nil)
         (error (e)
           (when (app-request-log app)
             (format *error-output* "~&Fluxion stream stopped: ~A~%" e))))
    (close-event-queue queue)
    (ignore-errors (funcall writer nil :close t))))

(defun open-session-stream (app env)
  (multiple-value-bind (cursor compact) (stream-cursor env)
    (start-session-stream app env cursor compact)))

(defun start-session-stream (app env cursor compact)
  (let* ((existing (get-or-create-session app env :existing-only t))
         (session (or existing (unless cursor
                                 (make-instance 'session :id (generate-session-id)))))
         (*current-session* session))
    (unless session
      (return-from start-session-stream
        (list 200 '(:content-type "text/event-stream" :cache-control "no-store")
              (list (stream-control "fluxion-expired" '(("reason" . "expired")))))))
    (multiple-value-bind (queue revision)
        (install-event-queue session (app-stream-budget app)
                             (and cursor (stream-view env (app-stream-budget app)))
                             (plusp (length cursor)))
      (unless queue
        (return-from start-session-stream
          '(503 (:content-type "text/plain" :cache-control "no-store" :retry-after "1"
                 :connection "close")
            ("Fluxion stream capacity reached"))))
      (with-stream-handoff (queue)
        (unless existing (mount-session app session))
        (with-graph ((session-graph session))
          (prog1 (stream-response app session env cursor queue revision compact)
            (save-request-session app session)))))))

(defun revisioned-response (session response env)
  ;; POST and EventSource travel on independent connections. A snapshot
  ;; begun before this response must not overwrite the newly applied edit.
  (let* ((headers (getf env :headers))
         (origin (and headers (gethash "x-fluxion-view" headers)))
         (revision
           (bt:with-lock-held ((session-stream-lock session))
             (let ((next (incf (session-stream-revision session))))
               (maphash (lambda (view queue)
                          (when (and origin view (not (equal view origin)))
                            (enqueue-event queue :peer-sync next)))
                        (session-streams session))
               next))))
    (list (first response)
          (list* :x-fluxion-revision (write-to-string revision) (second response))
          (third response))))

;;; -------------------------------------------------------
;;; Main Clack application handler
;;; -------------------------------------------------------

(defun make-clack-app (app page-handler)
  "Build a Clack application function for APP.
PAGE-HANDLER is a function of (app session env) that returns the initial
HTML page response."
  (when (eq :automatic (app-session-persistence app))
    (restore-sessions app))
  (lambda (env)
    (let ((path (get-request-path env))
          (method (get-request-method env))
          (start-time (get-internal-real-time)))
      (flet ((finish-request (response)
               (when (and (app-request-log app) (listp response))
                 (let ((elapsed-ms (* 1000.0
                                      (/ (- (get-internal-real-time) start-time)
                                         (float internal-time-units-per-second)))))
                   (log-request method path (first response) elapsed-ms)))
               response))
        (cond
          ;; Health check (no session needed)
          ((and (eq method :get) (string= path "/health"))
           (finish-request (health-response app)))

          ;; Static files (no session needed)
          ((alexandria:starts-with-subseq "/static/" path)
           (finish-request (static-file-handler app env)))

          ;; Favicon (check static dir for common favicon files)
          ((string= path "/favicon.ico")
           (finish-request (serve-favicon app)))

          ((and (eq method :get) (string= path "/sse"))
           (finish-request (open-session-stream app env)))

          ;; Everything else needs a session
          (t
           (multiple-value-bind (session new-session-p)
               (get-or-create-session app env)
             (let ((*current-session* session))
               (flet ((dispatch ()
                      (with-graph ((session-graph session))
                       (cond
                       ;; All POST routes require a valid CSRF token
                       ((and (eq method :post)
                             (not (csrf-valid-p session env)))
                        (csrf-rejection-response))

                       ;; CLOS component actions (POST /action/component-id/action-name)
                       ((and (eq method :post)
                             (alexandria:starts-with-subseq "/action/" path))
                        (let ((params (action-parameters app env :query t)))
                          (or (dispatch-component-action app path params :session session)
                              (list 404
                                    '(:content-type "text/plain")
                                    '("Action not found")))))

                       ;; Legacy registered action endpoints
                       ((and (eq method :post)
                             (gethash path (app-actions app)))
                        (let ((action-fn (gethash path (app-actions app)))
                              (params (action-parameters app env)))
                          (handler-case
                              (let ((events (funcall action-fn app params)))
                                (if (listp events)
                                    (list 200
                                          (sse-headers)
                                          (list (with-output-to-string (s)
                                                  (send-events s events))))
                                    events))
                            (error (e)
                              (let ((msg (format nil "Action error: ~A" e)))
                                (list 200
                                      (sse-headers)
                                      (list (with-output-to-string (s)
                                              (send-event s (make-script-event
                                                             (format nil "fluxionShowError(~A)"
                                                                     (cl-json:encode-json-to-string msg))))))))))))

                       ;; Default: serve the page
                       (t
                        (funcall page-handler app session env))))))
                 ;; Serialize read-modify-write actions and their revision numbers,
                 ;; not the lifetime of a stream or the response writer.
                 (let ((response
                         (if (eq method :post)
                             (bt:with-lock-held ((session-action-lock session))
                               (let ((result (dispatch)))
                                 (if (and (listp result) (eql 200 (first result))
                                          (plusp (hash-table-count (app-recovery-policies app))))
                                     (revisioned-response session result env)
                                     result)))
                             (dispatch))))
                   (save-request-session app session)
                   (finish-request
                    (if (and new-session-p (listp response))
                        (set-session-cookie response session (app-session-cookie-name app))
                        response))))))))))))

;;; -------------------------------------------------------
;;; Start / Stop
;;; -------------------------------------------------------

(defmethod open-transport (backend app handler address debug)
  (clack:clackup handler :port (app-port app) :address address :debug debug :server backend))

(defgeneric start (app page-handler &key)
  (:documentation "Start the Fluxion application server. FLUXION-APP accepts
:PORT and :SERVER overrides, :ADDRESS (default 127.0.0.1) and :DEBUG (default T)."))

(defmethod start ((app fluxion-app) page-handler &key (port nil port-supplied-p)
                                                      (server nil server-supplied-p)
                                                      (address "127.0.0.1")
                                                      (debug t))
  (when (app-handler app) (error "Fluxion app is already running."))
  (ensure-transport (if server-supplied-p server (app-server app)))
  (validate-capacity (if server-supplied-p server (app-server app))
                     (app-listen-backlog app) (app-max-thread-count app)
                     (app-max-accept-count app) (stream-budget-limit (app-stream-budget app))
                     (app-woo-http-workers app))
  (when port-supplied-p
    (setf (app-port app) port))
  (when server-supplied-p
    (setf (app-server app) server))
  (bt:with-lock-held ((app-session-lock app))
    (unless (app-session-generation app)
      (setf (app-session-generation app) (gensym))))
  (setf (app-started-at app) (get-universal-time))
  (let ((clack-app (wrap-handler (make-clack-app app page-handler) app)))
    (handler-case
        (progn
          (setf (app-handler app)
                (open-transport (app-server app) app clack-app address debug))
          (start-session-reaper app)
          app)
      (error (e)
        (close-transport (app-server app) app (app-handler app))
        (setf (app-handler app) nil)
        (error e)))))

(defgeneric stop (app)
  (:documentation "Stop the server, close streams and dispose live session components.
Does not delete stored session records or dispose caller-owned global components."))

(defmethod stop ((app fluxion-app))
  (stop-session-reaper app)
  (stop-app-sessions app)
  (when (app-handler app)
    (close-transport (app-server app) app (app-handler app))
    (setf (app-handler app) nil))
  app)
