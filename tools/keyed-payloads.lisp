;;;; Load after (asdf:load-system "fluxion/web"). No sockets or database.
(in-package #:cl-user)

(defun measure-keyed-payloads (count)
  (let* ((items (loop for id from 1 to count collect (list id "open")))
         (source (fx:make-cell items))
         (renders 0)
         (rows (fx:make-keyed-collection
                :id "tasks" :source source :key #'first
                :render (lambda (item)
                          (incf renders)
                          (format nil "<span>Task ~D: ~A</span>" (first item) (second item)))))
         (session (make-instance 'fx:session :id "measurement"))
         (queue (fluxion.server:ensure-event-queue session)))
    (labels ((bytes (event)
               (length (babel:string-to-octets (fx:format-sse-event event) :encoding :utf-8)))
             (measure (label next)
               (setf renders 0 (fx:cell-value source) next)
               (let ((events (fluxion.server::dequeue-all-events queue :timeout 0)))
                 (assert (= 1 (length events)))
                 (format t "~&~D ~A: ~D row renders, ~D keyed bytes, ~D full bytes, ~D compact bytes~%"
                         count label renders (bytes (first events))
                         (bytes (fx:make-patch-event "#tasks" (fx:render rows)))
                         (bytes (fluxion.server::compact-batch events (fluxion.server::eq-revision queue)))))))
      (unwind-protect
           (progn
             (fx:component-mounted rows session)
             (let ((edited (cons '(1 "done") (rest items))))
               (measure "edit" edited)
               (measure "rotate" (append (rest edited) (list (first edited))))))
        (fx:dispose rows)))))

(mapc #'measure-keyed-payloads '(12 100 1000))
