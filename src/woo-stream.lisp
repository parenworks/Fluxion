;;;; Woo owns the socket. Workers only prepare SSE data and wake its loop.

;; Clack probes a slash-named package before its legacy dotted name.
;; Use our own name to avoid a runtime ASDF load in deployed images.
(defpackage #:clack/handler/fluxion-woo
  (:use #:cl)
  (:import-from #:woo #:run #:stop)
  (:export #:run #:stop))

(in-package #:fluxion.server)

;; Encode on the formatter, not the event loop. Keep small batches in one
;; chunk, and cap each subsequent write at 16K characters (64 KiB UTF-8).
(defclass woo-output (trivial-gray-streams:fundamental-character-output-stream)
  ((buffer :initform (make-string 512))
   (used :initform 0)
   (json-p :initform nil)
   (chunks :initform nil)))

(defun finish-woo-chunk (out)
  (with-slots (buffer used chunks) out
    (when (plusp used)
      (push (babel:string-to-octets buffer :end used :encoding :utf-8) chunks)
      (setf used 0))))

(defmethod trivial-gray-streams:stream-write-char ((out woo-output) char)
  (let ((buffer (slot-value out 'buffer)) (used (slot-value out 'used)))
    (declare (type simple-string buffer) (type fixnum used))
    (when (= used (length buffer))
      (if (< used 16384)
          (setf buffer (replace (make-string 16384) buffer)
                (slot-value out 'buffer) buffer)
          (progn (finish-woo-chunk out) (setf used 0))))
    (setf (schar buffer used) char
          (slot-value out 'used) (1+ used))
    (when (and (char= char #\Newline) (slot-value out 'json-p))
      (write-string "data: " out)))
  char)

(defun write-woo-json (data out)
  ;; CL-JSON's guessing list encoder renders an alist into an intermediate
  ;; string. Stream unambiguous string-key objects and nested arrays instead.
  (cond
    ((and (consp data) (alexandria:proper-list-p data)
          (every (lambda (pair) (and (consp pair) (stringp (car pair)))) data)
          (or (stringp (cdar data)) (integerp (cdar data))))
     (cl-json:with-object (out)
       (loop for (key . value) in data
             do (cl-json:as-object-member (key out) (write-woo-json value out)))))
    ((simple-vector-p data)
     (cl-json:with-array (out)
       (map nil (lambda (item) (cl-json:as-array-member (out) (write-woo-json item out))) data)))
    (t (cl-json:encode-json data out))))

(defmethod fluxion.protocol::write-json-lines ((out woo-output) data)
  (setf (slot-value out 'json-p) t)
  (unwind-protect (write-woo-json data out)
    (setf (slot-value out 'json-p) nil)))

(defun woo-batch (batch)
  (let ((out (make-instance 'woo-output)))
    (funcall batch out 0)
    (finish-woo-chunk out)
    (nreverse (slot-value out 'chunks))))

(defstruct stream-pool
  (lock (bt:make-lock "fluxion-stream-pool"))
  (ready (bt:make-semaphore))
  (jobs (make-array 4096 :initial-element nil))
  (head 0)
  (count 0)
  workers)

(defun submit-stream-job (pool job)
  (bt:with-lock-held ((stream-pool-lock pool))
    (let ((jobs (stream-pool-jobs pool)))
      (when (and jobs (< (stream-pool-count pool) (length jobs)))
        (setf (aref jobs (mod (+ (stream-pool-head pool) (stream-pool-count pool))
                              (length jobs))) job)
        (incf (stream-pool-count pool))
        (bt:signal-semaphore (stream-pool-ready pool))
        t))))

(defun next-stream-job (pool)
  (bt:wait-on-semaphore (stream-pool-ready pool))
  (bt:with-lock-held ((stream-pool-lock pool))
    (let ((jobs (stream-pool-jobs pool))
          (i (stream-pool-head pool)))
      (when jobs
        (prog1 (aref jobs i)
          (setf (aref jobs i) nil
                (stream-pool-head pool) (mod (1+ i) (length jobs)))
          (decf (stream-pool-count pool)))))))

(defun stop-stream-pool (app)
  (let ((pool (app-stream-pool app)))
    (when pool
      (setf (app-stream-pool app) nil)
      (bt:with-lock-held ((stream-pool-lock pool))
        (setf (stream-pool-jobs pool) nil))
      ;; A user render already in progress may finish after shutdown. It
      ;; cannot submit to the next generation's pool or a freed watcher.
      (when (stream-pool-workers pool)
        (bt:signal-semaphore (stream-pool-ready pool)
                             :count (length (stream-pool-workers pool)))))))

(defun start-stream-pool (app)
  (let ((pool (make-stream-pool)))
    (setf (app-stream-pool app) pool)
    (loop repeat (app-woo-stream-workers app) do
      (push (bt:make-thread
             (lambda () (loop for job = (next-stream-job pool) while job do (funcall job)))
             :name "fluxion-sse-worker")
            (stream-pool-workers pool)))))

(cffi:defcallback woo-stream-ready :void ((loop :pointer) (watcher :pointer) (events :int))
  (declare (ignore loop events))
  ;; Woo's per-loop callback table uses non-negative keys for listener fds.
  (let ((callback (woo.ev.event-loop:callbacks (- (cffi:pointer-address watcher)))))
    (when callback (funcall callback))))

(defun woo-dispatcher (socket)
  ;; Woo #140 landed without a version bump. Older Quicklisp builds use libev.
  (multiple-value-bind (make-dispatcher status)
      (find-symbol "MAKE-EVENT-LOOP-DISPATCHER" :woo)
    (when (eq status :external)
      (funcall make-dispatcher socket))))

(defun start-woo-stream (app socket queue writer prepare initial-p period
                         &optional (dispatch (woo-dispatcher socket)))
  "One outstanding job or write per stream. PREPARE returns a complete SSE batch."
  (let* ((pool (app-stream-pool app))
         (budget (app-stream-budget app))
         (loop woo.ev:*evloop*)
         (previous (woo.ev:socket-close-cb socket))
         (watcher (unless dispatch (cffi:foreign-alloc '(:struct lev:ev-async))))
         (timer (cffi:foreign-alloc '(:struct lev:ev-timer)))
         (key (when watcher (- (cffi:pointer-address watcher))))
         (timer-key (- (cffi:pointer-address timer)))
         (pending nil)
         (busy nil)
         (chunks nil)
         (blocked-at nil))
    (labels
        ((dispose ()
           ;; Owner loop only. Stop future async sends before freeing memory.
           (bt:with-lock-held ((eq-lock queue))
             (when timer
               (setf (eq-notify queue) nil)
               (when watcher
                 (lev:ev-async-stop loop watcher)
                 (woo.ev.event-loop:remove-callbacks key)
                 (cffi:foreign-free watcher))
               (lev:ev-timer-stop loop timer)
               (woo.ev.event-loop:remove-callbacks timer-key)
               (cffi:foreign-free timer)
               (setf timer nil watcher nil dispatch nil chunks nil)
               (when (woo.ev:socket-open-p socket)
                 (setf (woo.ev:socket-close-cb socket) previous))))
           (close-event-queue queue))
         (abort-stream ()
           (ignore-errors (woo.ev:close-socket socket))
           (dispose))
         (wake ()
           ;; Under EQ-LOCK. Coalesce close and data notifications, as ev_async
           ;; does. A full loop leaves this one delivery for the owner timer.
           (cond (watcher (lev:ev-async-send loop watcher))
                 ((not pending)
                  (multiple-value-bind (accepted reason) (funcall dispatch #'deliver)
                    (setf pending (if accepted :queued reason))))))
         (encode ()
           ;; No queue or pool lock around rendering or session storage.
           (handler-case
               (unless (eq-closed-p queue)
                 (let ((data (funcall prepare)))
                   (bt:with-lock-held ((eq-lock queue))
                     (when timer
                       (setf chunks data)
                       (wake)))))
             (error (e)
               (close-event-queue queue)
               (when (app-request-log app)
                 (format *error-output* "~&Fluxion stream stopped: ~A~%" e)))))
         (schedule ()
           ;; Under EQ-LOCK. The close signal also interrupts a stalled write.
           (cond ((eq-closed-p queue) (wake))
                 ((not busy)
                  (setf busy t)
                  (unless (and pool (submit-stream-job pool #'encode))
                    (bt:with-lock-held ((stream-budget-lock budget))
                      (incf (stream-budget-saturated budget)))
                    ;; A NIL batch terminates the stream on the owning loop.
                    (wake)))))
         (written ()
           (setf blocked-at nil)
           (bt:with-lock-held ((eq-lock queue))
             ;; Woo clears its write callback after returning. Resume on a
             ;; later loop turn; never overwrite a partial write's callback.
             (when timer
               (if chunks
                   (wake)
                   (progn
                     (setf busy nil)
                     (when (or (eq-events queue) (eq-closed-p queue))
                       (schedule)))))))
         (deliver ()
           (handler-case
               (let ((data (bt:with-lock-held ((eq-lock queue))
                             (unless timer (return-from deliver))
                             (setf pending nil)
                             (unless (eq-closed-p queue) (pop chunks)))))
                 (cond
                   ((null data)
                    (if (or blocked-at chunks)
                        (abort-stream)
                        (progn (funcall writer nil :close t) (dispose))))
                   (t
                    (funcall writer data)
                    ;; No further chunk or event drain before write completion.
                    (when (and timer (woo.ev:socket-open-p socket))
                      (if (woo.ev.socket::buffer-empty-p socket)
                          (written)
                          (progn
                            (setf blocked-at (lev:ev-now loop))
                            (bt:with-lock-held ((stream-budget-lock budget))
                              (incf (stream-budget-stalls budget)))
                            (clack.socket:flush-socket-buffer socket :callback #'written)))))))
             (error () (abort-stream))))
         (tick ()
           (cond ((and blocked-at (>= (- (lev:ev-now loop) blocked-at) 15))
                  (bt:with-lock-held ((stream-budget-lock budget))
                    (incf (stream-budget-timeouts budget)))
                  (abort-stream))
                 ((bt:with-lock-held ((eq-lock queue))
                    (if (eq pending :full) t (progn (schedule) nil)))
                  (deliver)))))
      (when watcher
        (lev:ev-async-init watcher 'woo-stream-ready)
        (setf (woo.ev.event-loop:callbacks key) #'deliver)
        (lev:ev-async-start loop watcher))
      (lev:ev-timer-init timer 'woo-stream-ready period period)
      (setf (woo.ev.event-loop:callbacks timer-key) #'tick
            (woo.ev:socket-close-cb socket)
            (lambda (closed)
              (dispose)
              (when previous (funcall previous closed))))
      (lev:ev-timer-start loop timer)
      (bt:with-lock-held ((eq-lock queue))
        (setf (eq-notify queue) #'schedule)
        (when (or initial-p (eq-events queue) (eq-closed-p queue))
          (schedule))))))

(defmethod serve-stream ((backend (eql :woo)) app env queue writer batch initial-p period)
  (start-woo-stream app (getf env :clack.io) queue writer
                    (lambda () (woo-batch batch))
                    initial-p (float period 1d0)))

(defmethod open-transport ((backend (eql :woo)) app handler address debug)
  (start-stream-pool app)
  (apply #'clack:clackup handler :port (app-port app) :address address :debug debug
         :server :fluxion-woo
         (append (when (app-listen-backlog app) (list :backlog (app-listen-backlog app)))
                 (when (app-woo-http-workers app) (list :worker-num (app-woo-http-workers app))))))

(defmethod close-transport :before ((backend (eql :woo)) app handle)
  (stop-stream-pool app))

(pushnew :woo *loaded-transports*)
