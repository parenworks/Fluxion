;;;; Woo's Clack writer touches libev even after a successful socket write.
;;;; Only ev_async_send may cross from the SSE worker into the socket loop.

(in-package #:fluxion.server)

(cffi:defcallback woo-stream-ready :void ((loop :pointer) (watcher :pointer) (events :int))
  (declare (ignore loop events))
  ;; Woo's per-loop callback table uses non-negative keys for listener fds.
  (let ((send (woo.ev.event-loop:callbacks (- (cffi:pointer-address watcher)))))
    (when send (funcall send))))

(defun start-woo-stream (socket queue writer serve)
  "Run SERVE off-loop, handing one chunk at a time to the owning Woo loop."
  (let* ((loop woo.ev:*evloop*)
         (previous (woo.ev:socket-close-cb socket))
         (lock (bt:make-lock "fluxion-woo-stream"))
         (ack (bt:make-semaphore))
         (chunk nil)
         (watcher (cffi:foreign-alloc '(:struct lev:ev-async)))
         (key (- (cffi:pointer-address watcher))))
    (labels ((dispose ()
               ;; Socket closure, an explicit stream end and server shutdown
               ;; all reach here on the owner thread. Fence off further sends.
               (bt:with-lock-held (lock)
                 (when watcher
                   (lev:ev-async-stop loop watcher)
                   (woo.ev.event-loop:remove-callbacks key)
                   (cffi:foreign-free watcher)
                   (setf watcher nil)
                   (when (woo.ev:socket-open-p socket)
                     (setf (woo.ev:socket-close-cb socket) previous))
                   (close-event-queue queue)
                   (bt:signal-semaphore ack))))
             (deliver ()
               ;; Never hold LOCK across a write: it can close the socket.
               (let ((data (bt:with-lock-held (lock) chunk)))
                 (handler-case
                     (if data
                         (progn (funcall writer data) (bt:signal-semaphore ack))
                         (progn (funcall writer nil :close t) (dispose)))
                   (error ()
                     (ignore-errors (woo.ev:close-socket socket))
                     (dispose)))))
             (submit (data &key close)
               (bt:with-lock-held (lock)
                 (unless watcher (return-from submit nil))
                 (setf chunk (unless close data))
                 (lev:ev-async-send loop watcher))
               (bt:wait-on-semaphore ack)))
      (lev:ev-async-init watcher 'woo-stream-ready)
      (setf (woo.ev.event-loop:callbacks key) #'deliver
            (woo.ev:socket-close-cb socket)
            (lambda (closed)
              (dispose)
              (when previous (funcall previous closed))))
      (lev:ev-async-start loop watcher)
      (handler-case
          (bt:make-thread (lambda () (funcall serve #'submit)) :name "fluxion-sse-writer")
        (error (e)
          (dispose)
          (error e))))))
