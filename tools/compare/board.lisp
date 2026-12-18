;;;; Shared board, one SQLite writer, a live component in each session.
(require :sb-posix)
(defpackage #:fluxion.compare
  (:use #:cl #:fluxion)
  (:local-nicknames (#:db #:fluxion.db) (#:bt #:bordeaux-threads)))
(in-package #:fluxion.compare)

(defvar *writer*)
(defvar *board*)
(defvar *mode*)
(defvar *patches*)
(defvar *tasks*)
(defparameter *schema* (uiop:read-file-string "tools/compare/board.sql"))

(defun snapshot ()
  (mapcar (lambda (row) (cdar row))
          (fluxion.rdb:sql "SELECT edits FROM tasks ORDER BY id")))

(defclass board (component) () (:default-initargs :id "board"))

(defmethod render ((component board))
  (let ((edits (cell-value *board*)))
    (with-output-to-string (s)
      (format s "<section id=\"board\"><output>Revision ~D: ~D open</output><ol>"
              (reduce #'+ edits) (count-if #'evenp edits))
      (loop for n in edits for id from 1 do
        (format s "<li>Task ~D: ~A</li>" id (if (oddp n) "done" "open")))
      (write-string "</ol></section>" s))))

(defmethod component-mounted ((component board) session)
  (make-effect (list *board*)
               (lambda (state)
                 (declare (ignore state))
                 (push-component-patch session component))
               :owner component))

;; The board has a fixed set of rows. Initial pages and recovery still
;; render the whole component, including stable targets for the next edit.
(defclass targeted-board (board) ())

(defun summary-text (edits)
  (format nil "Revision ~D: ~D open" (reduce #'+ edits) (count-if #'evenp edits)))

(defun task-text (id n)
  (format nil "Task ~D: ~A" id (if (oddp n) "done" "open")))

(defmethod render ((component targeted-board))
  (let ((edits (cell-value *board*)))
    (with-output-to-string (s)
      (format s "<section id=\"board\"><output id=\"summary\">~A</output><ol>"
              (summary-text edits))
      (loop for n in edits for id from 1 do
        (format s "<li id=\"task-~D\">~A</li>" id (task-text id n)))
      (write-string "</ol></section>" s))))

(defmethod component-mounted ((component targeted-board) session)
  (make-effect (list *patches*) (lambda (events) (push-events session events))
               :owner component))

(defun changed-regions (before after)
  ;; Only fixed labels and integers go into these inner HTML fragments.
  ;; Publish the revision last so it never announces a still-missing row.
  (let ((rows (loop for old in before for new in after for id from 1
                    unless (eq (oddp old) (oddp new))
                      collect (make-patch-event (format nil "#task-~D" id)
                                                (task-text id new) :mode "inner"))))
    (nconc rows (list (make-patch-event "#summary" (summary-text after) :mode "inner")))))

(defmethod handle-action ((component board) (action (eql :toggle)) params)
  (let ((id (parse-integer (cdr (assoc :id params)))))
    (assert (<= 1 id *tasks*))
    (bt:with-lock-held (*writer*)
      (fluxion.rdb:sql-execute "UPDATE tasks SET edits = edits + 1 WHERE id = ?" id)
      (let ((edits (snapshot)))
        (if *patches*
            ;; Render once per commit. Every viewer sees the same public data.
            (let ((events (changed-regions (cell-value *board*) edits)))
              (setf (cell-value *board*) edits
                    (cell-value *patches*) events))
            (setf (cell-value *board*) edits)))))
  ;; All viewers, including the author, receive the committed state via SSE.
  nil)

(defun page (app session env)
  (declare (ignore app env))
  (list 200 '(:content-type "text/html")
        (list (render-page
               :title "Tasks" :csrf-token (session-csrf-token session)
               :head-html (when (equal *mode* "compact")
                            "<meta name=\"fluxion-stream\" content=\"compact-v1\">")
               :body-html
               (with-output-to-string (s)
                 (loop for id from 1 to *tasks* do
                   (format s "<button data-on-click=\"/action/board/toggle?id=~D\">Toggle ~D</button>"
                           id id))
                 (write-string (render (session-component session "board")) s))))))

(defun run-board (&key build-client)
  ;; Only code and the schema are saved. Initialise process-owned objects
  ;; after restore, with the current environment and no saved connections.
  (setf *mode* (uiop:getenv "FX_BOARD_MODE")
        *tasks* (parse-integer (or (uiop:getenv "FX_TASKS") "12"))
        *writer* (bt:make-lock "board updates")
        *board* (make-cell nil)
        *patches* (when (member *mode* '("targeted" "compact") :test #'equal) (make-cell nil)))
  (let ((app (make-fluxion-app :port 24002 :server :woo :request-log nil
                               :static-dir #p"/tmp/static/" :reactive-scope :session)))
    (assert (member *tasks* '(12 100 1000)))
    (db:connect (fluxion.db.sqlite:make-sqlite-backend :database "/tmp/tasks.db"))
    (dolist (sql (uiop:split-string *schema* :separator '(#\;)))
      (when (find-if-not (lambda (c) (member c '(#\Space #\Newline #\Return #\Tab))) sql)
        (fluxion.rdb:sql-execute (cl-ppcre:regex-replace ":task_count" sql (write-to-string *tasks*)))))
    (setf (cell-value *board*) (snapshot))
    (when build-client
      (uiop:symbol-call :fluxion.client :build-client :output-path #p"/tmp/static/fluxion.js"))
    (register-component-factory app "board"
      (lambda () (make-instance (if *patches* 'targeted-board 'board))) :recover t)
    (start app #'page :debug nil)
    (format t "~&READY ~D ~A~%" (sb-posix:getpid) (lisp-implementation-version))
    (finish-output)
    (unwind-protect
         (loop while (equal "collect" (read-line *standard-input* nil)) do
           (sb-ext:gc :full t)
           (format t "~&COLLECTED ~D ~D ~D~%" (sb-kernel:dynamic-usage)
                   (fluxion.server:app-session-count app)
                   (fluxion.server:app-sse-connection-count app))
           (finish-output))
      (stop app))))
