(in-package #:fluxion.tests)
(in-suite components-suite)

(defun keyed-field (event name)
  (cdr (assoc name (fluxion.protocol:event-data event) :test #'string=)))

(test collection-page-bounds-and-lookahead
  (let ((visited 0))
    (multiple-value-bind (page more)
        (fx:collection-page #(1 2 3 4 5 6 7 8 9 10) 2 :offset 1
                            :test (lambda (n) (incf visited) (evenp n)))
      (is (equal '(4 6) page))
      (is (eq t more))
      (is (= 8 visited))))
  (is (equal '((3 4) nil) (multiple-value-list (fx:collection-page '(1 2 3 4) 2 :offset 2))))
  (is (null (fx:collection-page '(1 2 3) 2 :offset 5)))
  (signals type-error (fx:collection-page nil 0))
  (signals type-error (fx:collection-page nil 5 :offset -1)))

(test collection-page-reactive-navigation
  (let* ((source (fx:make-cell '(1 2 3 4 5 6)))
         (offset (fx:make-cell 0))
         (filter (fx:make-cell nil))
         (visible (fx:make-computed
                   (lambda () (fx:collection-page (fx:cell-value source) 2
                               :offset (fx:cell-value offset) :test (fx:cell-value filter)))))
         (rows (fx:make-keyed-collection :id "slice" :source visible :key #'identity
                  :render #'princ-to-string))
         (session (make-instance 'fx:session :id "paging"))
         (queue (fluxion.server:ensure-event-queue session)))
    (unwind-protect
         (flet ((order ()
                  (let ((events (fluxion.server::dequeue-all-events queue :timeout 0)))
                    (is (= 1 (length events)))
                    (keyed-field (first events) "order"))))
           (fx:component-mounted rows session)
           (setf (fx:cell-value source) '(1 2 3 4 5 6 7))
           (is (null (fluxion.server::dequeue-all-events queue :timeout 0)))
           (setf (fx:cell-value offset) 2)
           (is (equalp #("3" "4") (order)))
           (fx:with-transaction
             (setf (fx:cell-value offset) 0 (fx:cell-value filter) #'evenp))
           (is (equalp #("2" "4") (order)))
           (setf (fx:cell-value filter) nil)
           (is (equalp #("1" "2") (order))))
      (fx:dispose rows))))

(test keyed-compact-order-round-trip
  ;; Include the empty list, inserts, deletes, moves in both directions
  ;; and changes which cannot be represented by just one key.
  (let ((orders nil) (edits 0) (fallbacks 0))
    (labels ((visit (prefix remaining)
               (push prefix orders)
               (dolist (key remaining)
                 (visit (cons key prefix) (remove key remaining)))))
      (visit nil '("1" "b" "c" "quoted\"key")))
    (dolist (old orders)
      (dolist (new orders)
        (let ((edit (fluxion.components::single-order-edit old new)))
          (cond
            (edit
             (incf edits)
             (let* ((key (aref edit 0)) (target (aref edit 1))
                    (rest (remove key old :test #'equal))
                    (result (if (minusp target) rest
                                (append (subseq rest 0 target)
                                        (cons key (nthcdr target rest))))))
               (unless (equal result new)
                 (fail "Wrong edit ~S for ~S -> ~S" edit old new))))
            ((not (equal old new)) (incf fallbacks))))))
    (is (plusp edits))
    (is (plusp fallbacks))
    (is (equalp #("a" 2) (fluxion.components::single-order-edit
                          '("a" "b" "c") '("b" "c" "a"))))
    (is (equalp #("c" 0) (fluxion.components::single-order-edit
                          '("a" "b" "c") '("c" "a" "b"))))))

(test keyed-collection-changes-and-lifetime
  (let* ((session (make-instance 'fx:session :id "rows"))
         (queue (fluxion.server:ensure-event-queue session))
         (items (fx:with-graph ((fx:make-graph))
                  (fx:make-cell '((1 "one") (2 "two")))))
         (calls nil)
         (rows (fx:make-keyed-collection
                :selector "#rows" :source items :key #'first
                :render (lambda (row) (push (first row) calls) (second row)))))
    (flet ((drain () (fluxion.server::dequeue-all-events queue :timeout 0)))
      (setf (fx:session-component session "rows") rows)
      (fx:component-mounted rows session)
      (is (search "data-fluxion-keyed=\"0\"" (fx:render rows)))
      (is (equal '(2 1) calls))
      (is (null (drain)))
      (setf calls nil)
      (fx:with-graph ((fx:graph-of items))
        (fx:with-transaction
          (setf (fx:cell-value items) '((3 "transient"))
                (fx:cell-value items) '((2 "two") (1 "one")))))
      (let ((events (drain)))
        (is (= 1 (length events)))
        (is (string= "fluxion-keyed" (fluxion.protocol:event-type (first events))))
        (is (equalp #("2" "1") (keyed-field (first events) "order")))
        (is (zerop (length (keyed-field (first events) "rows"))))
        (is (null calls)))
      (setf (fx:cell-value items) '((2 "two" :invisible) (1 "one")))
      (is (null (drain)))
      (setf (fx:cell-value items) '((2 "two" :invisible) (1 "revised")))
      (let ((event (first (drain))))
        (is (null (keyed-field event "order")))
        (is (= 1 (keyed-field event "from")))
        (is (= 2 (keyed-field event "to")))
        (is (= 1 (length (keyed-field event "rows"))))
        (is (search "revised" (fx:format-sse-event event))))
      (let ((before (fx:render rows)))
        (signals error (setf (fx:cell-value items) '((1 "first") ("1" "duplicate"))))
        (is (string= before (fx:render rows)))
        (is (null (drain))))
      (setf (fx:cell-value items) nil)
      (let ((event (first (drain))))
        (is (= 2 (keyed-field event "from")))
        (is (search "\"order\":[]" (fx:format-sse-event event))))
      (is (not (null (fluxion.cells:cell-watchers items))))
      (fluxion.server::unmount-session session)
      (is (null (fluxion.cells:cell-watchers items)))
      (is (null (fluxion.components::current-keyed-view rows))))))

(test keyed-positional-reuse-and-reindex
  (let* ((label (format nil "note ~C" (code-char #x03bb)))
         (source (fx:make-cell (vector '(1 "A") (list 2 label) '(3 "C"))))
         (session (make-instance 'fx:session :id "reindex"))
         (queue (fluxion.server:ensure-event-queue session))
         (rows (fx:make-keyed-collection :id "rows" :source source
                                         :key #'first :render #'second)))
    (flet ((drain () (fluxion.server::dequeue-all-events queue :timeout 0)))
      (unwind-protect
           (progn
             (fx:component-mounted rows session)
             (let ((before (fx:render rows)))
               (is (search label before))
               ;; A duplicate may refer back into the already matched prefix.
               (signals error (setf (fx:cell-value source) '((1 "A") (4 "D") ("1" "dup"))))
               (is (string= before (fx:render rows)))
               (is (null (drain))))
             ;; Keep the first row, move the Unicode row and insert another.
             (setf (fx:cell-value source) (list '(1 "A") '(4 "D") (list 2 label)))
             (let ((event (first (drain))))
               (is (equalp #("1" "4" "2") (keyed-field event "order")))
               (is (= 1 (length (keyed-field event "rows"))))
               (is (search label (fx:render rows))))
             ;; Suffix deletion has no mismatching slots.
             (setf (fx:cell-value source) #((1 "A") (4 "D")))
             (is (equalp #("1" "4") (keyed-field (first (drain)) "order")))
             (is (not (search label (fx:render rows))))
             (setf (fx:cell-value source) (list '(1 "A") (list 4 label)))
             (let ((event (first (drain))))
               (is (null (keyed-field event "order")))
               (is (search label (aref (keyed-field event "rows") 0)))))
        (fx:dispose rows)))))

(test keyed-collection-validates-identities
  (let ((source (fx:make-cell #("a\"b&c"))))
    (flet ((make-rows (id)
             (fx:make-keyed-collection :id id :source source :key #'identity
                                       :tag :div :render (constantly "row"))))
      (signals error (make-rows "bad id"))
      (let ((rows (make-rows "safe")))
        (is (search "a&quot;b&amp;c" (fx:render rows)))
        (setf (fx:cell-value source) '(""))
        (signals error (fx:render rows))
        (setf (fx:cell-value source) '(nil))
        (signals type-error (fx:render rows))))))

(test keyed-slow-render-cannot-undo-newer-edit
  (let* ((entered (bt:make-semaphore)) (resume (bt:make-semaphore))
         (source (fx:make-cell '("start")))
         (session (make-instance 'fx:session :id "race"))
         (queue (fluxion.server:ensure-event-queue session))
         (rows (fx:make-keyed-collection
                :id "race" :source source :key (constantly 1)
                :render (lambda (text)
                          (when (string= text "slow")
                            (bt:signal-semaphore entered)
                            (unless (bt:wait-on-semaphore resume :timeout 5)
                              (error "Renderer blocked another update")))
                          text))))
    (fx:component-mounted rows session)
    (let ((writer (bt:make-thread (lambda () (setf (fx:cell-value source) '("slow"))))))
      (unwind-protect
           (progn
             (is (bt:wait-on-semaphore entered :timeout 5))
             (setf (fx:cell-value source) '("fast")))
        (bt:signal-semaphore resume)
        (bt:join-thread writer)))
    (is (search "fast" (fx:render rows)))
    (is (= 1 (length (fluxion.server::dequeue-all-events queue :timeout 0))))
    (fx:dispose rows)))
