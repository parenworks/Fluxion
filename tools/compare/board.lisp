;;;; Shared board, one SQLite writer, a live component in each session.
(require :sb-posix)
(defpackage #:fluxion.compare
  (:use #:cl #:fluxion)
  (:local-nicknames (#:db #:fluxion.db) (#:bt #:bordeaux-threads)))
(in-package #:fluxion.compare)

(defvar *app* (make-fluxion-app :port 24002 :server :woo :request-log nil
                               :static-dir #p"/tmp/static/" :reactive-scope :session))
(defvar *writer* (bt:make-lock "board updates"))
(defvar *board* (make-cell nil))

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

(defmethod handle-action ((component board) (action (eql :toggle)) params)
  (let ((id (parse-integer (cdr (assoc :id params)))))
    (assert (<= 1 id 12))
    (bt:with-lock-held (*writer*)
      (fluxion.rdb:sql-execute "UPDATE tasks SET edits = edits + 1 WHERE id = ?" id)
      (setf (cell-value *board*) (snapshot))))
  ;; All viewers, including the author, receive the committed state via SSE.
  nil)

(defun page (app session env)
  (declare (ignore app env))
  (list 200 '(:content-type "text/html")
        (list (render-page
               :title "Tasks" :csrf-token (session-csrf-token session)
               :body-html
               (with-output-to-string (s)
                 (loop for id from 1 to 12 do
                   (format s "<button data-on-click=\"/action/board/toggle?id=~D\">Toggle ~D</button>"
                           id id))
                 (write-string (render (session-component session "board")) s))))))

(db:connect (fluxion.db.sqlite:make-sqlite-backend :database "/tmp/tasks.db"))
(dolist (sql (uiop:split-string (uiop:read-file-string "tools/compare/board.sql")
                               :separator '(#\;)))
  (when (find-if-not (lambda (c) (member c '(#\Space #\Newline #\Return #\Tab))) sql)
    (fluxion.rdb:sql-execute sql)))
(setf (cell-value *board*) (snapshot))
(fluxion.client:build-client :output-path #p"/tmp/static/fluxion.js")
(register-component-factory *app* "board" (lambda () (make-instance 'board)) :recover t)
(start *app* #'page :debug nil)
(format t "~&READY ~D ~A~%" (sb-posix:getpid) (lisp-implementation-version))
(finish-output)
(unwind-protect (read-line *standard-input* nil) (stop *app*))
