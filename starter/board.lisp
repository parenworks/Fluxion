(defpackage #:fieldnotes.board
  (:use #:cl #:fluxion)
  (:local-nicknames (#:db #:fluxion.db) (#:sql #:fluxion.rdb))
  (:export #:main #:add-task #:toggle-task))
(in-package #:fieldnotes.board)

(defun tasks ()
  (mapcar (lambda (row) (mapcar #'cdr row))
          (sql:sql "SELECT id, title, done, revision FROM tasks ORDER BY done, id DESC")))

(defun add-task (text)
  (let ((title (and (stringp text) (string-trim '(#\Space #\Tab #\Return #\Newline) text))))
    (when (and title (<= 1 (length title) 120))
      (db:with-transaction ()
        (sql:sql-execute "INSERT INTO tasks(title) VALUES (?)" title))
      t)))

(defun toggle-task (id revision)
  ;; Compare and update in one statement. An old tab must not undo a newer edit.
  (db:with-transaction ()
    (sql:sql-execute "UPDATE tasks SET done=1-done, revision=revision+1
                      WHERE id=? AND revision=?" id revision)
    (= 1 (cdaar (sql:sql "SELECT changes()")))))

(defun row-html (row)
  (destructuring-bind (id title done revision) row
    (spinneret:with-html-string
      (:span :class (if (zerop done) "open" "done") title)
      (:button :data-on-click "/toggle" :data-param-id id :data-param-revision revision
               :data-disable-during-request t (if (zerop done) "Finish" "Reopen")))))

(defclass summary (component)
  ((source :initarg :source :reader source))
  (:default-initargs :id "summary"))

(defmethod render ((view summary))
  (let ((rows (cell-value (source view))))
    (spinneret:with-html-string
      (:output :id "summary"
        (format nil "~D open / ~D total" (count 0 rows :key #'third) (length rows))))))

(defmethod component-mounted ((view summary) session)
  (make-effect (list (source view))
               (lambda (rows) (declare (ignore rows)) (push-component-patch session view))
               :owner view))

(defun message (text)
  (list (make-patch-event "#notice" text :mode "inner")))

(defun number-field (name params)
  (let ((value (cdr (assoc name params :test #'equal))))
    (when (and (stringp value) (<= 1 (length value) 18) (every #'digit-char-p value))
      (parse-integer value))))

(defun install (app)
  (let ((source (fluxion.db.reactive:make-reactive-query #'tasks)))
    (register-component-factory app "tasks"
      (lambda () (fx:make-keyed-collection :id "tasks" :source source :key #'first :render #'row-html))
      :recover t)
    (register-component-factory app "summary"
      (lambda () (make-instance 'summary :source source)) :recover t))
  (register-action app "/add"
    (lambda (app params)
      (declare (ignore app))
      (message (if (add-task (cdr (assoc "title" params :test #'equal)))
                   "Task added." "Enter a title of 1 to 120 characters."))))
  (register-action app "/toggle"
    (lambda (app params)
      (declare (ignore app))
      (let ((id (number-field "id" params)) (revision (number-field "revision" params)))
        (message (if (and id revision (toggle-task id revision))
                     "Task updated." "Task changed elsewhere. Check the latest state.")))))
  (lambda (app session env)
    (declare (ignore app env))
    (fieldnotes::page session
      (spinneret:with-html-string
        (:h1 "Shared tasks")
        (:raw (render (session-component session "summary")))
        (:form :data-on-submit "/add"
          (:input :name "title" :aria-label "New task" :placeholder "What needs doing?"
                  :data-fluxion-draft "title" :maxlength 120 :required t)
          (:button :type "submit" "Add task"))
        (:p :id "notice" :role "status" "Changes are shared. Your draft stays here.")
        (:raw (render (session-component session "tasks")))))))

(defun main (static)
  (let ((backend (db:connect (fluxion.db.sqlite:make-sqlite-backend
                              :database (or (uiop:getenv "TASK_DB") "tasks.db")))))
    (unwind-protect
         (progn
           (sql:sql-execute "CREATE TABLE IF NOT EXISTS tasks(
              id INTEGER PRIMARY KEY, title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0,
              revision INTEGER NOT NULL DEFAULT 0)")
           (fieldnotes::serve #'install static))
      (db:disconnect backend))))
