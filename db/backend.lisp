;;;; -*- encoding:utf-8 -*-
;;;; Fluxion Database Layer - Backend protocol
;;;;
;;;; Defines the generic functions that every database backend must implement.
;;;; Applications call these via the fluxion.db (fxdb) package and never
;;;; write SQL directly.

(in-package #:fluxion.db)

;;; -------------------------------------------------------
;;; Backend base class and active backend
;;; -------------------------------------------------------

(defclass backend ()
  ((subscriptions :initform nil :accessor subscriptions)
   (subscription-lock :initform (bordeaux-threads:make-lock "Fluxion subscriptions")
                      :reader subscription-lock))
  (:documentation "Abstract base class for database backends.
Every backend (SQLite, PostgreSQL, etc.) subclasses this and implements
the required generic functions."))

(defvar *backend* nil
  "The currently active database backend instance.")

(defun current-backend ()
  "Return the currently active database backend, signalling an error if none."
  (or *backend*
      (error 'connection-failed
             :message "No database backend is active. Call db:connect first.")))

;;; -------------------------------------------------------
;;; Types
;;; -------------------------------------------------------

(deftype field-type ()
  "Portable field types supported by all backends."
  '(member :text :integer :bigint :float :boolean :timestamp))

(deftype id ()
  "Type for record identifiers. Always a positive integer."
  '(integer 1))

(defun ensure-id (value)
  "Coerce VALUE to a database ID (positive integer).
Accepts integers and strings containing integers."
  (etypecase value
    ((integer 1) value)
    (string (let ((parsed (parse-integer value :junk-allowed t)))
              (if (and parsed (plusp parsed))
                  parsed
                  (error 'database-error
                         :message (format nil "Cannot coerce ~S to a database ID"
                                          value)))))
    (integer (if (plusp value)
                 value
                 (error 'database-error
                        :message (format nil "ID must be positive, got ~D" value))))))

;;; -------------------------------------------------------
;;; Connection management
;;; -------------------------------------------------------

(defgeneric connect (backend &key)
  (:documentation "Open a database connection using BACKEND.
Sets *backend* to the connected backend instance. Returns the backend.
Keyword arguments are backend-specific (e.g. :database, :host, :port)."))

(defgeneric disconnect (backend)
  (:documentation "Close the database connection for BACKEND.
Clears *backend* if it points to this backend."))

(defgeneric connected-p (backend)
  (:documentation "Return T if BACKEND has an active connection."))

(defmacro with-connection ((backend &rest connect-args) &body body)
  "Execute BODY with BACKEND connected. Disconnects on exit."
  (let ((b (gensym "BACKEND")))
    `(let ((,b ,backend))
       (connect ,b ,@connect-args)
       (unwind-protect (progn ,@body)
         (disconnect ,b)))))

;;; Convenience wrappers that dispatch through *backend*

(defun %ensure-connected ()
  "Return the current backend or signal an error."
  (current-backend))

;;; -------------------------------------------------------
;;; Collection (table) management
;;; -------------------------------------------------------

(defgeneric %collections (backend)
  (:documentation "Return a list of collection name strings."))

(defgeneric %collection-exists-p (backend name)
  (:documentation "Return T if collection NAME exists."))

(defgeneric %create (backend name structure &key if-exists)
  (:documentation "Create a collection NAME with STRUCTURE.
STRUCTURE is a list of (field-name field-type) pairs.
IF-EXISTS is :error (default) or :ignore."))

(defgeneric %drop (backend name)
  (:documentation "Drop (delete) collection NAME."))

(defgeneric %empty (backend name)
  (:documentation "Remove all records from collection NAME."))

(defgeneric %alter (backend name structure)
  (:documentation "Alter collection NAME to match STRUCTURE.
Adds missing columns. Does not remove or rename existing columns."))

(defgeneric %collection-structure (backend name)
  (:documentation "Return the structure of collection NAME as a list
of (field-name field-type) pairs."))

;;; Public API (dispatch through *backend*)

(defun collections ()
  "Return a list of collection name strings."
  (%collections (%ensure-connected)))

(defun collection-exists-p (name)
  "Return T if collection NAME exists."
  (%collection-exists-p (%ensure-connected) (string name)))

(defun create (name structure &key (if-exists :error))
  "Create a collection NAME with STRUCTURE.
STRUCTURE is a list of (field-name field-type) pairs, e.g.:
  ((title :text) (count :integer) (active :boolean))
An _id :integer primary key is added automatically.
IF-EXISTS may be :error (default) or :ignore."
  (%create (%ensure-connected) (string name) structure :if-exists if-exists))

(defun drop (name)
  "Drop (delete) collection NAME and all its data."
  (%drop (%ensure-connected) (string name)))

(defun empty (name)
  "Remove all records from collection NAME."
  (%empty (%ensure-connected) (string name)))

(defun alter (name structure)
  "Alter collection NAME to match STRUCTURE.
Adds missing columns. Does not remove existing columns."
  (%alter (%ensure-connected) (string name) structure))

(defun collection-structure (name)
  "Return the structure of collection NAME as a list of (field-name field-type) pairs."
  (%collection-structure (%ensure-connected) (string name)))

;;; -------------------------------------------------------
;;; Data operations
;;; -------------------------------------------------------

(defgeneric %insert (backend collection data)
  (:documentation "Insert DATA (an alist of field-value pairs) into COLLECTION.
Returns the new record's ID."))

(defgeneric %select (backend collection query &key fields skip amount sort unique)
  (:documentation "Select records from COLLECTION matching QUERY.
Returns a list of alists. Each alist has string keys.
FIELDS: list of field names to return, or NIL for all.
SKIP: number of records to skip.
AMOUNT: max records to return.
SORT: list of (field . :asc/:desc) pairs.
UNIQUE: if T, return only distinct records."))

(defgeneric %count (backend collection query)
  (:documentation "Count records in COLLECTION matching QUERY."))

(defgeneric %update (backend collection query data &key skip amount sort)
  (:documentation "Update records in COLLECTION matching QUERY with DATA.
DATA is an alist of field-value pairs to set."))

(defgeneric %remove (backend collection query &key skip amount sort)
  (:documentation "Remove records from COLLECTION matching QUERY."))

(defgeneric %iterate (backend collection query function &key fields skip amount sort unique)
  (:documentation "Call FUNCTION once per record from COLLECTION matching QUERY.
FUNCTION receives an alist for each record."))

(defgeneric %execute-transaction (backend thunk)
  (:documentation "Execute THUNK within a database transaction.
Commits on normal return, rolls back on error."))

(defgeneric %select-query (backend sql params)
  (:documentation "Execute a parameterised SQL SELECT string SQL with PARAMS and return
a list of string-keyed alists, one per row.  Use only when the query DSL
cannot express the required predicate (e.g. full-text search operators).
PARAMS is a list of values bound to positional placeholders ($1, $2, ...)."))

(defgeneric %update-expr (backend collection query data)
  (:documentation "Update COLLECTION records matching QUERY using DATA, where each element
of DATA is (field-name . value).  Value may be a literal or a cons
(:expr \"sql-expression\") to embed a raw SQL fragment in the SET clause.
Only literal values are passed as query parameters; :expr values are
inlined verbatim.  Use with care: :expr strings must be trusted content."))

(defgeneric %ensure-index (backend collection index-name fields &key unique method)
  (:documentation "Create an index on COLLECTION named INDEX-NAME covering FIELDS if it does
not already exist. UNIQUE, if T, creates a unique index. METHOD is a
backend-specific index type string (e.g. \"GIN\" for PostgreSQL full-text
search). Implementations must be idempotent."))

;;; Public API

(defun insert (collection data)
  "Insert DATA (an alist) into COLLECTION. Returns the new record's ID.
Example: (db:insert \"users\" '((\"name\" . \"Alice\") (\"role\" . \"admin\")))"
  (%insert (%ensure-connected) (string collection) data))

(defun select (collection query &key fields skip amount sort unique)
  "Select records from COLLECTION matching QUERY.
Returns a list of alists.
Example: (db:select \"users\" (db:query (:= name \"Alice\")))"
  (%select (%ensure-connected) (string collection) query
           :fields fields :skip skip :amount amount :sort sort :unique unique))

(defun select-one (collection query &key fields)
  "Select a single record from COLLECTION matching QUERY, or NIL."
  (first (select collection query :fields fields :amount 1)))

(defun count (collection query)
  "Count records in COLLECTION matching QUERY.
Example: (db:count \"users\" (db:query :all))"
  (%count (%ensure-connected) (string collection) query))

(defun update (collection query data &key skip amount sort)
  "Update records in COLLECTION matching QUERY with DATA (alist).
Example: (db:update \"users\" (db:query (:= _id 1)) '((\"role\" . \"admin\")))"
  (%update (%ensure-connected) (string collection) query data
           :skip skip :amount amount :sort sort))

(defun remove (collection query &key skip amount sort)
  "Remove records from COLLECTION matching QUERY.
Example: (db:remove \"users\" (db:query (:= name \"test\")))"
  (%remove (%ensure-connected) (string collection) query
           :skip skip :amount amount :sort sort))

(defun iterate (collection query function &key fields skip amount sort unique)
  "Call FUNCTION once per matching record (as alist) from COLLECTION.
Example: (db:iterate \"users\" (db:query :all) #'print)"
  (%iterate (%ensure-connected) (string collection) query function
            :fields fields :skip skip :amount amount :sort sort :unique unique))

(defun select-query (sql &optional params)
  "Execute a parameterised SQL SELECT string SQL with optional PARAMS list.
Returns a list of string-keyed alists, one per row.
Use only when the query DSL cannot express the required predicate."
  (%select-query (%ensure-connected) sql (or params nil)))

(defun update-expr (collection query data)
  "Update COLLECTION records matching QUERY using DATA.
Each element of DATA is (field-name . value).
Use (:expr \"sql\") as the value to inline a SQL expression verbatim.
Example: (db:update-expr \"posts\" q '((\"search_vector\" . (:expr \"to_tsvector('english', \\\"body\\\")\"))))"
  (%update-expr (%ensure-connected) (string collection) query data))

(defun ensure-index (collection index-name fields &key unique method)
  "Create an index on COLLECTION named INDEX-NAME covering FIELDS if it does not exist.
FIELDS is a list of field name symbols or strings.
UNIQUE, if T, creates a UNIQUE index.
METHOD is a backend-specific type string (e.g. \"GIN\" for PostgreSQL).
Safe to call on every restart; existing indexes are left untouched."
  (%ensure-index (%ensure-connected) (string collection) (string index-name)
                 fields :unique unique :method method))

(defstruct commit-frame backend hooks changes)
(defvar *commit-frame* nil)

(defgeneric call-with-query-context (backend function)
  (:method (backend function)
    (let ((*backend* backend)) (funcall function))))

(defgeneric publish-changes (backend keys)
  ;; The optional reactive system supplies the backend method.
  (:method (backend keys) (declare (ignore backend keys)) nil))

(defun active-frame (backend)
  (and *commit-frame* (eq backend (commit-frame-backend *commit-frame*)) *commit-frame*))

(defun record-changes (backend keys)
  (let ((frame (active-frame backend)))
    (if frame
        (dolist (key keys)
          (pushnew key (commit-frame-changes frame) :test #'equalp))
        (publish-changes backend keys))))

(defun invalidate-queries (&rest keys)
  "Refresh projections of the current backend matching any collection string or
attribute symbol. No keys means all. Inside WITH-TRANSACTION wait for commit;
otherwise call only after the external writer has committed."
  (dolist (key keys) (check-type key (or string (and symbol (not null)))))
  (record-changes (current-backend) (or keys '(t))))

(defun after-commit (function)
  "Queue a zero-argument function inside DB:WITH-TRANSACTION.
Callbacks run in registration order after a successful commit, outside
the backend lock. Errors propagate after commit; delivery is not durable."
  (unless (active-frame *backend*)
    (error "AFTER-COMMIT requires an active transaction on this backend."))
  (check-type function function)
  (push function (commit-frame-hooks *commit-frame*))
  function)

(defun call-with-transaction (thunk)
  (let* ((backend (%ensure-connected))
         ;; CONNECT on another thread can replace the global default. Keep
         ;; the body and its commit hooks on the handle we actually locked.
         (*backend* backend)
         (frame (make-commit-frame :backend backend)))
    (multiple-value-prog1
        (let ((*commit-frame* frame))
          (%execute-transaction backend
            (lambda ()
              ;; A backend may retry the body. Never publish a failed attempt.
              (setf (commit-frame-hooks frame) nil (commit-frame-changes frame) nil)
              (funcall thunk))))
      ;; Where a driver supports nested transactions, a successful inner
      ;; transaction still cannot publish until the outer transaction commits.
      (let ((hooks (commit-frame-hooks frame))
            (keys (commit-frame-changes frame)))
        (if (active-frame backend)
            (progn
              (record-changes backend keys)
              (setf (commit-frame-hooks *commit-frame*)
                    (nconc hooks (commit-frame-hooks *commit-frame*))))
            (let ((failure nil))
              (when keys
                (handler-case (publish-changes backend keys)
                  (error (e) (setf failure e))))
              ;; A projection failure must not suppress application hooks.
              (dolist (fn (nreverse hooks)) (funcall fn))
              (when failure (error failure))))))))

(defmacro with-transaction (() &body body)
  "Execute BODY within a database transaction.
Commits on normal return, rolls back on error."
  `(call-with-transaction (lambda () ,@body)))

;;; -------------------------------------------------------
;;; Convenience functions
;;; -------------------------------------------------------

(defun find-by-id (collection id &key fields)
  "Find a single record by primary key (_id).
Returns an alist or NIL if not found.
Example: (db:find-by-id \"users\" 42)"
  (select-one collection
              (fluxion.db.query:compile-query (list := '_id (ensure-id id)))
              :fields fields))

(defun delete-by-id (collection id)
  "Delete a single record by primary key (_id).
Example: (db:delete-by-id \"tracks\" 7)"
  (remove collection
         (fluxion.db.query:compile-query (list := '_id (ensure-id id)))
         :amount 1))

(defun exists-p (collection query)
  "Return T if at least one record in COLLECTION matches QUERY.
Example: (db:exists-p \"users\" (db:query (:= email \"a@b.com\")))"
  (plusp (count collection query)))


;;; -------------------------------------------------------
;;; Query DSL wrappers
;;; -------------------------------------------------------

(defmacro query (expr)
  "Compile a query DSL expression into (sql-string . parameter-list).
Field names (second element in comparisons) are always treated as symbols.
Value positions are evaluated at runtime, so variables work.

Usage:
  (db:query :all)
  (db:query (:= name \"Alice\"))
  (db:query (:= _id some-variable))
  (db:query (:and (:= role \"admin\") (:> age 21)))"
  (if (eq expr :all)
      `(fluxion.db.query:compile-query :all)
      `(fluxion.db.query:compile-query ,(transform-query-form expr))))

(defun compile-query (expr)
  "Compile a query expression at runtime.
Same as the query macro but accepts a runtime value."
  (fluxion.db.query:compile-query expr))

(defun transform-query-form (form)
  "Walk a query DSL form, quoting field-name symbols and leaving values as expressions.
Returns a backquoted form suitable for embedding in macro expansion."
  (cond
    ;; Keywords pass through
    ((keywordp form) form)
    ;; Atoms (strings, numbers) pass through
    ((atom form) form)
    ;; Comparison ops: (:op field value) - quote field, eval value
    ((member (car form) '(:= :!= :< :> :<= :>=))
     (destructuring-bind (op field value) form
       `(list ,op ',(if (symbolp field) field field) ,value)))
    ;; LIKE/NOT-LIKE: (:like field pattern) - quote field, eval pattern
    ((member (car form) '(:like :not-like))
     (destructuring-bind (op field pattern) form
       `(list ,op ',(if (symbolp field) field field) ,pattern)))
    ;; IN/NOT-IN: (:in field values) - quote field, eval values
    ((member (car form) '(:in :not-in))
     (destructuring-bind (op field values) form
       `(list ,op ',(if (symbolp field) field field) ,values)))
    ;; BETWEEN: (:between field low high) - quote field, eval low/high
    ((eq (car form) :between)
     (destructuring-bind (op field low high) form
       `(list ,op ',(if (symbolp field) field field) ,low ,high)))
    ;; AND/OR: (:and expr ...) - recurse
    ((member (car form) '(:and :or))
     `(list ,(car form) ,@(mapcar #'transform-query-form (cdr form))))
    ;; NOT: (:not expr) - recurse
    ((eq (car form) :not)
     `(list :not ,(transform-query-form (second form))))
    (t
     (error "Unknown query operator in macro: ~S" (car form)))))
