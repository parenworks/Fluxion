;;;; -*- encoding:utf-8 -*-
;;;; Fluxion - SSE/JSON event protocol

(in-package #:fluxion.protocol)

;;; -------------------------------------------------------
;;; Event type constants
;;; -------------------------------------------------------

(alexandria:define-constant +patch-elements+   "fluxion-patch"   :test #'equal
  :documentation "SSE event type string for DOM patch operations.")
(alexandria:define-constant +patch-keyed+ "fluxion-keyed" :test #'equal
  :documentation "SSE event for a keyed collection's changed rows and optional new order.")
(alexandria:define-constant +remove-elements+  "fluxion-remove"  :test #'equal
  :documentation "SSE event type string for DOM element removal.")
(alexandria:define-constant +append-elements+  "fluxion-append"  :test #'equal
  :documentation "SSE event type string for appending child elements.")
(alexandria:define-constant +prepend-elements+ "fluxion-prepend" :test #'equal
  :documentation "SSE event type string for prepending child elements.")
(alexandria:define-constant +patch-signals+    "fluxion-signals" :test #'equal
  :documentation "SSE event type string for updating client-side signals.")
(alexandria:define-constant +execute-script+   "fluxion-script"  :test #'equal
  :documentation "SSE event type string for executing JavaScript on the client.")
(alexandria:define-constant +redirect+         "fluxion-redirect" :test #'equal
  :documentation "SSE event type string for browser navigation.")

;;; -------------------------------------------------------
;;; SSE event structure
;;; -------------------------------------------------------

(defgeneric event-type (event)
  (:documentation "The SSE event type field (e.g. \"fluxion-patch\", \"fluxion-script\")."))

(defgeneric event-data (event)
  (:documentation "The event payload (alist), JSON-encoded when formatted."))

(defgeneric event-id (event)
  (:documentation "Optional SSE event ID. The browser uses this for reconnection (Last-Event-ID)."))

(defgeneric event-retry (event)
  (:documentation "Optional SSE retry interval in milliseconds. Tells the browser how long to wait before reconnecting."))

(defclass sse-event ()
  ((event-type :initarg :type
               :accessor event-type
               :type string
               :documentation "The SSE event type field.")
   (event-data :initarg :data
               :accessor event-data
               :documentation "The event payload, will be JSON-encoded.")
   (event-id   :initarg :id
               :accessor event-id
               :initform nil
               :documentation "Optional SSE event ID.")
   (event-retry :initarg :retry
                :accessor event-retry
                :initform nil
                :documentation "Optional SSE retry interval in milliseconds.")))

(defmethod print-object ((event sse-event) stream)
  (print-unreadable-object (event stream :type t)
    (format stream "~A" (event-type event))))

;;; -------------------------------------------------------
;;; SSE formatting
;;; -------------------------------------------------------

(defgeneric write-json-lines (stream data)
  (:documentation "Write JSON, prefixing each continuation line with data: ."))

(defmethod write-json-lines (stream data)
  (loop with json = (cl-json:encode-json-to-string data)
        for start = 0 then (1+ end)
        for end = (position #\Newline json :start start)
        do (write-string json stream :start start :end end)
        while end do (terpri stream) (write-string "data: " stream)))

(defun format-sse-event (event)
  "Format an SSE-EVENT as a string suitable for text/event-stream output."
  (with-output-to-string (s)
    (write-sse-event event s)))

(defun write-sse-event (event stream)
  "Write an SSE-EVENT to STREAM in text/event-stream format."
  (when (event-id event)
    (format stream "id: ~A~%" (event-id event)))
  (when (event-retry event)
    (format stream "retry: ~A~%" (event-retry event)))
  (format stream "event: ~A~%" (event-type event))
  ;; Custom JSON encoders can emit multiple lines. Preserve the SSE prefix
  ;; on each line without copying the payload into a list of substrings.
  (write-string "data: " stream)
  (write-json-lines stream (event-data event))
  (terpri stream)
  ;; SSE events are terminated by a blank line
  (terpri stream)
  (force-output stream))
