;;;; A mounted collection owns one immutable rendered view, not a DOM per item.
(in-package #:fluxion.components)

(defgeneric collection-source (collection)
  (:documentation "Return the Lattice cell supplying COLLECTION's ordered items."))

(defclass keyed-collection (component)
  ((source :initarg :source :reader collection-source)
   (key :initarg :key :reader collection-key)
   (renderer :initarg :render :reader collection-renderer)
   (tag :initarg :tag :reader collection-tag)
   (lock :initform (bordeaux-threads:make-lock "keyed collection") :reader collection-lock)
   (view :initform nil :accessor collection-view))
  (:documentation "A session component that reconciles an ordered sequence by stable row key."))

(defun make-keyed-collection (&key id selector source key render (tag :ul))
  "Create a collection rooted at ID or SELECTOR (a simple #id). SOURCE is
a cell of immutable sequences. KEY returns a unique string or integer.
RENDER returns trusted inner HTML for an item, reused for EQUAL items.
TAG is :UL or :OL with LI rows, or :DIV with DIV rows. Register a fresh
instance per session with an appropriate recovery policy."
  (check-type source fluxion.cells:cell)
  (check-type key function)
  (check-type render function)
  (check-type tag (member :ul :ol :div))
  (when selector
    (unless (and (not id) (stringp selector) (alexandria:starts-with-subseq "#" selector))
      (error "Specify either :id or a simple :selector beginning with #."))
    (setf id (subseq selector 1)))
  (unless (and (stringp id) (cl-ppcre:scan "\\A[A-Za-z_][A-Za-z0-9_-]*\\z" id))
    (error "A keyed collection needs a simple DOM id."))
  (make-instance 'keyed-collection :id id :source source :key key :render render :tag tag))

;; VERSION orders source observations. REVISION advances only for visible
;; changes, so a suppressed update never creates a hole in the client cursor.
(defstruct keyed-view version revision order rows)
(defstruct keyed-row item html)

(defclass keyed-event (fluxion.protocol:sse-event)
  ((edit :initarg :edit :reader keyed-event-edit)))

(defun single-order-edit (before after)
  "Return #(key final-index) for a single insertion, move or deletion (-1)."
  ;; At the first mismatch, either the old key moved away or the new
  ;; key moved here. Reject both candidates if any other pair changed.
  (let ((start (mismatch before after :test #'equal)))
    (when (and start after)
      (let ((old (nthcdr start before)) (new (nthcdr start after)))
        (flet ((same-except (a b key)
                 (loop
                   (when (equal key (car a)) (pop a))
                   (when (equal key (car b)) (pop b))
                   (unless (and a b) (return (eq a b)))
                   (unless (equal (pop a) (pop b)) (return nil)))))
          (cond
            ((and new (same-except old new (car new)))
             (vector (car new) start))
            ((and old (same-except old new (car old)))
             (let ((to (position (car old) new :test #'equal)))
               (vector (car old) (if to (+ start to) -1))))))))))

(defun row-key (collection item)
  (let* ((value (funcall (collection-key collection) item))
         (key (etypecase value (string value) (integer (format nil "~D" value)))))
    (when (or (zerop (length key)) (find (code-char 0) key) (find #\Return key))
      (error "Invalid keyed collection row identity."))
    key))

(defun row-html (collection item key)
  (let ((html (funcall (collection-renderer collection) item)))
    (check-type html string)
    (spinneret:with-html-string
      (if (eq :div (collection-tag collection))
          (:div :data-fluxion-key key (:raw html))
          (:li :data-fluxion-key key (:raw html))))))

(defun build-keyed-view (collection items version previous)
  (let ((rows (make-hash-table :test #'equal))
        (order nil) (changed nil))
    (map nil
         (lambda (item)
           (let* ((key (row-key collection item))
                  (old (and previous (gethash key (keyed-view-rows previous)))))
             (when (gethash key rows)
               (error "Duplicate row identity in collection ~A." (component-id collection)))
             (push key order)
             (setf (gethash key rows)
                   (if (and old (equal item (keyed-row-item old)))
                       old
                       (let ((html (row-html collection item key)))
                         (unless (and old (string= html (keyed-row-html old)))
                           (push html changed))
                         (make-keyed-row :item item :html html))))))
         items)
    (setf order (nreverse order))
    (let* ((reordered (and previous (not (equal order (keyed-view-order previous)))))
           (from (if previous (keyed-view-revision previous) 0))
           (publish (and previous (or changed reordered)))
           (to (if publish (1+ from) from)))
      (values (make-keyed-view :version version :revision to :order order :rows rows)
              (when publish
                (make-instance 'keyed-event
                               :type fluxion.protocol:+patch-keyed+
                               :edit (when reordered
                                       (single-order-edit (keyed-view-order previous) order))
                               :data `(("selector" . ,(component-selector collection))
                                       ("from" . ,from) ("to" . ,to)
                                       ,@(when reordered `(("order" . ,(coerce order 'vector))))
                                       ("rows" . ,(coerce (nreverse changed) 'vector)))))))))

(defun current-keyed-view (collection)
  (bordeaux-threads:with-lock-held ((collection-lock collection))
    (collection-view collection)))

(defun refresh-keyed-view (collection publish)
  ;; Effect callbacks can arrive out of order. Read the latest source and
  ;; run user renderers outside both locks. Retry if the baseline changed.
  (loop
    (let ((previous (current-keyed-view collection)))
      (multiple-value-bind (items version)
          (fluxion.cells:cell-snapshot (collection-source collection))
        (when (and previous (>= (keyed-view-version previous) version)) (return))
        (multiple-value-bind (next event) (build-keyed-view collection items version previous)
          (bordeaux-threads:with-lock-held ((collection-lock collection))
            (when (fluxion.cells:disposed-p collection) (return))
            (when (eq previous (collection-view collection))
              (when event (funcall publish event))
              (setf (collection-view collection) next)
              (return))))))))

(defmethod render ((collection keyed-collection))
  (let ((view (or (current-keyed-view collection)
                  (build-keyed-view collection
                                    (fluxion.cells:cell-value (collection-source collection))
                                    0 nil)))
        (tag (string-downcase (collection-tag collection))))
    (with-output-to-string (out)
      (format out "<~A id=\"~A\" data-fluxion-keyed=\"~D\">"
              tag (component-id collection) (keyed-view-revision view))
      (dolist (key (keyed-view-order view))
        (write-string (keyed-row-html (gethash key (keyed-view-rows view))) out))
      (format out "</~A>" tag))))
