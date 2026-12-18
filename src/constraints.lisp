;;;; Explicit constraint networks. No subscriptions or changes to ordinary settlement.

(in-package #:fluxion.cells)

(defstruct (constraint (:constructor %make-constraint (inputs output fn name)))
  "One directed equation in an explicit constraint network."
  (inputs nil :read-only t) (output nil :read-only t)
  (fn nil :read-only t) (name nil :read-only t))

(defun make-constraint (&key inputs output fn name)
  "Describe one equation OUTPUT = FN(INPUTS) on ordinary source cells.
FN must be pure and use only its arguments. This installs no watchers."
  (check-type fn function)
  (dolist (cell (cons output inputs))
    (unless (eq (class-of cell) (find-class 'cell))
      (error "Constraint endpoints must be ordinary source cells, not ~S." cell))
    (unless (eq (graph-of output) (graph-of cell)) (error 'graph-mismatch)))
  (%make-constraint (copy-list inputs) output fn name))

(define-condition constraint-conflict (error)
  ((cell :initarg :cell :reader conflict-cell)
   (rule :initarg :rule :reader conflict-rule)
   (expected :initarg :expected :reader conflict-expected)
   (proposed :initarg :proposed :reader conflict-proposed))
  (:documentation "An equation disagrees with a pinned value or another writer.")
  (:report (lambda (c stream)
             (format stream "Constraint ~S disagrees on ~S: expected ~S, proposed ~S."
                     (constraint-name (conflict-rule c)) (conflict-cell c)
                     (conflict-expected c) (conflict-proposed c)))))

(define-condition constraint-nonconvergence (error)
  ((reason :initarg :reason :reader constraint-reason)
   (iterations :initarg :iterations :reader constraint-iterations)
   (cells :initarg :cells :reader constraint-cells))
  (:documentation "A cyclic group hit :OSCILLATION, :ITERATION-LIMIT or :RATIONAL-LIMIT.")
  (:report (lambda (c stream)
             (format stream "Constraint cycle stopped after ~D iterations (~A): ~S."
                     (constraint-iterations c) (constraint-reason c)
                     (mapcar #'cell-name (constraint-cells c))))))

(defstruct constraint-group cells cyclic-p)

(defclass constraint-network (graph-node)
  ((writers :initarg :writers :reader network-writers)
   (groups :initarg :groups :reader network-groups)
   (absolute :initarg :absolute :reader network-absolute)
   (relative :initarg :relative :reader network-relative)
   (limit :initarg :limit :reader network-limit)
   (rational-limit :initarg :rational-limit :reader network-rational-limit))
  (:documentation "A reusable dependency plan for explicit, staged constraint solves."))

(defun constraint-groups (cells writers)
  ;; Tarjan's algorithm on output -> inputs emits dependencies before consumers.
  (let ((index (make-hash-table :test 'eq))
        (low (make-hash-table :test 'eq))
        (active (make-hash-table :test 'eq))
        (stack nil) (groups nil) (next 0))
    (labels ((visit (cell)
               (setf (gethash cell index) (incf next)
                     (gethash cell low) next
                     (gethash cell active) t)
               (push cell stack)
               (let ((self nil))
                 (dolist (rule (gethash cell writers))
                   (dolist (input (constraint-inputs rule))
                     (cond ((eq input cell) (setf self t))
                           ((not (gethash input index))
                            (visit input)
                            (setf (gethash cell low) (min (gethash cell low) (gethash input low))))
                           ((gethash input active)
                            (setf (gethash cell low) (min (gethash cell low) (gethash input index)))))))
                 (when (= (gethash cell index) (gethash cell low))
                   (let ((members (loop for member = (pop stack)
                                        do (remhash member active)
                                        collect member until (eq member cell))))
                     (push (make-constraint-group :cells members
                                                  :cyclic-p (or self (not (null (cdr members)))))
                           groups))))))
      (dolist (cell cells)
        (unless (gethash cell index) (visit cell))))
    (nreverse groups)))

(defun make-constraint-network (rules &key (absolute-tolerance 0) (relative-tolerance 0)
                                           (max-iterations 100) (rational-limit (ash 1 128)))
  "Compile a nonempty list of equations for one graph. The first rule for
each output supplies a candidate; all other rules must agree. Only cycles
use numerical tolerances, iteration bounds and the optional rational size guard."
  (check-type rules cons)
  (check-type absolute-tolerance (real 0 *))
  (check-type relative-tolerance (real 0 (1)))
  (check-type max-iterations (integer 1 *))
  (check-type rational-limit (or null (integer 1 *)))
  (let ((writers (make-hash-table :test 'eq))
        (graph (graph-of (constraint-output (first rules))))
        (cells nil))
    (dolist (rule (reverse rules))
      (let ((output (constraint-output rule)))
        (unless (eq graph (graph-of output)) (error 'graph-mismatch))
        (dolist (cell (cons output (constraint-inputs rule)))
          (unless (nth-value 1 (gethash cell writers))
            (push cell cells)
            (setf (gethash cell writers) nil)))
        (push rule (gethash output writers))))
    (with-graph (graph)
      (make-instance 'constraint-network
                     :writers writers :groups (constraint-groups cells writers)
                     :absolute absolute-tolerance :relative relative-tolerance
                     :limit max-iterations :rational-limit rational-limit))))

(defun agrees-p (network cell a b cyclic-p)
  (or (funcall (cell-test cell) a b)
      (and cyclic-p (realp a) (realp b)
           (or (plusp (network-absolute network)) (plusp (network-relative network)))
           (<= (abs (- a b))
               (max (network-absolute network)
                    (* (network-relative network) (max (abs a) (abs b))))))))

(defun constraint-result (rule state)
  (apply (constraint-fn rule)
         (loop for input in (constraint-inputs rule) collect (gethash input state))))

(defun staged-value (cell value)
  ;; Equal writes keep the original object. Downstream equations must see
  ;; exactly the representation the cell setter will publish.
  (let ((original (slot-value cell 'value)))
    (if (funcall (cell-test cell) original value) original value)))

(defun check-writers (network group state pinned)
  (dolist (cell (constraint-group-cells group))
    (let ((rules (gethash cell (network-writers network)))
          (expected (gethash cell state)))
      ;; An edit pins the output, so even its primary equation is a check.
      (dolist (rule (if (gethash cell pinned) rules (rest rules)))
        (let ((proposed (constraint-result rule state)))
          (unless (agrees-p network cell expected proposed (constraint-group-cyclic-p group))
            (error 'constraint-conflict :cell cell :rule rule
                                        :expected expected :proposed proposed)))))))

(defun solve-cycle (network group state pinned)
  (let* ((members (constraint-group-cells group))
         (variables (remove-if (lambda (cell) (gethash cell pinned)) members))
         (limit (network-rational-limit network))
         (previous nil))
    (flet ((fail (reason round)
             (error 'constraint-nonconvergence :reason reason :iterations round
                                                :cells (copy-list members))))
      ;; All equations in a sweep read the same staged vector. A fixed point
      ;; is the current vector satisfying every residual, not a partial sweep.
      (loop for round from 1 to (network-limit network)
            for current = (loop for cell in variables collect (gethash cell state))
            for proposed = (loop for cell in variables
                                 for rule = (first (gethash cell (network-writers network)))
                                 for value = (constraint-result rule state)
                                 when (and limit (rational-too-large-p value limit))
                                   do (fail :rational-limit round)
                                 collect (staged-value cell value))
            when (every (lambda (cell a b) (agrees-p network cell a b t))
                        variables current proposed)
              return round
            when (and previous (equal previous proposed))
              do (fail :oscillation round)
            do (setf previous current)
               (loop for cell in variables for value in proposed
                     do (setf (gethash cell state) value))
            finally (fail :iteration-limit (network-limit network))))))

(defun solve-constraints (network &rest edits)
  "Solve NETWORK with alternating CELL VALUE edits pinned for this solve.
Return NETWORK and the total cyclic sweeps. Conflicts and nonconvergence
signal before publication. Success publishes in one Lattice transaction."
  (when (oddp (length edits)) (error "Expected alternating cells and values."))
  (with-graph-lock ((graph-of network))
    (let ((state (make-hash-table :test 'eq))
          (pinned (make-hash-table :test 'eq))
          (writers (network-writers network))
          (sweeps 0))
      (maphash (lambda (cell rules)
                 (declare (ignore rules))
                 (setf (gethash cell state) (cell-value cell)))
               writers)
      (loop for (cell value) on edits by #'cddr do
        (unless (nth-value 1 (gethash cell state)) (error "Not a network cell: ~S." cell))
        (when (gethash cell pinned) (error "Duplicate edit for ~S." cell))
        (setf (gethash cell pinned) t
              (gethash cell state) (staged-value cell value)))
      (dolist (group (network-groups network))
        (if (constraint-group-cyclic-p group)
            (incf sweeps (solve-cycle network group state pinned))
            (let* ((cell (first (constraint-group-cells group)))
                   (rule (first (gethash cell writers))))
              (when (and rule (not (gethash cell pinned)))
                (setf (gethash cell state) (staged-value cell (constraint-result rule state))))))
        (check-writers network group state pinned))
      (with-transaction
        (dolist (group (network-groups network))
          (dolist (cell (constraint-group-cells group))
            (unless (eq (slot-value cell 'value) (gethash cell state))
              (setf (cell-value cell) (gethash cell state))))))
      (values network sweeps))))
