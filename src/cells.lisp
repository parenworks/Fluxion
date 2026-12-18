;;;; -*- encoding:utf-8 -*-
;;;; Fluxion - Reactive cells
;;;;
;;;; A cell is a container for a single value that notifies watchers
;;;; when it changes.  This is the foundation for the reactive layer:
;;;;
;;;;   v0.3 - cells with watchers
;;;;   v0.4 - computed cells with automatic dependency tracking
;;;;   v0.5 - propagators (this file)
;;;;   v0.6 - glitch-free transactions (height-based topological scheduling)

(in-package #:fluxion.cells)

;;; -------------------------------------------------------
;;; Thread safety
;;; -------------------------------------------------------
;;;
;;; Graph selection does not lock. Once a thread enters a graph, all
;;; nested operations must belong to that graph, including callbacks.

(defstruct (graph (:constructor make-graph ()))
  "An independent reactive domain with its own transaction lock."
  (clock 0 :type (integer 0 *))
  (lock (bordeaux-threads:make-recursive-lock "fluxion-graph") :read-only t))

(defvar *current-graph* (make-graph))
(defvar *held-graph* nil)
(defvar *effect-jobs* :inactive
  "Thread-local delivery queue, shared by writes from an effect callback.")

(defvar *cell-lock*
  (graph-lock *current-graph*)
  "Recursive lock of the selected graph. Use WITH-CELL-LOCK to enter it.")

(defun current-graph ()
  "Return the graph selected for new cells and explicit transactions."
  *current-graph*)

(define-condition graph-mismatch (error) ()
  (:documentation "An operation attempted to nest locks or dependencies across graphs.")
  (:report (lambda (condition stream)
             (declare (ignore condition))
             (write-string "Cannot enter a second reactive graph. Transfer a snapshot outside the transaction." stream))))

(defmacro with-graph ((graph) &body body)
  "Select GRAPH for BODY without locking it. Use WITH-TRANSACTION to batch writes."
  (let ((g (gensym "GRAPH")))
    `(let ((,g ,graph))
       (when (and *held-graph* (not (eq ,g *held-graph*)))
         (error 'graph-mismatch))
       (let ((*current-graph* ,g)
             (*cell-lock* (graph-lock ,g)))
         ,@body))))

(defmacro with-effect-delivery (&body body)
  ;; Only the outermost lock drains. Effect writes append to a later wave.
  (let ((run (gensym "RUN")))
    `(flet ((,run () ,@body))
       (if (eq *effect-jobs* :inactive)
           (let ((*effect-jobs* nil))
             (multiple-value-prog1 (,run)
               (when *effect-jobs* (drain-effects))))
           (,run)))))

(defmacro with-graph-lock ((graph) &body body)
  ;; Avoid acquiring the same recursive mutex for each dependency read.
  (let ((g (gensym "GRAPH")) (run (gensym "RUN")))
    `(let ((,g ,graph))
       (flet ((,run () ,@body))
         (declare (inline ,run))
         (if (eq ,g *held-graph*)
             (,run)
             (with-graph (,g)
               (with-effect-delivery
                 (bordeaux-threads:with-recursive-lock-held (*cell-lock*)
                   (let ((*held-graph* ,g))
                     (,run))))))))))

(defmacro with-cell-lock (&body body)
  "Execute BODY while holding the selected graph's lock."
  `(with-graph-lock (*current-graph*) ,@body))

(defun graph-epoch (&optional (graph (current-graph)))
  "Read GRAPH's logical update clock. Epochs are local to a graph, not durable revisions."
  (with-graph-lock (graph) (graph-clock graph)))

(defgeneric graph-of (node)
  (:documentation "Return the owning graph of a cell, propagator or effect."))

(defclass graph-node ()
  ((graph :initform (current-graph) :reader graph-of :type graph)))

;;; -------------------------------------------------------
;;; Pending events (dynamic collection during action handling)
;;; -------------------------------------------------------

(defvar *pending-events* nil
  "When bound to a list, cell-triggered watchers append SSE events here.
Bound by the action dispatch machinery so that cell changes during an
action automatically produce patch events in the response.")

(defun collect-event (event)
  "Append EVENT to *pending-events* if we are inside an action dispatch."
  (when *pending-events*
    (push event (car *pending-events*))))

(defun collect-events (events)
  "Append a list of EVENTS to *pending-events*."
  (when *pending-events*
    (dolist (e events)
      (push e (car *pending-events*)))))

(defun drain-pending-events ()
  "Return and clear all pending events collected during this action.
Returns them in the order they were collected."
  (when *pending-events*
    (prog1 (nreverse (car *pending-events*))
      (setf (car *pending-events*) nil))))

;;; -------------------------------------------------------
;;; Transaction system (glitch-free propagation)
;;; -------------------------------------------------------
;;;
;;; Without transactions, a diamond dependency (A->B, A->C, B->D, C->D)
;;; causes D to see an inconsistent intermediate state (glitch) because B
;;; fires before C has updated.
;;;
;;; Mark the affected graph before flushing. Visit in discovery order;
;;; each read settles pending inputs, including newly selected branches.
;;; Watchers observe settled values. Feedback writes start another round.

;;; -------------------------------------------------------
;;; Convergence safety
;;; -------------------------------------------------------
;;;
;;; A propagator cycle whose fixed point is irrational (e.g. Newton's
;;; method for sqrt(2)) will never converge with exact rational
;;; arithmetic, causing tx-flush to loop forever while numerators and
;;; denominators grow exponentially.  Three defences:
;;;
;;;   1. *max-propagation-rounds* - hard iteration cap on tx-flush.
;;;   2. Cell :test keyword - custom approximate equality (already in API).
;;;   3. rational-too-large-p - detects runaway rational growth.

(define-condition propagation-limit-exceeded (error)
  ((rounds    :initarg :rounds    :reader propagation-limit-rounds)
   (remaining :initarg :remaining :reader propagation-limit-remaining))
  (:report (lambda (c s)
             (format s "Propagation did not converge after ~D rounds (~D items still queued)."
                     (propagation-limit-rounds c)
                     (propagation-limit-remaining c)))))

(defvar *max-propagation-rounds* 100
  "Maximum number of propagation and feedback rounds before signalling
PROPAGATION-LIMIT-EXCEEDED.  Set to NIL to disable the cap (not recommended).")

(defvar *transaction* nil
  "When non-nil, a transaction is active and notifications are deferred.
Bound to a transaction struct by WITH-TRANSACTION.")

(defvar *implicit-transactions* t
  "When true, a single source write settles the graph before notifying watchers.
Bind to NIL for the legacy immediate, possibly glitching propagation order.")

(defstruct tx
  epoch
  (queue nil)
  (pending (make-hash-table :test 'eq))
  (propagators nil)
  (observers nil)
  (originals (make-hash-table :test 'eq))
  (effects nil)
  (effect-changes nil)
  (patches nil)
  (flushing-p nil))

(defun change-epoch ()
  ;; Called under the owning graph's lock. Delay allocation until an
  ;; accepted change so empty batches and equal writes cost no epoch.
  (if *transaction*
      (or (tx-epoch *transaction*)
          (setf (tx-epoch *transaction*) (incf (graph-clock *held-graph*))))
      (incf (graph-clock *held-graph*))))

(defmacro with-transaction (&body body)
  "Batch writes in BODY. Settle computed dependencies and propagators
before delivering coalesced watcher notifications. This is not rollback.
Transactions nest: only the outermost transaction flushes.
The outermost transaction locks the current graph. In a worker thread,
select the owner with WITH-GRAPH before starting the transaction."
  (let ((outer (gensym "OUTER-")))
    `(let ((,outer *transaction*))
       (if ,outer
           (progn ,@body)
           (with-cell-lock
             (let ((*transaction* (make-tx)) (*links* nil))
               (multiple-value-prog1 (progn ,@body)
                 (tx-flush *transaction*))))))))

;;; -------------------------------------------------------
;;; Cell class
;;; -------------------------------------------------------

(defgeneric cell-name (cell)
  (:documentation "Optional name (string or symbol) for debugging and print representation."))

(defgeneric cell-watchers (cell)
  (:documentation "List of watcher entries called with (new-value old-value) on change."))

(defgeneric cell-test (cell)
  (:documentation "Equality function used to detect value changes (default #'equal). The cell only notifies watchers when the new value differs by this test."))

(defgeneric cell-height (cell)
  (:documentation "Graph height for inspection: 0 for base cells, max(dependency heights) + 1 for computed cells."))

(defclass cell (graph-node)
  ((value    :initarg :value
             :initform nil
             :documentation "The current value held by this cell.")
   (version :initform 0 :type (integer 0 *))
   (changed-at :type (integer 0 *))
   (verified-at :type (integer 0 *))
   (name     :initarg :name
             :accessor cell-name
             :initform nil
             :type (or null string symbol)
             :documentation "Optional name for debugging.")
   (watchers :initform nil
             :accessor cell-watchers
             :documentation "List of functions called with (new-value old-value) on change.")
   (equalfn  :initarg :test
             :accessor cell-test
             :initform #'equal
             :documentation "Comparison function to detect value changes.")
   (height   :initarg :height
             :accessor cell-height
             :initform 0
             :type fixnum
             :documentation "Topological height. 0 for base cells, max(dep)+1 for derived."))
  (:documentation "A reactive value container that notifies watchers on change."))

(defmethod initialize-instance :after ((cell cell) &key)
  (let ((epoch (graph-epoch (graph-of cell))))
    (setf (slot-value cell 'changed-at) epoch
          (slot-value cell 'verified-at) epoch)))

(defun cell-version (cell)
  "Count accepted value changes since construction, including changes within one epoch."
  (with-graph-lock ((graph-of cell)) (slot-value cell 'version)))

(defun cell-changed-at (cell)
  "Graph epoch when CELL last changed value, or its construction epoch."
  (with-graph-lock ((graph-of cell)) (slot-value cell 'changed-at)))

(defun cell-verified-at (cell)
  "Graph epoch when CELL was last initialized, changed, evaluated or checked by settlement."
  (with-graph-lock ((graph-of cell)) (slot-value cell 'verified-at)))

(defun make-cell (value &key name (test #'equal))
  "Create a new cell with initial VALUE."
  (make-instance 'cell :value value :name name :test test))

(defmethod print-object ((c cell) stream)
  (print-unreadable-object (c stream :type t :identity t)
    (when (cell-name c)
      (format stream "~A " (cell-name c)))
    (format stream "~S" (slot-value c 'value))))

;;; -------------------------------------------------------
;;; Reading and writing
;;; -------------------------------------------------------

(defvar *tracking-reads* nil
  "When bound to a list, cell reads are recorded here for dependency tracking.
Used by computed cells to discover their dependencies.")

(defun cell-value (cell)
  "Read the current value of CELL.
When called inside a computed cell's thunk, records the read for dependency tracking.
Thread-safe: acquires the cell graph lock."
  (with-graph-lock ((graph-of cell))
    (when *tracking-reads*
      (when (and *transaction* (tx-flushing-p *transaction*))
        (tx-settle *transaction* cell))
      (pushnew cell (car *tracking-reads*)))
    (slot-value cell 'value)))

(defun cell-snapshot (cell)
  "Read value, version, changed epoch and verified epoch together as four values.
Tracks the value as a dependency like CELL-VALUE. The value is not copied."
  (with-graph-lock ((graph-of cell))
    (values (cell-value cell) (slot-value cell 'version)
            (slot-value cell 'changed-at) (slot-value cell 'verified-at))))

(declaim (inline store-change))
(defun store-change (cell value epoch)
  (incf (slot-value cell 'version))
  (setf (slot-value cell 'changed-at) epoch
        (slot-value cell 'verified-at) epoch
        (slot-value cell 'value) value))

(defun (setf cell-value) (new-value cell)
  "Set CELL to NEW-VALUE. Notifies watchers if the value changed.
Inside a transaction, downstream notifications are deferred.
Thread-safe: acquires the cell graph lock."
  (with-graph-lock ((graph-of cell))
    (let ((old-value (slot-value cell 'value)))
      (unless (funcall (cell-test cell) old-value new-value)
        (flet ((write-value ()
                 (store-change cell new-value (change-epoch))
                 (when *capture* (trace-step :write cell))
                 (when (cell-watchers cell)
                   (notify-watchers cell new-value old-value))))
          (if (and *implicit-transactions* (not *transaction*) (cell-watchers cell))
              (with-transaction (write-value))
              (write-value))))))
  new-value)

;;; -------------------------------------------------------
;;; Watchers
;;; -------------------------------------------------------

;;; Watcher entries: a watcher is either a plain function or a tagged
;;; entry that carries a reference to the target cell (for transaction
;;; scheduling).  We use a simple struct wrapper.

(defstruct cell-watcher
  "A watcher entry pairing a callback with an optional target cell for transaction ordering."
  (fn     nil :type (or function null))
  (target nil)
  (owner nil)
  (cleanup nil))

(defun watch (cell fn &key target owner)
  "Register FN as a watcher on CELL.
FN is called with (new-value old-value) whenever the cell changes.
Inside a transaction, ordinary watchers receive the settled value and
the first old value once per round, unless these compare equal.
TARGET optionally references the downstream cell (for transaction scheduling).
OWNER optionally removes the watcher when disposed.
Thread-safe: acquires the cell graph lock.
Returns the watcher entry."
  (with-graph-lock ((graph-of cell))
    (when (and (typep target 'graph-node)
               (not (eq (graph-of target) (current-graph))))
      (error 'graph-mismatch))
    (when owner (check-type owner resource-scope))
    (let ((entry (make-cell-watcher :fn fn :target target :owner owner)))
      (push entry (cell-watchers cell))
      (when owner
        (setf (cell-watcher-cleanup entry) (lambda () (unwatch cell entry)))
        (on-dispose owner (cell-watcher-cleanup entry)))
      entry)))

(defun unwatch (cell entry)
  "Remove a watcher ENTRY from CELL's watchers.
ENTRY may be a cell-watcher struct or the original function.
Thread-safe: acquires the cell graph lock."
  (with-graph-lock ((graph-of cell))
    (setf (cell-watchers cell)
          (remove-if
           (lambda (w)
             (when (or (eq w entry) (and (cell-watcher-p w) (eq entry (cell-watcher-fn w))))
               (when (and (cell-watcher-p w) (cell-watcher-owner w))
                 (forget-cleanup (cell-watcher-owner w) (cell-watcher-cleanup w))
                 (setf (cell-watcher-owner w) nil (cell-watcher-cleanup w) nil))
               t))
           (cell-watchers cell))))
  entry)

(defun watcher-target (entry)
  "Return the target cell of a watcher entry, or NIL."
  (when (cell-watcher-p entry)
    (cell-watcher-target entry)))

(defun watcher-active-p (entry)
  ;; A newer cleanup can write a cell before its older subscription is detached.
  (or (not (cell-watcher-p entry))
      (not (cell-watcher-owner entry))
      (not (disposed-p (cell-watcher-owner entry)))))

;;; Effects observe final values, not individual rounds of watcher feedback.

(defclass effect (graph-node)
  ((inputs :initarg :inputs :accessor effect-inputs)
   (fn :initarg :fn :accessor effect-fn)
   (scheduler :initarg :scheduler :accessor effect-scheduler)
   (owner :initarg :owner :accessor effect-owner)
   (cleanup :initform nil :accessor effect-cleanup)
   (subscriptions :initform nil :accessor effect-subscriptions))
  (:documentation "A disposable subscription to a settled tuple of cell values."))

(defmethod disposed-p ((effect effect))
  (with-graph-lock ((graph-of effect))
    (or (null (effect-fn effect))
        (and (effect-owner effect) (disposed-p (effect-owner effect))))))

(defmethod dispose ((effect effect))
  (with-graph-lock ((graph-of effect))
    (when (effect-fn effect)
      (dolist (pair (effect-subscriptions effect))
        (unwatch (car pair) (cdr pair)))
      (when (effect-owner effect)
        (forget-cleanup (effect-owner effect) (effect-cleanup effect)))
      (setf (effect-subscriptions effect) nil (effect-inputs effect) nil
            (effect-owner effect) nil (effect-cleanup effect) nil
            (effect-scheduler effect) nil (effect-fn effect) nil)
      t)))

(defstruct (effect-job (:constructor make-effect-job (effect values cause)))
  effect values cause)

(defun queue-effect (effect)
  (unless (disposed-p effect)
    (let ((values (mapcar (lambda (cell) (slot-value cell 'value)) (effect-inputs effect)))
          (cause (when (and *capture* (capturing-p))
                   (cons (capture-token *capture*) (trace-step :effect-queued effect)))))
      (push (make-effect-job effect values cause) *effect-jobs*))))

(defun make-effect (inputs fn &key owner (scheduler #'funcall))
  "Subscribe FN to a nonempty list of cells in one graph. No initial call.
After a net change, pass final values as positional arguments once per outer
transaction. SCHEDULER receives a zero-argument job after graph unlock;
by default it runs on the writing thread. Dispose the handle or its OWNER
to detach subscriptions and invalidate jobs that have not yet started."
  (check-type inputs cons)
  (check-type fn function)
  (check-type scheduler function)
  (when owner (check-type owner resource-scope))
  (let ((graph (graph-of (first inputs))))
    (dolist (cell inputs)
      (check-type cell cell)
      (unless (eq graph (graph-of cell)) (error 'graph-mismatch)))
    (with-graph-lock (graph)
      (let* ((effect (make-instance 'effect :inputs (copy-list inputs) :fn fn
                                    :owner owner :scheduler scheduler))
             (immediate (lambda (new old)
                          (declare (ignore new old))
                          (queue-effect effect))))
        (dolist (cell (remove-duplicates inputs))
          (push (cons cell (watch cell immediate :target effect))
                (effect-subscriptions effect)))
        (when owner
          (setf (effect-cleanup effect) (lambda () (dispose effect)))
          (on-dispose owner (effect-cleanup effect)))
        effect))))

(defun dispatch-effect (job)
  ;; A scheduler may retain the job across unmount or run it on another thread.
  (let* ((effect (effect-job-effect job))
         (graph (graph-of effect))
         (cause (effect-job-cause job)))
    (flet ((claim (reader)
             (with-graph-lock (graph)
               (unless (disposed-p effect) (funcall reader effect)))))
      (let ((scheduler (claim #'effect-scheduler)))
        (when scheduler
          (funcall scheduler
                   (lambda ()
                     (with-graph (graph)
                       (let ((fn (claim #'effect-fn)))
                         (when fn
                           ;; Keep neither the recorder nor a graph-wide trace
                           ;; binding alive when a scheduler defers the job.
                           (with-trace-step (:effect effect
                                             :parent (when (eq (car cause) (capture-token *capture*))
                                                       (cdr cause)))
                             (apply fn (effect-job-values job)))))))))))))

(defun drain-effects ()
  (let ((failure nil))
    (loop for wave from 1 while *effect-jobs* do
      (when (and *max-propagation-rounds* (> wave *max-propagation-rounds*))
        (error 'propagation-limit-exceeded :rounds wave :remaining (length *effect-jobs*)))
      (dolist (job (nreverse (shiftf *effect-jobs* nil)))
        (handler-case (dispatch-effect job)
          (error (e) (unless failure (setf failure e))))))
    (when failure (error failure))))

(defun notify-watchers (cell new-value old-value)
  "Schedule a change in a transaction, or deliver it synchronously."
  (dolist (entry (cell-watchers cell))
    (if *transaction*
        (tx-schedule *transaction* cell entry old-value)
        (when (watcher-active-p entry)
          (funcall (if (cell-watcher-p entry) (cell-watcher-fn entry) entry)
                   new-value old-value)))))

;;; -------------------------------------------------------
;;; Component integration
;;; -------------------------------------------------------

(defgeneric patch-connected (component mode)
  (:documentation "Render a connected target. The web system supplies the component method."))

(defun connect (cell component &key (mode "morph")
                                   (owner (when (typep component 'resource-scope) component)))
  "Connect CELL to COMPONENT so that changes auto-patch.
When CELL's value changes, COMPONENT is re-rendered and a patch event
is collected into *pending-events* (if bound).
Transactions coalesce patches for the same component and mode.
The component owns the subscription by default. Pass :OWNER NIL for manual lifetime.
Returns the watcher entry (useful for later disconnection)."
  (watch cell
    (lambda (new old)
      (declare (ignore new old))
      (if *transaction*
          (let ((key (cons component mode)))
            (pushnew key (tx-patches *transaction*) :test #'equal)
            (when *capture*
              (trace-link cell (find key (tx-patches *transaction*) :test #'equal) *cause*)))
          (patch-connected component mode)))
    :owner owner))

(defun disconnect (cell watcher)
  "Remove a previously connected watcher from CELL."
  (unwatch cell watcher))

;;; -------------------------------------------------------
;;; Computed cells
;;; -------------------------------------------------------

(defgeneric computed-dependencies (computed-cell)
  (:documentation "List of cells this computed cell depends on. Automatically tracked and updated on each recomputation."))

(defclass computed-cell (cell)
  ((thunk        :initarg :thunk
                 :accessor computed-thunk
                 :documentation "Zero-argument function that computes the value.")
   (dependencies :initform nil
                 :accessor computed-dependencies
                 :documentation "List of cells this computed depends on.")
   (update-fn    :initform nil
                 :accessor computed-update-fn
                 :documentation "The watcher function installed on dependencies."))
  (:documentation "A cell whose value is derived from other cells.
The thunk is re-run whenever a dependency changes, and watchers on
this cell are notified if the computed value changes."))

(defun make-computed (thunk &key name (test #'equal))
  "Create a computed cell. THUNK is a zero-argument function that reads
other cells to produce a value. Dependencies are tracked automatically.
All dependencies must belong to the current graph."
  (with-cell-lock
    (let ((c (make-instance 'computed-cell :thunk thunk :name name :test test)))
      (recompute-locked c :initial)
      c)))

(defun recompute (computed)
  "Recalculate COMPUTED's value by running its thunk.
Discovers dependencies via *tracking-reads* and rewires watchers.
Updates height to max(dep heights) + 1 for graph inspection."
  (with-graph-lock ((graph-of computed))
    (recompute-locked computed :manual)))

(defun recompute-locked (computed &optional mode)
  (let* ((*tracking-reads* (list nil))
         (new-value (funcall (computed-thunk computed)))
         (new-deps (car *tracking-reads*))
         (old-deps (computed-dependencies computed)))
    ;; Update height: max(dependency heights) + 1
    (setf (cell-height computed)
          (1+ (reduce #'max new-deps :key #'cell-height :initial-value 0)))
    ;; Rewire watchers on dependencies
    (let ((update-fn (computed-update-fn computed)))
      (unless update-fn
        (setf update-fn (lambda (nv ov)
                          (declare (ignore nv ov))
                          ;; Immediate propagation already holds the source lock.
                          (recompute-locked computed)))
        (setf (computed-update-fn computed) update-fn))
      ;; Remove old watchers
      (dolist (dep old-deps)
        (unless (member dep new-deps)
          ;; Find and remove the watcher entry for this computed
          (setf (cell-watchers dep)
                (remove-if (lambda (w)
                             (and (cell-watcher-p w)
                                  (eq (cell-watcher-target w) computed)))
                           (cell-watchers dep)))))
      ;; Add new watchers with target reference for transaction scheduling
      (dolist (dep new-deps)
        (unless (member dep old-deps)
          (watch dep update-fn :target computed)))
      (setf (computed-dependencies computed) new-deps))
    (let ((old-value (slot-value computed 'value)))
      (cond ((eq mode :initial)
             (setf (slot-value computed 'value) new-value))
            ((funcall (cell-test computed) old-value new-value)
             (when *capture* (trace-step :unchanged computed))
             (setf (slot-value computed 'verified-at) (graph-clock *held-graph*)))
            (t
             (store-change computed new-value
                           (if (eq mode :manual) (change-epoch) (graph-clock *held-graph*)))
             (when *capture* (trace-step :compute computed))
             (notify-watchers computed new-value old-value))))
    new-value))

;;; -------------------------------------------------------
;;; Propagators
;;; -------------------------------------------------------
;;; A propagator connects input cells to output cells via a function.
;;; When any input changes, the function fires and writes results to
;;; the outputs.  The cell equality check prevents infinite loops in
;;; bidirectional networks - propagation stops when values converge.
;;;
;;; CL's exact rational arithmetic makes bidirectional numeric
;;; propagators converge perfectly (no floating-point oscillation).

(defgeneric propagator-name (propagator)
  (:documentation "Optional name (string or symbol) for debugging and print representation."))

(defgeneric propagator-inputs (propagator)
  (:documentation "List of input cells that trigger this propagator when changed."))

(defgeneric propagator-outputs (propagator)
  (:documentation "List of output cells written by this propagator when it fires."))

(defclass propagator (graph-node)
  ((name     :initarg :name
             :accessor propagator-name
             :initform nil
             :documentation "Optional name for debugging.")
   (inputs   :initarg :inputs
             :accessor propagator-inputs
             :documentation "List of input cells.")
   (outputs  :initarg :outputs
             :accessor propagator-outputs
             :documentation "List of output cells.")
   (fn       :initarg :fn
             :accessor propagator-fn
             :documentation "Function: receives input values as arguments, returns output value(s).")
   (installed-watchers :initform nil
                       :accessor propagator-installed-watchers
                       :documentation "Watcher functions installed on input cells.")
   (active-p :initform nil
             :accessor propagator-active-p
             :documentation "Re-entrance guard. Prevents direct cycles."))
  (:documentation "A propagator connects input cells to output cells.
When any input cell changes, the function is applied to all input values
and the result(s) written to the output cell(s)."))

(defun make-propagator (&key inputs fn outputs name)
  "Create and activate a propagator.
FN receives the current values of INPUTS as arguments.
For a single output, FN returns one value.
For multiple outputs, FN returns a list of values.
All endpoints must share one graph, which also owns the propagator."
  (let ((endpoint (or (first inputs) (first outputs))))
    (with-graph-lock ((if endpoint (graph-of endpoint) (current-graph)))
      (flet ((check-owner (cell)
               (unless (eq (graph-of cell) (current-graph))
                 (error 'graph-mismatch))))
        (mapc #'check-owner inputs)
        (mapc #'check-owner outputs))
      (let ((p (make-instance 'propagator
                              :inputs inputs :fn fn :outputs outputs :name name)))
        (install-propagator p)
        (handler-case (fire-propagator p)
          (error (e)
            (remove-propagator p)
            (error e)))
        p))))

(defmethod print-object ((p propagator) stream)
  (print-unreadable-object (p stream :type t :identity t)
    (when (propagator-name p)
      (format stream "~A " (propagator-name p)))
    (format stream "~D->~D"
            (length (propagator-inputs p))
            (length (propagator-outputs p)))))

(defun install-propagator (propagator)
  "Install watchers on all input cells so the propagator fires on change."
  (let ((watcher (lambda (new-value old-value)
                   (declare (ignore new-value old-value))
                   (fire-propagator propagator))))
    (dolist (input (propagator-inputs propagator))
      (watch input watcher :target propagator))
    (setf (propagator-installed-watchers propagator) (list watcher))))

(defun fire-propagator (propagator)
  "Run the propagator: read inputs, apply function, write outputs.
Returns immediately if this propagator is already firing (re-entrance guard).
Wraps output writes in a transaction to prevent glitches."
  (with-graph-lock ((graph-of propagator))
    (fire-propagator-locked propagator)))

(defun fire-propagator-locked (propagator)
  (when (propagator-active-p propagator)
    (return-from fire-propagator-locked))
  (setf (propagator-active-p propagator) t)
  (unwind-protect
      (with-transaction
        (with-trace-step (:propagate propagator)
          (let* ((input-values (mapcar #'cell-value (propagator-inputs propagator)))
                 (result (apply (propagator-fn propagator) input-values))
                 (outputs (propagator-outputs propagator)))
            (if (= (length outputs) 1)
                (setf (cell-value (first outputs)) result)
                (loop for cell in outputs
                      for value in (if (listp result) result (list result))
                      do (setf (cell-value cell) value))))))
    (setf (propagator-active-p propagator) nil)))

(defun remove-propagator (propagator)
  "Remove the propagator's watchers from its input cells."
  (with-graph-lock ((graph-of propagator))
    (dolist (watcher (propagator-installed-watchers propagator))
      (dolist (input (propagator-inputs propagator))
        (unwatch input watcher)))
    (setf (propagator-installed-watchers propagator) nil)))

;;; -------------------------------------------------------
;;; Transaction scheduling
;;; -------------------------------------------------------

(defun tx-mark (tx cell &optional (state :dirty))
  ;; A direct input changed (:dirty). More distant descendants only need
  ;; checking: an intermediate result may compare equal and stop propagation.
  (let ((prior (gethash cell (tx-pending tx))))
    (cond ((null prior)
           (setf (gethash cell (tx-pending tx)) state)
           (push cell (tx-queue tx))
           (dolist (entry (cell-watchers cell))
             (let ((target (watcher-target entry)))
               (when (typep target 'computed-cell)
                 (tx-mark tx target :check)))))
          ((and (eq prior :check) (eq state :dirty))
           (setf (gethash cell (tx-pending tx)) :dirty)))))

(defun tx-schedule (tx cell entry old)
  (let ((target (watcher-target entry)))
    (when *capture* (trace-link cell (or target entry)))
    (typecase target
      (cell (tx-mark tx target))
      (propagator (pushnew target (tx-propagators tx)))
      (effect
       ;; Unlike ordinary observers, retain originals across every feedback round.
       (let* ((table (or (tx-effect-changes tx)
                         (setf (tx-effect-changes tx) (make-hash-table :test 'eq))))
              (changes (gethash target table)))
         (unless changes (push target (tx-effects tx)))
         (unless (assoc cell changes)
           (push (cons cell old) (gethash target table)))))
      (t
       ;; Keep the first old value even for multiple writes or a NIL value.
       (unless (nth-value 1 (gethash entry (tx-originals tx)))
         (setf (gethash entry (tx-originals tx)) old)
         (push (cons cell entry) (tx-observers tx)))))))

(defun tx-settle (tx cell)
  (let* ((pending (tx-pending tx))
         (state (gethash cell pending)))
    (when state
      (when (eq state :running)
        (error "Circular computed dependency at ~S." cell))
      (when (eq state :check)
        (dolist (dep (computed-dependencies cell))
          (tx-settle tx dep)))
      (cond ((eq (gethash cell pending) :dirty)
             (setf (gethash cell pending) :running)
             (if (typep cell 'computed-cell)
                 (recompute-locked cell)
                 (let ((value (slot-value cell 'value)))
                   (notify-watchers cell value value))))
            (t
             ;; A dependency may have changed height without changing value.
             (setf (cell-height cell)
                   (1+ (reduce #'max (computed-dependencies cell)
                               :key #'cell-height :initial-value 0))
                   (slot-value cell 'verified-at) (graph-clock *held-graph*))))
      (remhash cell pending))))

(defun tx-deliver (tx)
  (let* ((observers (nreverse (tx-observers tx)))
         (links (when *capture* (take-observer-links observers)))
         (originals (tx-originals tx)))
    (setf (tx-observers tx) nil
          (tx-originals tx) (make-hash-table :test 'eq))
    ;; A feedback watcher can write a cell watched by a later callback.
    ;; Freeze this round's arguments before starting the next round.
    (loop for (cell . entry) in observers
          for value = (slot-value cell 'value)
          do (setf (gethash entry originals) (cons value (gethash entry originals))))
    (loop for (cell . entry) in observers
          for (new . old) = (gethash entry originals)
          when (and (member entry (cell-watchers cell))
                    (watcher-active-p entry)
                    (not (funcall (cell-test cell) old new)))
            do (with-trace-step (:notify entry :links links)
                 (funcall (if (cell-watcher-p entry) (cell-watcher-fn entry) entry)
                          new old)))))

(defun tx-flush (tx)
  (setf (tx-flushing-p tx) t)
  (loop for round from 1
        while (or (tx-queue tx) (tx-propagators tx) (tx-observers tx)) do
    (when (and *max-propagation-rounds* (> round *max-propagation-rounds*))
      (error 'propagation-limit-exceeded :rounds round
             :remaining (+ (length (tx-queue tx)) (length (tx-propagators tx))
                           (length (tx-observers tx)))))
    ;; Heights can be stale after a branch switch. TX-SETTLE already
    ;; enforces dependency order, so no global comparison sort is needed.
    (dolist (cell (nreverse (shiftf (tx-queue tx) nil)))
      (tx-settle tx cell))
    (dolist (p (nreverse (shiftf (tx-propagators tx) nil)))
      (when (propagator-installed-watchers p)
        (fire-propagator p)))
    (when (and (tx-observers tx) (not (tx-queue tx)) (not (tx-propagators tx)))
      (tx-deliver tx)))
  (dolist (patch (nreverse (tx-patches tx)))
    (with-trace-step (:render (car patch) :key patch)
      (patch-connected (car patch) (cdr patch))))
  (loop for effect in (nreverse (tx-effects tx))
        for changes = (gethash effect (tx-effect-changes tx))
        when (loop for (cell . old) in changes
                   thereis (not (funcall (cell-test cell) old (slot-value cell 'value))))
          do (queue-effect effect)))

;;; -------------------------------------------------------
;;; Rational size guard
;;; -------------------------------------------------------

(defun rational-too-large-p (value &optional (limit (expt 2 128)))
  "Return T if VALUE is a rational whose numerator or denominator
exceeds LIMIT (default 2^128).  Useful for detecting runaway growth
in propagator cycles that converge to irrational fixed points."
  (and (rationalp value)
       (or (> (abs (numerator value)) limit)
           (> (abs (denominator value)) limit))))
