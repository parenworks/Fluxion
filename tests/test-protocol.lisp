;;;; -*- encoding:utf-8 -*-
;;;; Tests for fluxion.protocol

(in-package #:fluxion.tests)
(in-suite protocol-suite)

(defclass multiline-json () ())

(defmethod cl-json:encode-json ((data multiline-json) &optional stream)
  (format stream "[~%1,~%2~%]"))

(test custom-encoder-line-boundaries
  (let ((event (make-instance 'fluxion.protocol:sse-event
                              :type "test" :data (make-instance 'multiline-json))))
    (is (equal (format nil "event: test~%data: [~%data: 1,~%data: 2~%data: ]~%~%")
               (fx:format-sse-event event)))))

(test woo-chunks-preserve-sse-framing
  (let* ((text (concatenate 'string (make-string 65536 :initial-element #\a)
                            (format nil "\"\\/~%~C~C" #\Tab (code-char #x3bb))))
         (patch (fx:make-patch-event "#row" text))
         (events (list patch
                       (fluxion.server::compact-batch (list patch) 12)
                       (make-instance 'fluxion.protocol:sse-event :type "fluxion-sync"
                         :data `(("revision" . 13) ("patches" . ,(vector (fluxion.protocol:event-data patch)))))
                       (make-instance 'fluxion.protocol:sse-event :type "custom" :id "a" :retry 17
                         :data (make-instance 'multiline-json))))
         (chunks (fluxion.server::woo-batch
                  (lambda (out timeout)
                    (declare (ignore timeout))
                    (dolist (event events) (fx:write-sse-event event out))))))
    (is (> (length chunks) 3))
    (is (every (lambda (chunk) (<= 1 (length chunk) 65536)) chunks))
    (is (equalp (apply #'concatenate '(vector (unsigned-byte 8)) chunks)
                (babel:string-to-octets
                 (with-output-to-string (out)
                   (dolist (event events) (fx:write-sse-event event out)))
                 :encoding :utf-8)))))

(test sse-event-creation
  "Creating an SSE event stores type and data."
  (let ((e (make-instance 'fluxion.protocol:sse-event
                          :type "test-event"
                          :data '(("key" . "value")))))
    (is (string= "test-event" (fluxion.protocol:event-type e)))
    (is (equal '(("key" . "value")) (fluxion.protocol:event-data e)))
    (is (null (fluxion.protocol:event-id e)))
    (is (null (fluxion.protocol:event-retry e)))))

(test sse-event-with-id-and-retry
  "SSE event can carry optional id and retry fields."
  (let ((e (make-instance 'fluxion.protocol:sse-event
                          :type "t" :data nil :id "42" :retry 3000)))
    (is (string= "42" (fluxion.protocol:event-id e)))
    (is (= 3000 (fluxion.protocol:event-retry e)))))

(test format-sse-event-basic
  "format-sse-event produces valid SSE text."
  (let* ((e (make-instance 'fluxion.protocol:sse-event
                           :type "fluxion-patch"
                           :data '(("selector" . "#foo"))))
         (text (fluxion.protocol:format-sse-event e)))
    (is (search "event: fluxion-patch" text))
    (is (search "data: " text))
    ;; Must end with double newline (blank line terminates SSE event)
    (is (alexandria:ends-with-subseq (format nil "~%~%") text))))

(test format-sse-event-with-id
  "format-sse-event includes the id field when present."
  (let* ((e (make-instance 'fluxion.protocol:sse-event
                           :type "t" :data nil :id "99"))
         (text (fluxion.protocol:format-sse-event e)))
    (is (search "id: 99" text))))

(test format-sse-event-with-retry
  "format-sse-event includes the retry field when present."
  (let* ((e (make-instance 'fluxion.protocol:sse-event
                           :type "t" :data nil :retry 5000))
         (text (fluxion.protocol:format-sse-event e)))
    (is (search "retry: 5000" text))))

(test write-sse-event-to-stream
  "write-sse-event writes to a stream and produces the same output as format-sse-event."
  (let* ((e (make-instance 'fluxion.protocol:sse-event
                           :type "fluxion-patch"
                           :data '(("selector" . "#bar"))))
         (formatted (fluxion.protocol:format-sse-event e))
         (written (with-output-to-string (s)
                    (fluxion.protocol:write-sse-event e s))))
    (is (string= formatted written))))
