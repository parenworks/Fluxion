;;;; Listener lifecycle and SSE delivery. The web system loads no concrete server.

(in-package #:fluxion.server)

(defgeneric open-transport (backend app handler address debug)
  (:documentation "Start HANDLER and return a non-NIL listener handle for CLOSE-TRANSPORT."))

(defgeneric close-transport (backend app handle)
  (:documentation "Release a listener and its resources. HANDLE may be NIL after failed startup."))

(defgeneric serve-stream (backend app env queue writer batch initial-p period)
  (:documentation "Own QUEUE and WRITER until disconnect. Call BATCH with a sink and timeout in seconds."))

(defgeneric transport-worker-limit (backend)
  (:documentation "Default finite request-thread limit, or NIL if unknown or inapplicable.")
  (:method (backend) nil))

(defvar *loaded-transports* nil)

(defun default-transport ()
  (if (and (member :hunchentoot *loaded-transports*) (not (member :woo *loaded-transports*)))
      :hunchentoot
      :woo))

(defun ensure-transport (backend)
  ;; Existing applications can select the other backend at START. Packaged
  ;; images should depend on the desired adapter and never need this fallback.
  (when (and (member backend '(:woo :hunchentoot))
             (not (member backend *loaded-transports*)))
    (asdf:load-system (ecase backend
                        (:woo "fluxion/woo")
                        (:hunchentoot "fluxion/hunchentoot")))))

(defmethod close-transport (backend app handle)
  (when handle (clack:stop handle)))
