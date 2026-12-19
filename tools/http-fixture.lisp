;;;; Private fixture for tools/benchmark-http. Control and telemetry use pipes,
;;;; never HTTP routes or the measured client sessions.

(require :sb-posix)
(assert (= internal-time-units-per-second 1000000))
(defpackage #:fluxion.http-bench
  (:use #:cl #:fluxion)
  (:local-nicknames (#:bt #:bordeaux-threads) (#:server #:fluxion.server)))
(in-package #:fluxion.http-bench)

(defvar *serial-counter* (list 0))

(defclass meter (component)
  ((serial :reader serial :initform (sb-ext:atomic-incf (car *serial-counter*)))
   (source :reader source :initform (make-cell 0))
   (leaves :accessor leaves))
  (:default-initargs :id "meter"))

(defun make-meter ()
  (let* ((meter (make-instance 'meter))
         (source (source meter)))
    (setf (leaves meter)
          (loop repeat 32 collect (make-computed (lambda () (1+ (cell-value source))))))
    meter))

(defmethod render ((meter meter))
  (format nil "<div id=\"meter\">~D:~D:~D</div>"
          (serial meter) (cell-value (source meter))
          (reduce #'+ (leaves meter) :key #'cell-value)))

(defaction meter :advance (meter)
  (with-transaction (incf (cell-value (source meter))))
  nil)

(defclass board (component)
  ((revision :accessor revision :initform 0))
  (:default-initargs :id "board"))

(defmethod render ((board board))
  (let ((meter (session-component (component-session board) "meter")))
    (format nil "<div id=\"board\">~D:~D</div>" (serial meter) (revision board))))

(defun page (app session env)
  (declare (ignore app))
  (let ((meter (session-component session "meter")))
    (list 200 '(:content-type "text/plain")
          (list (if (equal "/join" (getf env :path-info))
                    (format nil "~D:~A" (serial meter) (session-csrf-token session))
                    (render meter))))))

(defun sessions (app)
  (bt:with-lock-held ((app-session-lock app))
    (alexandria:hash-table-values (app-sessions app))))

(defun broadcast (app)
  (dolist (session (sessions app))
    (let ((board (session-component session "board")))
      (incf (revision board))
      (push-component-patch session board))))

(defun reader-probe (app command)
  ;; Identify a single fixture client, not a cookie or public HTTP route.
  (let* ((id (parse-integer command :start (1+ (position #\Space command))))
         (session (find id (sessions app)
                        :key (lambda (s) (serial (session-component s "meter"))))))
    (assert session)
    (cond
      ((alexandria:starts-with-subseq "overflow " command)
       (push-events session (make-list 1025 :initial-element (make-remove-event "#stale"))))
      (t
       (let ((text (make-string (* 8 1024 1024) :initial-element #\x)))
         (when (alexandria:starts-with-subseq "mixed " command)
           (loop for i from 0 below (length text) by 1024
                 do (replace text "<b class=\"row\">" :start1 i)
                    (setf (char text (+ i 30)) #\Newline
                          (char text (+ i 31)) (code-char #x3bb))))
         (push-event session (make-patch-event "#slow" text)))))))

(defun report (app)
  (format t "~&BENCH ~D ~D ~D ~D ~D ~D ~D ~D ~D~%"
          (sb-posix:getpid) (get-internal-run-time) sb-ext:*gc-run-time*
          (sb-ext:get-bytes-consed) (sb-kernel:dynamic-usage)
          (server:app-session-count app) (server:app-sse-connection-count app)
          (count "fluxion-sse-writer" (bt:all-threads) :test #'equal :key #'bt:thread-name)
          (count "fluxion-sse-worker" (bt:all-threads) :test #'equal :key #'bt:thread-name))
  (finish-output))

(defun configured-limit (name)
  (let ((text (uiop:getenv name)))
    (when text (parse-integer text))))

(let* ((server (find (uiop:getenv "FX_SERVER") '(:woo :hunchentoot) :test #'string-equal))
       (scope (find (uiop:getenv "FX_SCOPE") '(:shared :session) :test #'string-equal))
       (app (make-fluxion-app :port 24002 :server server :reactive-scope scope :request-log nil
                              :max-streams (configured-limit "FX_MAX_STREAMS")
                              :woo-http-workers (configured-limit "FX_HTTP_WORKERS")
                              :woo-stream-workers (or (configured-limit "FX_STREAM_WORKERS") 2)
                              :listen-backlog (configured-limit "FX_BACKLOG")
                              :max-thread-count (configured-limit "FX_THREADS")
                              :max-accept-count (configured-limit "FX_ACCEPTS"))))
  (register-component-factory app "meter" #'make-meter)
  (register-component-factory app "board" (lambda () (make-instance 'board)) :recover t)
  (unwind-protect
       (progn
         (start app #'page :debug nil)
         (report app)
         (loop for command = (read-line *standard-input* nil)
               while command do
                 (if (equal command "publish")
                     (broadcast app)
                     (progn
                       (cond ((equal command "collect") (sb-ext:gc :full t))
                             ((or (alexandria:starts-with-subseq "stall " command)
                                  (alexandria:starts-with-subseq "mixed " command)
                                  (alexandria:starts-with-subseq "overflow " command))
                              (reader-probe app command))
                             ((equal command "reap")
                              ;; Age only fixture sessions, then use the real reaper.
                              (dolist (session (sessions app))
                                (setf (server:session-last-accessed-at session) 0))
                              (server:reap-sessions app))
                             ((not (equal command "sample")) (error "Unknown benchmark command")))
                       (report app)))))
    (stop app)))
