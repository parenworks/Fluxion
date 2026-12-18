(in-package #:fluxion.tests)
(in-suite convergence-suite)

(test constraint-bidirectional-edit
  (fx:with-graph ((fx:make-graph))
    (let* ((c (fx:make-cell 0)) (f (fx:make-cell 32))
           (network (fx:make-constraint-network
                     (list (fx:make-constraint :inputs (list c) :output f :name :fahrenheit
                                               :fn (lambda (x) (+ 32 (* x 9/5))))
                           (fx:make-constraint :inputs (list f) :output c :name :celsius
                                               :fn (lambda (x) (* (- x 32) 5/9))))))
           (seen nil))
      (fx:make-effect (list c f) (lambda (x y) (push (list x y) seen)))
      (fx:solve-constraints network c 37)
      (fx:solve-constraints network f 100)
      (is (equal '((340/9 100) (37 493/5)) seen))
      (is (= 2 (fx:graph-epoch) (fx:cell-version c) (fx:cell-version f)))
      (signals fx:constraint-conflict (fx:solve-constraints network c 0 f 212))
      (is (= 2 (fx:graph-epoch) (length seen)))
      (is (= 340/9 (fx:cell-value c)))
      (is (= 100 (fx:cell-value f)))
      (fx:solve-constraints network f 32 c 0)
      (is (equal '(0 32) (first seen))))))

(test constraint-three-directions
  (let* ((a (fx:make-cell 1)) (b (fx:make-cell 2)) (total (fx:make-cell 3))
         (net (fx:make-constraint-network
               (list (fx:make-constraint :inputs (list a b) :output total :fn #'+)
                     (fx:make-constraint :inputs (list total a) :output b :fn #'-)
                     (fx:make-constraint :inputs (list total b) :output a :fn #'-)))))
    (fx:solve-constraints net a 10 b 4)
    (is (= 14 (fx:cell-value total)))
    (fx:solve-constraints net total 20 b 4)
    (is (= 16 (fx:cell-value a)))
    (fx:solve-constraints net total 20 a 12)
    (is (= 8 (fx:cell-value b)))))

(test constraint-conflicting-writers
  (let* ((a (fx:make-cell 1)) (b (fx:make-cell 2))
         (out (fx:make-cell 2))
         (second (fx:make-constraint :inputs (list b) :output out :fn #'identity :name :copy))
         (net (fx:make-constraint-network
               (list (fx:make-constraint :inputs (list a) :output out :fn #'1+) second))))
    (let ((conflict (handler-case (fx:solve-constraints net a 5 b 7)
                      (fx:constraint-conflict (e) e))))
      (is (typep conflict 'fx:constraint-conflict))
      (is (eq second (fluxion.cells:conflict-rule conflict)))
      (is (eq out (fluxion.cells:conflict-cell conflict)))
      (is (= 6 (fluxion.cells:conflict-expected conflict)))
      (is (= 7 (fluxion.cells:conflict-proposed conflict))))
    (is (= 1 (fx:cell-value a)))
    (is (zerop (fx:cell-version out)))
    (fx:solve-constraints net b 6 a 5)
    (is (= 6 (fx:cell-value out)))))

(test constraint-acyclic-order-and-nested-publication
  "Policy for the self-loop must not change the adjacent exact diamond."
  (let* ((source (fx:make-cell 0)) (left (fx:make-cell 0)) (right (fx:make-cell 0))
         (join (fx:make-cell 0)) (fixed (fx:make-cell 0))
         (calls 0) (seen nil)
         (net (fx:make-constraint-network
               (list (fx:make-constraint :inputs (list left right) :output join
                                         :fn (lambda (a b) (incf calls) (+ a b)))
                     (fx:make-constraint :inputs (list source) :output right :fn #'1+)
                     (fx:make-constraint :inputs (list fixed) :output fixed :fn #'identity)
                     (fx:make-constraint :inputs (list source) :output left :fn #'identity))
               :max-iterations 1 :absolute-tolerance 100 :rational-limit 2)))
    (fx:watch join (lambda (new old) (push (list new old) seen)))
    (fx:with-transaction
      (is (= 1 (nth-value 1 (fx:solve-constraints net source 10))))
      (is (null seen)))
    (is (= 1 calls))
    (is (equal '((21 0)) seen))))

(test constraint-tolerances-and-single-publication
  (dolist (policy '((:absolute-tolerance 1d-12) (:relative-tolerance 1d-12)))
    (let* ((x (fx:make-cell 1d0)) (double (fx:make-cell 0d0))
           (seen nil)
           (net (apply #'fx:make-constraint-network
                       (list (fx:make-constraint :inputs (list x) :output double
                                                 :fn (lambda (v) (* v 2)))
                             (fx:make-constraint :inputs (list x) :output x
                                                 :fn (lambda (v) (/ (+ v (/ 2 v)) 2))))
                       policy)))
      (fx:watch x (lambda (new old) (declare (ignore old)) (push new seen)))
      (is (< 1 (nth-value 1 (fx:solve-constraints net)) 10))
      (is (< (abs (- (fx:cell-value x) (sqrt 2d0))) 1d-11))
      (is (= (fx:cell-value double) (* 2 (fx:cell-value x))))
      (is (= 1 (length seen) (fx:cell-version x)))
      (fx:solve-constraints net)
      (is (= 1 (length seen))))))

(test constraint-failures-are-staged
  (dolist (case '((:oscillation 2) (:iteration-limit 4) (:rational-limit 1)))
    (destructuring-bind (reason rounds) case
      (let* ((input (fx:make-cell 0)) (x (fx:make-cell 1))
             (rule (fx:make-constraint
                    :inputs (list x input) :output x
                    :fn (lambda (v n)
                          (if (zerop n) v
                              (ecase reason
                                (:oscillation (- v))
                                (:iteration-limit (1+ v))
                                (:rational-limit (/ v 100)))))))
             (net (fx:make-constraint-network (list rule) :max-iterations 4 :rational-limit 16))
             (failure (handler-case (fx:solve-constraints net input 1)
                        (fx:constraint-nonconvergence (e) e))))
        (is (typep failure 'fx:constraint-nonconvergence))
        (is (eq reason (fluxion.cells:constraint-reason failure)))
        (is (= rounds (fluxion.cells:constraint-iterations failure)))
        (is (equal (list x) (fluxion.cells:constraint-cells failure)))
        (is (= 0 (fx:cell-version input) (fx:cell-value input) (fx:cell-version x)))
        (is (= 1 (fx:cell-value x)))
        (finishes (fx:solve-constraints net input 0))))))

(test constraint-endpoints-and-failed-rule
  (let* ((a (fx:make-cell 1)) (b (fx:make-cell 0))
         (foreign (fx:with-graph ((fx:make-graph)) (fx:make-cell 2)))
         (computed (fx:make-computed (lambda () (fx:cell-value a))))
         (rule (fx:make-constraint :inputs (list a) :output b :fn #'/))
         (net (fx:make-constraint-network (list rule))))
    (signals fx:graph-mismatch (fx:make-constraint :inputs (list foreign) :output a :fn #'identity))
    (signals error (fx:make-constraint :inputs (list a) :output computed :fn #'identity))
    (signals error (fx:make-constraint-network (list rule) :max-iterations 0))
    (signals error (fx:make-constraint-network (list rule) :relative-tolerance 1))
    (signals error (fx:solve-constraints net a 2 a 3))
    (signals error (fx:solve-constraints net foreign 1))
    (signals division-by-zero (fx:solve-constraints net a 0))
    (is (= 1 (fx:cell-value a)))
    (is (= 0 (fx:cell-value b)))))

(test constraint-equal-representations
  (let* ((a (fx:make-cell "unchanged" :test #'string-equal))
         (b (fx:make-cell nil))
         (net (fx:make-constraint-network
               (list (fx:make-constraint :inputs (list a) :output a :fn #'string-upcase)
                     (fx:make-constraint :inputs (list a) :output b :fn #'identity)))))
    (fx:solve-constraints net a "UNCHANGED")
    (is (equal "unchanged" (fx:cell-value b)))
    (is (zerop (fx:cell-version a)))))

(test constraint-cycle-between-acyclic-branches
  "The cycle must wait for its inputs, and its downstream join must run once."
  (let* ((root (fx:make-cell 0)) (input (fx:make-cell 0))
         (a (fx:make-cell 0)) (b (fx:make-cell 0))
         (join (fx:make-cell nil)) (calls 0)
         (rules (list (fx:make-constraint :inputs (list input a b) :output join
                                          :fn (lambda (&rest args) (incf calls) args))
                      (fx:make-constraint :inputs (list b input) :output a :fn #'max)
                      (fx:make-constraint :inputs (list a) :output b :fn #'identity)
                      (fx:make-constraint :inputs (list root) :output input :fn #'1+))))
    (dolist (order (list rules (reverse rules)))
      (let* ((net (fx:make-constraint-network order))
             (next (+ 10 (fx:cell-value root)))
             (expected (make-list 3 :initial-element (1+ next))))
        (setf calls 0)
        (is (= 3 (nth-value 1 (fx:solve-constraints net root next))))
        (is (= 1 calls))
        (is (equal expected (fx:cell-value join)))))))
