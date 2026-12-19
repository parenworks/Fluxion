;;;; -*- encoding:utf-8 -*-
;;;; Fluxion - Session class and management

(in-package #:fluxion.server)

;;; -------------------------------------------------------
;;; Current session (dynamic variable)
;;; -------------------------------------------------------

(defvar *current-session* nil
  "The session for the current request. Bound during request dispatch.")

;;; -------------------------------------------------------
;;; Session
;;; -------------------------------------------------------

(defgeneric session-id (session)
  (:documentation "Unique session identifier string (used as the cookie value)."))

(defgeneric session-components (session)
  (:documentation "Hash table of component instances for this session, keyed by component-id."))

(defgeneric session-event-queue (session)
  (:documentation "The most recently installed queue. Use session-stream-count for live views."))

(defgeneric session-csrf-token (session)
  (:documentation "The session's CSRF token string. Validated on every POST request."))

(defgeneric session-user (session)
  (:documentation "Application-defined user data. NIL when not authenticated."))

(defgeneric session-user-roles (session)
  (:documentation "List of role keywords for the authenticated user, e.g. (:admin :editor)."))

(defgeneric session-graph (session)
  (:documentation "Runtime graph used by this session's factories and requests."))

(defclass session ()
  ((id              :initarg :id
                    :accessor session-id
                    :type string)
   (graph           :initform (current-graph) :reader session-graph)
   (components      :initform (make-hash-table :test 'equal)
                    :accessor session-components
                    :documentation "Component instances for this session, keyed by component-id.")
   (created-at      :initform (get-universal-time)
                    :accessor session-created-at)
   (last-accessed-at :initform (get-universal-time)
                     :accessor session-last-accessed-at
                     :documentation "Universal time of last request using this session.")
   (event-queue     :initform nil
                    :accessor session-event-queue
                    :documentation "Event queue for persistent SSE push. Created on first /sse connect.")
   (stream-lock :initform (bt:make-lock "fluxion-session-stream") :reader session-stream-lock)
   (streams :initform (make-hash-table :test 'equal) :reader session-streams)
   (action-lock :initform (bt:make-lock "fluxion-session-action") :reader session-action-lock)
   (stream-revision :initform 0 :accessor session-stream-revision)
   (closed :initform nil :accessor session-closed-p)
   (csrf-token      :initform (generate-csrf-token)
                    :accessor session-csrf-token
                    :type string
                    :documentation "Random token for CSRF protection. Validated on every POST.")
   (user            :initform nil
                    :accessor session-user
                    :documentation "Application-defined user data. NIL when not authenticated.")
   (user-roles      :initform nil
                    :accessor session-user-roles
                    :documentation "List of role keywords for the authenticated user, e.g. (:admin :editor)."))
  (:documentation "A per-browser session holding its own component instances."))

(defmethod print-object ((s session) stream)
  (print-unreadable-object (s stream :type t :identity t)
    (format stream "~A ~D component~:P~@[ user=~A~]"
            (session-id s)
            (hash-table-count (session-components s))
            (session-user s))))

;;; -------------------------------------------------------
;;; Session event queue
;;; -------------------------------------------------------

(defun session-stream-count (session)
  "Count open queues across all views of this session."
  (bt:with-lock-held ((session-stream-lock session))
    (loop for queue being the hash-values of (session-streams session)
          count (not (eq-closed-p queue)))))

(defun detach-stream (session view queue budget)
  (bt:with-lock-held ((session-stream-lock session))
    (when (eq queue (gethash view (session-streams session)))
      (remhash view (session-streams session))
      (when budget
        (bt:with-lock-held ((stream-budget-lock budget))
          (incf (stream-budget-disconnects budget)))))))

(defun install-event-queue (session budget &optional view reconnect)
  (bt:with-lock-held ((session-stream-lock session))
    (when (session-closed-p session)
      (error "Cannot reopen a discarded Fluxion session."))
    ;; NIL keeps the original replacement semantics for clients without a view.
    (let* ((old (gethash view (session-streams session)))
           (revision (session-stream-revision session))
           (queue (make-event-queue :revision revision))
           (transfer (and old (retire-event-queue old budget))))
      (when (or transfer (not budget) (reserve-stream budget))
        (when budget
          (bt:with-lock-held ((stream-budget-lock budget))
            (incf (stream-budget-opens budget))
            (when reconnect (incf (stream-budget-reconnects budget)))
            (when transfer (incf (stream-budget-replacements budget)))))
        (setf (eq-budget queue) budget
              (eq-on-close queue) (lambda () (detach-stream session view queue budget))
              (gethash view (session-streams session)) queue
              (session-event-queue session) queue)
        (values queue revision)))))

(defun ensure-event-queue (session)
  "Return a fresh manual event queue, closing the previous one.
Only HTTP streams reserve application capacity."
  (install-event-queue session nil))

(defun unmount-session (session)
  "Close the stream and dispose mounted components outside the registry lock."
  (bt:with-lock-held ((session-stream-lock session))
    (when (session-closed-p session) (return-from unmount-session nil))
    (setf (session-closed-p session) t)
    (maphash (lambda (view queue)
               (declare (ignore view))
               (retire-event-queue queue))
             (session-streams session))
    (clrhash (session-streams session)))
  (with-graph ((session-graph session))
    (let ((roots (alexandria:hash-table-values (session-components session)))
          (tree nil))
      ;; A session page can also be a child of a shell. Snapshot the tree
      ;; before user callbacks detach or rearrange any children.
      (labels ((visit (component)
                 (unless (member component tree)
                   (push component tree)
                   (mapc #'visit (component-children component)))))
        (mapc #'visit roots))
      (dolist (component (remove-duplicates roots))
        (handler-case (component-unmounted component session)
          (error (e) (format *error-output* "~&Fluxion unmount failed: ~A~%" e))))
      (dolist (component tree)
        (handler-case (dispose component)
          (error (e) (format *error-output* "~&Fluxion cleanup failed: ~A~%" e)))
        (setf (component-session component) nil)))))

;;; -------------------------------------------------------
;;; Session utilities
;;; -------------------------------------------------------

(defun touch-session (session)
  "Update the last-accessed-at timestamp on SESSION."
  (setf (session-last-accessed-at session) (get-universal-time))
  session)

(defun session-expired-p (session ttl)
  "Return T if SESSION has not been accessed within TTL seconds."
  (> (- (get-universal-time) (session-last-accessed-at session)) ttl))

(defun generate-session-id ()
  "Generate a cryptographically random session ID string (32 hex characters)."
  (ironclad:byte-array-to-hex-string (ironclad:random-data 16)))

(defgeneric session-component (session id)
  (:documentation "Find a component by ID within a SESSION."))

(defmethod session-component ((session session) (id string))
  (gethash id (session-components session)))

(defgeneric (setf session-component) (component session id)
  (:documentation "Store a component in a SESSION under ID."))

(defmethod (setf session-component) ((c component) (session session) (id string))
  (setf (gethash id (session-components session)) c))

;;; -------------------------------------------------------
;;; CSRF validation
;;; -------------------------------------------------------

(defun get-csrf-header (env)
  "Extract the X-CSRF-Token header from a Clack ENV."
  (let ((headers (getf env :headers)))
    (when headers
      (gethash "x-csrf-token" headers))))

(defun read-body-as-string (env)
  "Read :raw-body from ENV into a string. Caches result in :fluxion-body-string.
Handles both stream and string bodies. Uses nconc to mutate the shared ENV list."
  (or (getf env :fluxion-body-string)
      (let ((body (getf env :raw-body)))
        (when body
          (let ((s (handler-case
                       (if (stringp body)
                           body
                           (when (streamp body)
                             (let ((buf (make-array 4096 :element-type '(unsigned-byte 8)
                                                         :adjustable t :fill-pointer 0)))
                               (loop for byte = (read-byte body nil nil)
                                     while byte do (vector-push-extend byte buf))
                               (babel:octets-to-string buf :encoding :utf-8))))
                     (error () nil))))
            (when s
              (nconc env (list :fluxion-body-string s)))
            s)))))

(defun parse-form-body (env)
  "Parse a URL-encoded form body from ENV, returning an alist of string pairs.
Caches the raw body string on ENV so the stream only needs to be read once."
  (let ((content-type (getf env :content-type)))
    (when (and content-type
               (search "application/x-www-form-urlencoded" content-type))
      (let ((body-string (read-body-as-string env)))
        (when (and body-string (plusp (length body-string)))
          (quri:url-decode-params body-string))))))

(defun csrf-valid-p (session env)
  "Return T if the CSRF token in the request matches the session's token.
Checks both the X-CSRF-Token header (for XHR) and the _csrf form parameter (for HTML forms)."
  (let* ((header-token (get-csrf-header env))
         (form-params (unless header-token (parse-form-body env)))
         (form-token (when form-params
                       (cdr (assoc "_csrf" form-params :test #'string=))))
         (request-token (or header-token form-token))
         (session-token (session-csrf-token session)))
    (when form-params
      (nconc env (list :fluxion-form-params form-params)))
    (and request-token
         session-token
         (string= request-token session-token))))

(defun csrf-rejection-response ()
  "Return a 403 response for CSRF validation failure."
  (list 403
        '(:content-type "text/plain")
        '("Forbidden: invalid or missing CSRF token")))

;;; -------------------------------------------------------
;;; Cookie handling
;;; -------------------------------------------------------

(alexandria:define-constant +session-cookie-name+ "fluxion-sid" :test #'equal)

(defun parse-cookies (env)
  "Parse the Cookie header from Clack ENV into an alist.
Handles both Lack's :headers hash-table and raw :http-cookie plist key."
  (let* ((headers (getf env :headers))
         (cookie-header (or (and headers (gethash "cookie" headers))
                            (getf env :http-cookie))))
    (when cookie-header
      (loop for pair in (uiop:split-string cookie-header :separator ";")
            for trimmed = (string-trim " " pair)
            for eqpos = (position #\= trimmed)
            when eqpos
              collect (cons (subseq trimmed 0 eqpos)
                            (subseq trimmed (1+ eqpos)))))))

(defun get-session-id-from-env (env name)
  "Extract the Fluxion session ID from cookies, or NIL."
  (let ((cookies (parse-cookies env)))
    (cdr (assoc name cookies :test #'string=))))

(defun set-session-cookie (response session name)
  "Add a Set-Cookie header to RESPONSE for SESSION."
  (let ((cookie (format nil "~A=~A; Path=/; HttpOnly; SameSite=Lax"
                        name (session-id session))))
    (list (first response)
          (append (second response) (list :set-cookie cookie))
          (third response))))
