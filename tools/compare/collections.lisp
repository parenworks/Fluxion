;;;; Private in-memory fixture. All viewers see the same public projection.
(defpackage #:fluxion.collection-bench
  (:use #:cl #:fluxion))
(in-package #:fluxion.collection-bench)

(defun label (row)
  (spinneret:with-html-string
    (:span (format nil "~D:~D" (car row) (cdr row)))
    (when (= 2 (car row))
      (:input :type "text" :data-fluxion-draft "note" :value ""))))

(let* ((app (make-fluxion-app :port 24002 :server :woo :request-log nil
                              :static-dir #p"/tmp/static/" :reactive-scope :session))
       (writer (bt:make-lock "collection writer"))
       (serial (parse-integer (uiop:getenv "FX_TASKS")))
       (items (make-cell (loop for id from 1 to serial collect (cons id 0))))
       (limit (when (uiop:getenv "PAGE_SIZE") (parse-integer (uiop:getenv "PAGE_SIZE"))))
       (offset (make-cell 0))
       (filtered (make-cell nil))
       (sorted (make-cell nil))
       (visible (make-computed
                 (lambda ()
                   (let ((all (cell-value items)) (even (cell-value filtered)))
                     (if limit
                         (collection-page all limit :offset (cell-value offset)
                           :test (when even (lambda (row) (evenp (car row)))))
                         (let ((rows (if even (remove-if #'oddp all :key #'car) all)))
                           (if (cell-value sorted) (sort (copy-list rows) #'> :key #'car) rows))))))))
  (fluxion.client:build-client :output-path #p"/tmp/static/fluxion.js")
  (register-component-factory app "list"
    (lambda () (make-keyed-collection :id "list" :source visible :key #'car :render #'label))
    :recover t)
  (flet ((action (path fn)
           (register-action app path
             (lambda (app params)
               (declare (ignore app params))
               (bt:with-lock-held (writer) (funcall fn (cell-value items)))
               nil))))
    (action "/insert" (lambda (old)
                        (setf (cell-value items) (append old (list (cons (incf serial) 0))))))
    (action "/move" (lambda (old)
                      (setf (cell-value items) (cons (car (last old)) (butlast old)))))
    (action "/edit" (lambda (old)
                      (let ((row (assoc 2 old)))
                        (setf (cell-value items) (substitute (cons 2 (1+ (cdr row))) row old)))))
    (action "/delete" (lambda (old)
                        (assert (= serial (caar old)))
                        (setf (cell-value items) (rest old))))
    (action "/filter" (lambda (old) (declare (ignore old))
                        (setf (cell-value filtered) (not (cell-value filtered)))))
    (when limit
      (action "/next" (lambda (old) (declare (ignore old)) (incf (cell-value offset) limit)))
      (action "/previous" (lambda (old) (declare (ignore old)) (decf (cell-value offset) limit))))
    (action "/sort" (lambda (old) (declare (ignore old))
                      (setf (cell-value sorted) (not (cell-value sorted))))))
  (unwind-protect
       (progn
         (start app
                (lambda (app session env)
                  (declare (ignore app env))
                  (list 200 '(:content-type "text/html")
                        (list (render-page
                               :csrf-token (session-csrf-token session)
                               :head-html "<link rel=\"icon\" href=\"data:,\">
                                           <meta name=\"fluxion-stream\" content=\"compact-v1\">"
                               :body-html (render (session-component session "list"))))))
                :debug nil)
         (uiop:run-program '("env" "HOME=/tmp" "XDG_CONFIG_HOME=/tmp/config"
                             "node" "tools/compare/collections.cjs")
                           :output t :error-output t))
    (stop app))
  (assert (zerop (fluxion.server:app-session-count app)))
  (assert (null (fluxion.cells:cell-watchers visible))))
