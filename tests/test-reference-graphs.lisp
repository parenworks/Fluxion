;;;; Differential check: a forward-only array evaluator has no scheduler.

(in-package #:fluxion.tests)
(in-suite transactions-suite)

(defun check-reference-graph (seed steps)
  (let* ((state seed)
         (size 32)
         (sources 4)
         (graph (make-array size))
         (cells (make-array size))
         (expected (make-array size :initial-element 0))
         (versions (make-array size :initial-element 0))
         (evaluations (make-array size :initial-element 0))
         (changes (make-array size :initial-element nil)))
    (labels ((pick (n)
               ;; Deterministic across Lisp implementations and test order.
               (setf state (mod (* 48271 state) 2147483647))
               (mod state n))
             (input (index) (fluxion.cells:cell-value (aref cells index)))
             (install (i)
               (let ((kind (pick 3)) (a (pick i)) (b (pick i)) (c (pick i)))
                 (setf (aref graph i) (list kind a b c)
                       (aref cells i)
                       (fluxion.cells:make-computed
                        (lambda ()
                          (incf (aref evaluations i))
                          (ecase kind
                            (0 (+ (input a) (input b)))
                            (1 (mod (input a) 3))
                            (2 (if (oddp (input a)) (input b) (input c)))))))
                 (fluxion.cells:watch (aref cells i)
                   (lambda (new old) (push (list old new) (aref changes i))))))
             (update (i)
               (let ((value (pick 23)))
                 (setf (aref expected i) value
                       (fluxion.cells:cell-value (aref cells i)) value))))
      (dotimes (i sources) (setf (aref cells i) (fluxion.cells:make-cell 0)))
      (loop for i from sources below size do (install i))
      (dotimes (step steps)
        (fill evaluations 0)
        (fill changes nil)
        (if (evenp step)
            (update (pick sources))
            (fluxion.cells:with-transaction
              (loop repeat 5 do (update (pick sources)))))
        (loop for i from sources below size
              for (kind a b c) = (aref graph i)
              for old = (aref expected i)
              for new = (ecase kind
                          (0 (+ (aref expected a) (aref expected b)))
                          (1 (mod (aref expected a) 3))
                          (2 (aref expected (if (oddp (aref expected a)) b c))))
              do (setf (aref expected i) new)
                 (unless (= old new) (incf (aref versions i)))
                 (unless (= (aref versions i) (fx:cell-version (aref cells i)))
                   (error "Version mismatch at seed ~D step ~D cell ~D" seed step i))
                 (unless (and (= (input i) new)
                              (<= (aref evaluations i) 1)
                              (equal (aref changes i)
                                     (unless (= old new) (list (list old new)))))
                   (error "Seed ~D step ~D cell ~D: expected ~D -> ~D, got ~D; ~D runs, changes ~S"
                          seed step i old new (input i)
                          (aref evaluations i) (aref changes i))))))))

(test reference-graphs
  "Every joined, clamped or dynamically selected value matches full recomputation."
  (finishes (loop for seed from 1 to 1000 do (check-reference-graph seed 12))))
