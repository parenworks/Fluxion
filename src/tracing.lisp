;;;; Opt-in, thread-local diagnostics. Only numeric IDs cross the capture boundary.

(in-package #:fluxion.cells)

(defstruct (reactive-trace (:conc-name trace-))
  (records nil) (truncated-p nil))

(defstruct capture
  graph trace limit
  (token (gensym))
  (link-count 0)
  (start (get-internal-real-time))
  (count 0)
  (ids (make-hash-table :test 'eq))
  (latest (make-hash-table :test 'eq)))

(defvar *capture* nil)
(defvar *cause* nil)
(defvar *links* nil)

(defmacro with-reactive-trace ((log &key (graph '(current-graph)) (limit 1024)) &body body)
  "Bind LOG to an empty trace and run BODY, preserving its return values.
Record at most LIMIT events for GRAPH on this thread. Return LOG from BODY
to inspect it later. No names, application values or rendered text are saved."
  (let ((size (gensym "LIMIT")) (owner (gensym "GRAPH")))
    `(let ((,size ,limit) (,owner ,graph))
       (check-type ,size (integer 1 *))
       (check-type ,owner graph)
       (let* ((,log (make-reactive-trace))
              (*capture* (make-capture :graph ,owner :trace ,log :limit ,size))
              (*cause* nil)
              (*links* nil))
         ,@body))))

(defun trace-events (log)
  "Return a detached chronological list of event plists. :CAUSES refers to
earlier event IDs. :NODE is a trace-local identity, :US elapsed microseconds."
  (reverse (copy-tree (trace-records log))))

(declaim (inline capturing-p))
(defun capturing-p (&optional (graph (current-graph)))
  (and *capture* (eq graph (capture-graph *capture*))))

(defun trace-step (kind node &key (graph (current-graph)) (key node) (parent *cause*)
                                    (links *links*))
  (when (capturing-p graph)
    (let ((log (capture-trace *capture*)))
      (when (>= (capture-count *capture*) (capture-limit *capture*))
        (setf (trace-truncated-p log) t)
        (return-from trace-step nil))
      (let* ((ids (capture-ids *capture*))
             (number (or (gethash node ids)
                         (setf (gethash node ids) (1+ (hash-table-count ids)))))
             (causes (when links (gethash key links)))
             (id (incf (capture-count *capture*))))
        (when causes (remhash key links))
        (push (list :id id :kind kind :node number :epoch (graph-epoch graph)
                    :us (floor (* 1000000 (- (get-internal-real-time) (capture-start *capture*)))
                               internal-time-units-per-second)
                    :causes (if causes (nreverse causes) (when parent (list parent))))
              (trace-records log))
        (setf (gethash node (capture-latest *capture*)) id)))))

(defun trace-link (source target &optional cause)
  ;; Accumulate actual triggers until the scheduler runs a coalesced target.
  (when (capturing-p)
    (let ((id (or cause (gethash source (capture-latest *capture*)))))
      (when (and id (< (capture-count *capture*) (capture-limit *capture*)))
        (unless *links* (setf *links* (make-hash-table :test 'eq)))
        ;; Bound fan-out even before the first queued target is visited.
        (unless (eql id (car (gethash target *links*)))
          (if (< (capture-link-count *capture*) (* 4 (capture-limit *capture*)))
              (progn
                (incf (capture-link-count *capture*))
                (push id (gethash target *links*)))
              (setf (trace-truncated-p (capture-trace *capture*)) t)))))))

(defun take-observer-links (observers)
  ;; Feedback writes from the first callback belong to the next round,
  ;; even if a later callback is also waiting on the same cell now.
  (when (and *links* (capturing-p))
    (let ((frozen (make-hash-table :test 'eq)))
      (loop for (nil . entry) in observers do
        (setf (gethash entry frozen) (gethash entry *links*))
        (remhash entry *links*))
      frozen)))

(defmacro with-trace-step ((kind node &rest args) &body body)
  (let ((run (gensym "RUN")))
    `(flet ((,run () ,@body))
       (if *capture*
           (let ((*cause* (trace-step ,kind ,node ,@args))) (,run))
           (,run)))))

(defun trace-dot (log)
  "Return a Graphviz DOT diagram of the captured event history.
Edges show recorded triggers, not every static dependency in the graph."
  (with-output-to-string (out)
    (format out "digraph fluxion {~%  rankdir=LR;~%")
    (dolist (event (trace-events log))
      (destructuring-bind (&key id kind node epoch causes us) event
        (declare (ignore us))
        (format out "  e~D [label=\"~(~A~) #~D\\nepoch ~D\"];~%" id kind node epoch)
        (dolist (source causes)
          (format out "  e~D -> e~D;~%" source id))))
    (when (trace-truncated-p log)
      (format out "  truncated [label=\"Trace limit reached\",shape=box];~%"))
    (format out "}~%")))
