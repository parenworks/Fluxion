;;;; Transactional application events. No listener, worker or process-local queue.

(defpackage #:fluxion.outbox
  (:use #:cl)
  (:local-nicknames (#:db #:fluxion.db) (#:rdb #:fluxion.rdb))
  (:export #:install #:enqueue #:deliver-next #:pending-count #:event-key-conflict))

(in-package #:fluxion.outbox)

(define-condition event-key-conflict (error) ()
  (:documentation "An event key was reused with a different topic or payload.")
  (:report (lambda (condition stream)
             (declare (ignore condition))
             (write-string "The outbox key already identifies a different event." stream))))

(defun install ()
  "Create the outbox tables and pending index on SQLite 3.35+ or PostgreSQL.
Run at installation or startup outside a transaction. Existing events survive."
  (when db::*commit-frame* (error "Install the outbox outside a transaction."))
  (db:with-transaction ()
    ;; Private bookkeeping must not invalidate unrelated reactive queries.
    (dolist (sql '("CREATE TABLE IF NOT EXISTS fluxion_outbox_streams (
                      stream TEXT PRIMARY KEY NOT NULL, last_seq BIGINT NOT NULL)"
                   "CREATE TABLE IF NOT EXISTS fluxion_outbox (
                      stream TEXT NOT NULL, seq BIGINT NOT NULL, event_key TEXT NOT NULL,
                      topic TEXT NOT NULL, payload TEXT NOT NULL,
                      attempt BIGINT NOT NULL DEFAULT 0, available_at BIGINT NOT NULL DEFAULT 0,
                      delivered_at BIGINT, PRIMARY KEY (stream, seq), UNIQUE (stream, event_key))"
                   "CREATE INDEX IF NOT EXISTS fluxion_outbox_pending
                      ON fluxion_outbox (stream, seq) WHERE delivered_at IS NULL"))
      (rdb:%sql-execute (db:current-backend) sql nil)))
  t)

(defun check-text (value &key allow-empty)
  (unless (and (stringp value) (or allow-empty (plusp (length value)))
               (not (find (code-char 0) value)))
    (error "Outbox fields must be NUL-free strings. Only the payload may be empty.")))

(defun field (row name)
  (cdr (assoc name row :test #'string=)))

(defun enqueue (stream key topic payload)
  "Record a text event in the current DB:WITH-TRANSACTION. Return its stream
position and true if new. An identical retry returns the original position
and NIL, even after delivery. Different content signals EVENT-KEY-CONFLICT."
  (unless (db::active-frame (db:current-backend))
    (error "Enqueue requires a database transaction on the current backend."))
  (check-text stream)
  (check-text key)
  (check-text topic)
  (check-text payload :allow-empty t)
  ;; A plain PostgreSQL sequence could expose N+1 before N commits. Updating
  ;; this row serializes producers for the stream until the outer commit.
  (let* ((counter (first (rdb:sql
                          "INSERT INTO fluxion_outbox_streams (stream, last_seq) VALUES (?, 1)
                           ON CONFLICT (stream) DO UPDATE
                           SET last_seq = fluxion_outbox_streams.last_seq + 1
                           RETURNING last_seq" stream)))
         (seq (field counter "last_seq")))
    (if (rdb:sql "INSERT INTO fluxion_outbox (stream, seq, event_key, topic, payload)
                  VALUES (?, ?, ?, ?, ?) ON CONFLICT (stream, event_key) DO NOTHING RETURNING seq"
                 stream seq key topic payload)
        (values seq t)
        (let ((old (first (rdb:sql "SELECT seq, topic, payload FROM fluxion_outbox
                                    WHERE stream = ? AND event_key = ?" stream key))))
          (unless (and old (string= topic (field old "topic"))
                       (string= payload (field old "payload")))
            (error 'event-key-conflict))
          (values (field old "seq") nil)))))

(defun pending-count (stream)
  "Count all unacknowledged events in STREAM, including retries and active leases."
  (check-text stream)
  (field (first (rdb:sql "SELECT COUNT(*) AS pending FROM fluxion_outbox
                          WHERE stream = ? AND delivered_at IS NULL" stream))
         "pending"))

(defun claim (stream lease-seconds)
  ;; Select the first unfinished event BEFORE checking availability. A
  ;; delayed or leased head blocks later events, not other streams.
  (let ((now (get-universal-time)))
    (first (rdb:sql
            "UPDATE fluxion_outbox SET attempt = attempt + 1, available_at = ?
             WHERE stream = ? AND delivered_at IS NULL AND available_at <= ?
               AND seq = (SELECT MIN(seq) FROM fluxion_outbox
                          WHERE stream = ? AND delivered_at IS NULL)
             RETURNING seq, event_key, topic, payload, attempt"
            (+ now lease-seconds) stream now stream))))

(defun finish-attempt (backend stream row retry-seconds)
  ;; The attempt number fences late successes and failures after lease takeover.
  (rdb:%sql-query
   backend
   (if retry-seconds
       "UPDATE fluxion_outbox SET available_at = ?
        WHERE stream = ? AND seq = ? AND attempt = ? AND delivered_at IS NULL RETURNING seq"
       "UPDATE fluxion_outbox SET delivered_at = ?
        WHERE stream = ? AND seq = ? AND attempt = ? AND delivered_at IS NULL RETURNING seq")
   (list (+ (get-universal-time) (or retry-seconds 0)) stream
         (field row "seq") (field row "attempt"))))

(defun deliver-next (stream handler &key (lease-seconds 60) (retry-seconds 5))
  "Claim one committed event outside a transaction. Call HANDLER with key,
topic, payload and attempt number, outside the database lock. Normal return
acknowledges the event. Errors reschedule it and propagate. A process exit
leaves it eligible after the lease. Deduplicate by (stream, key) at the sink.
Return :DELIVERED, :SUPERSEDED or NIL when nothing is ready."
  (when db::*commit-frame* (error "Deliver events outside a database transaction."))
  (check-text stream)
  (check-type handler function)
  (check-type lease-seconds (integer 1 *))
  (check-type retry-seconds (integer 0 *))
  (let* ((backend (db:current-backend))
         (db:*backend* backend)
         (name (copy-seq stream))
         ;; Acquire the connection before starting the lease clock. Do not
         ;; spend the lease waiting behind a transaction on this handle.
         (row (db:with-transaction () (claim name lease-seconds))))
    (when row
      (handler-case
          (funcall handler (field row "event_key") (field row "topic")
                   (field row "payload") (field row "attempt"))
        (error (e)
          (finish-attempt backend name row retry-seconds)
          (error e)))
      (if (finish-attempt backend name row nil) :delivered :superseded))))
