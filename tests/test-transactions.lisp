;;;; -*- encoding:utf-8 -*-
;;;; Tests for glitch-free transactions (v0.6)

(in-package #:fluxion.tests)
(in-suite transactions-suite)

;;; -------------------------------------------------------
;;; Height tracking
;;; -------------------------------------------------------

(test cell-height-base
  "Base cells have height 0."
  (let ((c (fluxion.cells:make-cell 1)))
    (is (= 0 (fluxion.cells:cell-height c)))))

(test computed-height-one-level
  "A computed depending on base cells has height 1."
  (let* ((a (fluxion.cells:make-cell 1))
         (b (fluxion.cells:make-computed
             (lambda () (* 2 (fluxion.cells:cell-value a))))))
    (is (= 1 (fluxion.cells:cell-height b)))))

(test computed-height-chain
  "Heights increase along a dependency chain."
  (let* ((a (fluxion.cells:make-cell 1))
         (b (fluxion.cells:make-computed
             (lambda () (* 2 (fluxion.cells:cell-value a)))))
         (c (fluxion.cells:make-computed
             (lambda () (+ 1 (fluxion.cells:cell-value b))))))
    (is (= 0 (fluxion.cells:cell-height a)))
    (is (= 1 (fluxion.cells:cell-height b)))
    (is (= 2 (fluxion.cells:cell-height c)))))

;;; -------------------------------------------------------
;;; Diamond glitch - the core test
;;; -------------------------------------------------------

(test diamond-single-write-and-legacy-mode
  "A single write settles a diamond unless immediate delivery is requested."
  (let* ((log nil)
         (a (fluxion.cells:make-cell 1 :name "A"))
         (b (fluxion.cells:make-computed
             (lambda () (* 10 (fluxion.cells:cell-value a)))
             :name "B"))
         (c (fluxion.cells:make-computed
             (lambda () (+ 100 (fluxion.cells:cell-value a)))
             :name "C"))
         (d (fluxion.cells:make-computed
             (lambda () (list (fluxion.cells:cell-value b)
                              (fluxion.cells:cell-value c)))
             :name "D")))
    (fluxion.cells:watch d
      (lambda (nv ov)
        (declare (ignore ov))
        (push nv log)))
    (setf (fluxion.cells:cell-value a) 2)
    (is (equal '((20 102)) log))
    (let ((fluxion.cells:*implicit-transactions* nil))
      (setf log nil)
      (setf (fluxion.cells:cell-value a) 1)
      (is (> (length log) 1)))
    (setf (fluxion.cells:cell-value a) 2)
    ;; Final value is correct
    (is (equal '(20 102) (fluxion.cells:cell-value d)))))

(test diamond-glitch-with-transaction
  "With a transaction, D recomputes exactly once with consistent state."
  (let* ((log nil)
         (a (fluxion.cells:make-cell 1 :name "A"))
         (b (fluxion.cells:make-computed
             (lambda () (* 10 (fluxion.cells:cell-value a)))
             :name "B"))
         (c (fluxion.cells:make-computed
             (lambda () (+ 100 (fluxion.cells:cell-value a)))
             :name "C"))
         (d (fluxion.cells:make-computed
             (lambda () (list (fluxion.cells:cell-value b)
                              (fluxion.cells:cell-value c)))
             :name "D")))
    (fluxion.cells:watch d
      (lambda (nv ov)
        (declare (ignore ov))
        (push nv log)))
    (fluxion.cells:with-transaction
      (setf (fluxion.cells:cell-value a) 2))
    ;; D fires exactly once - no glitch
    (is (= 1 (length log)))
    ;; The single observation is consistent
    (is (equal '(20 102) (first log)))
    ;; Final value is correct
    (is (equal '(20 102) (fluxion.cells:cell-value d)))))

;;; -------------------------------------------------------
;;; Wider diamond (multiple intermediate nodes)
;;; -------------------------------------------------------

(test wide-diamond-transaction
  "Transaction handles a 4-way fan-out correctly."
  (let* ((a (fluxion.cells:make-cell 0))
         (b1 (fluxion.cells:make-computed
              (lambda () (+ 1 (fluxion.cells:cell-value a)))))
         (b2 (fluxion.cells:make-computed
              (lambda () (+ 2 (fluxion.cells:cell-value a)))))
         (b3 (fluxion.cells:make-computed
              (lambda () (+ 3 (fluxion.cells:cell-value a)))))
         (d (fluxion.cells:make-computed
             (lambda () (+ (fluxion.cells:cell-value b1)
                           (fluxion.cells:cell-value b2)
                           (fluxion.cells:cell-value b3)))))
         (log nil))
    (fluxion.cells:watch d
      (lambda (nv ov) (declare (ignore ov)) (push nv log)))
    (fluxion.cells:with-transaction
      (setf (fluxion.cells:cell-value a) 10))
    ;; D recomputes once: (10+1) + (10+2) + (10+3) = 36
    (is (= 1 (length log)))
    (is (= 36 (first log)))))

;;; -------------------------------------------------------
;;; Nested transactions
;;; -------------------------------------------------------

(test nested-transactions
  "Nested transactions are absorbed by the outermost."
  (let* ((a (fluxion.cells:make-cell 0))
         (b (fluxion.cells:make-computed
             (lambda () (* 2 (fluxion.cells:cell-value a)))))
         (log nil))
    (fluxion.cells:watch b
      (lambda (nv ov) (declare (ignore ov)) (push nv log)))
    (fluxion.cells:with-transaction
      (fluxion.cells:with-transaction
        (setf (fluxion.cells:cell-value a) 5))
      ;; Inner transaction doesn't flush yet
      (is (null log))
      (setf (fluxion.cells:cell-value a) 10))
    ;; Only the final value reaches the watcher
    (is (= 1 (length log)))
    (is (= 20 (first log)))))

;;; -------------------------------------------------------
;;; Multi-source transaction
;;; -------------------------------------------------------

(test multi-source-transaction
  "Transaction batches changes to multiple source cells."
  (let* ((x (fluxion.cells:make-cell 1))
         (y (fluxion.cells:make-cell 2))
         (sum (fluxion.cells:make-computed
               (lambda () (+ (fluxion.cells:cell-value x)
                             (fluxion.cells:cell-value y)))))
         (log nil))
    (fluxion.cells:watch sum
      (lambda (nv ov) (declare (ignore ov)) (push nv log)))
    (fluxion.cells:with-transaction
      (setf (fluxion.cells:cell-value x) 10)
      (setf (fluxion.cells:cell-value y) 20))
    ;; sum recomputes once: 10 + 20 = 30
    (is (= 1 (length log)))
    (is (= 30 (first log)))))

;;; -------------------------------------------------------
;;; Propagator within transaction
;;; -------------------------------------------------------

(test propagator-wraps-in-transaction
  "Propagators use transactions internally to prevent glitches."
  (let* ((input (fluxion.cells:make-cell 1))
         (output (fluxion.cells:make-cell 0))
         (derived (fluxion.cells:make-computed
                   (lambda () (* 3 (fluxion.cells:cell-value output)))))
         (log nil))
    (fluxion.cells:make-propagator
     :inputs (list input) :outputs (list output)
     :fn (lambda (v) (* 2 v)))
    (fluxion.cells:watch derived
      (lambda (nv ov) (declare (ignore ov)) (push nv log)))
    ;; Change input, propagator fires, sets output, derived recomputes
    (setf (fluxion.cells:cell-value input) 5)
    ;; derived = 3 * (2 * 5) = 30
    (is (= 30 (fluxion.cells:cell-value derived)))))

(test diamond-path-lengths
  "Issue #1, then a shorter left path and a direct edge to the join."
  (dolist (left-depth '(2 1 0))
    (let* ((a (fluxion.cells:make-cell 1))
           (calls 0)
           (observed nil))
      (labels ((step-cell (input)
                 (fluxion.cells:make-computed
                  (lambda () (1+ (fluxion.cells:cell-value input)))))
               (path (depth)
                 (if (zerop depth) a (step-cell (path (1- depth))))))
        (let* ((left (path left-depth))
               (right (path 2))
               (join (fluxion.cells:make-computed
                      (lambda ()
                        (incf calls)
                        (list (fluxion.cells:cell-value left)
                              (fluxion.cells:cell-value right))))))
          (fluxion.cells:watch join (lambda (new old) (push (list old new) observed)))
          (setf calls 0)
          (fluxion.cells:with-transaction
            (setf (fluxion.cells:cell-value a) 10))
          (is (= 1 calls))
          (is (equal (list (list (list (1+ left-depth) 3)
                                 (list (+ 10 left-depth) 12)))
                     observed)))))))

(test transaction-switches-to-a-deeper-dependency
  "The old height cannot predict which branch the thunk will choose."
  (let* ((switch (fluxion.cells:make-cell nil))
         (source (fluxion.cells:make-cell 1))
         (a (fluxion.cells:make-computed (lambda () (1+ (fluxion.cells:cell-value source)))))
         (b (fluxion.cells:make-computed (lambda () (1+ (fluxion.cells:cell-value a)))))
         (seen nil)
         (choice (fluxion.cells:make-computed
                  (lambda ()
                    (when (fluxion.cells:cell-value switch)
                      (let ((value (fluxion.cells:cell-value b)))
                        (push value seen)
                        value))))))
    (fluxion.cells:with-transaction
      (setf (fluxion.cells:cell-value source) 10
            (fluxion.cells:cell-value switch) t))
    (is (equal '(12) seen))
    (is (= 3 (fluxion.cells:cell-height choice)))
    (setf (fluxion.cells:cell-value source) 20)
    (is (= 22 (fluxion.cells:cell-value choice)))))

(test transaction-watchers-observe-a-settled-graph
  (let* ((a (fluxion.cells:make-cell 0))
         (b (fluxion.cells:make-cell 1))
         (sum (fluxion.cells:make-computed
               (lambda () (+ (fluxion.cells:cell-value a) (fluxion.cells:cell-value b)))))
         (observations nil))
    (fluxion.cells:watch a
      (lambda (new old)
        (push (list old new (fluxion.cells:cell-value sum)) observations)))
    (fluxion.cells:with-transaction
      (setf (fluxion.cells:cell-value a) 1)
      (fluxion.cells:with-transaction (setf (fluxion.cells:cell-value a) 2))
      (setf (fluxion.cells:cell-value b) 8)
      (is (null observations)))
    (is (equal '((0 2 10)) observations))
    (fluxion.cells:with-transaction
      (setf (fluxion.cells:cell-value a) 3
            (fluxion.cells:cell-value a) 2))
    (is (= 1 (length observations)))))

(test transaction-batches-propagator-inputs
  (let* ((a (fluxion.cells:make-cell 1))
         (b (fluxion.cells:make-cell 2))
         (out (fluxion.cells:make-cell 0))
         (calls nil)
         (observations nil))
    (fluxion.cells:make-propagator
     :inputs (list a b) :outputs (list out)
     :fn (lambda (x y) (push (list x y) calls) (+ x y)))
    (setf calls nil)
    (fluxion.cells:watch out (lambda (new old) (push (list old new) observations)))
    (fluxion.cells:with-transaction
      (setf (fluxion.cells:cell-value a) 10
            (fluxion.cells:cell-value b) 20))
    (is (equal '((10 20)) calls))
    (is (equal '((3 30)) observations))))

(test transaction-equal-intermediate-prunes-downstream-work
  (let* ((source (fluxion.cells:make-cell 1))
         (parity (fluxion.cells:make-computed
                  (lambda () (oddp (fluxion.cells:cell-value source)))))
         (calls 0)
         (child (fluxion.cells:make-computed
                 (lambda () (incf calls) (not (fluxion.cells:cell-value parity))))))
    (fluxion.cells:with-transaction (setf (fluxion.cells:cell-value source) 3))
    (is (= calls 1))
    (is (not (fluxion.cells:cell-value child)))))

(test epoch-distinguishes-verification-from-change
  (fx:with-graph ((fx:make-graph))
    (let* ((n (fx:make-cell 1))
           (odd (fx:make-computed (lambda () (oddp (fx:cell-value n)))))
           (calls 0)
           (even (fx:make-computed (lambda () (incf calls) (not (fx:cell-value odd)))))
           (other (fx:make-cell :idle)))
      (fx:with-transaction (setf (fx:cell-value n) 1))
      (is (zerop (fx:graph-epoch)))
      (setf (fx:cell-value n) 3)
      (is (equal '(3 1 1 1) (multiple-value-list (fx:cell-snapshot n))))
      (is (equal '(t 0 0 1) (multiple-value-list (fx:cell-snapshot odd))))
      (is (equal '(nil 0 0 1) (multiple-value-list (fx:cell-snapshot even))))
      (is (= 1 calls))
      (is (zerop (fx:cell-verified-at other)))
      (setf (fx:cell-value other) :active)
      (is (= 2 (fx:graph-epoch)))
      (is (= 1 (fx:cell-verified-at even)))
      (is (equal '(42 0 2 2) (multiple-value-list (fx:cell-snapshot (fx:make-cell 42)))))
      (setf (fx:cell-value n) 4)
      (is (equal '(t 1 3 3) (multiple-value-list (fx:cell-snapshot even)))))))

(test epoch-nested-writes-and-feedback
  (fx:with-graph ((fx:make-graph))
    (let* ((a (fx:make-cell 0)) (b (fx:make-cell 0))
           (sum (fx:make-computed (lambda () (+ (fx:cell-value a) (fx:cell-value b))))))
      (fx:watch sum (lambda (new old)
                      (declare (ignore old))
                      (when (= new 3) (setf (fx:cell-value b) 4))))
      (fx:with-transaction
        (setf (fx:cell-value a) 1)
        (fx:with-transaction (setf (fx:cell-value b) 2)))
      (is (= 1 (fx:graph-epoch)))
      (is (= 1 (fx:cell-version a)))
      (is (= 2 (fx:cell-version b)))
      (is (equal '(5 2 1 1) (multiple-value-list (fx:cell-snapshot sum))))
      (fx:with-transaction (setf (fx:cell-value a) 0 (fx:cell-value a) 1))
      (is (= 3 (fx:cell-version a)))
      (is (equal '(5 2 1 2) (multiple-value-list (fx:cell-snapshot sum)))))))

(test epoch-rewire-equal-result
  (fx:with-graph ((fx:make-graph))
    (let* ((switch (fx:make-cell nil)) (left (fx:make-cell "a")) (right (fx:make-cell "A"))
           (choice (fx:make-computed
                    (lambda () (fx:cell-value (if (fx:cell-value switch) right left)))
                    :test #'string-equal)))
      (setf (fx:cell-value switch) t (fx:cell-value left) "old")
      (is (equal '("a" 0 0 1) (multiple-value-list (fx:cell-snapshot choice))))
      (setf (fx:cell-value right) "new")
      (is (equal '("new" 1 3 3) (multiple-value-list (fx:cell-snapshot choice)))))))

(test epoch-failed-verification-and-explicit-repair
  (fx:with-graph ((fx:make-graph))
    (let* ((n (fx:make-cell 1))
           (fail nil)
           (derived (fx:make-computed
                     (lambda () (when fail (error "Not ready")) (fx:cell-value n)))))
      (setf fail t)
      (signals error (setf (fx:cell-value n) 2))
      (is (= 1 (fx:cell-changed-at n)))
      (is (equal '(1 0 0 0) (multiple-value-list (fx:cell-snapshot derived))))
      (setf fail nil)
      (fluxion.cells:recompute derived)
      (is (equal '(2 1 2 2) (multiple-value-list (fx:cell-snapshot derived))))
      (fluxion.cells:recompute derived)
      (is (= 2 (fx:graph-epoch)))
      (let ((fluxion.cells:*implicit-transactions* nil))
        (setf (fx:cell-value n) 3))
      (is (equal '(3 2 3 3) (multiple-value-list (fx:cell-snapshot derived)))))))

(test transaction-feedback-uses-distinct-notification-rounds
  (let ((source (fluxion.cells:make-cell nil))
        (log nil))
    (fluxion.cells:watch source (lambda (new old) (push (list old new) log)))
    (fluxion.cells:watch source
      (lambda (new old)
        (declare (ignore old))
        (when (eql new 1) (setf (fluxion.cells:cell-value source) 2))))
    (fluxion.cells:with-transaction (setf (fluxion.cells:cell-value source) 1))
    (is (equal '((1 2) (nil 1)) log))))
