;;;; Clack's Hunchentoot adapter doesn't forward :listen-backlog. Keep its
;;;; request/response implementation, but construct our own acceptor when
;;;; the app explicitly requests a backlog. No global taskmaster overrides.
(defpackage #:clack/handler/fluxion-hunchentoot
  (:use #:cl)
  (:export #:run #:stop))

(in-package #:clack/handler/fluxion-hunchentoot)

(defun run (app &rest options &key address port debug listen-backlog max-thread-count max-accept-count
                     &allow-other-keys)
  (unless listen-backlog
    (return-from run (apply #'clack.handler.hunchentoot:run app options)))
  (when (uiop:getenv "SERVER_STARTER_PORT")
    (error "Hunchentoot cannot use Server::Starter."))
  (clack.handler.hunchentoot::initialize)
  (let ((taskmaster
          (apply #'make-instance 'hunchentoot:one-thread-per-connection-taskmaster
                 (when max-thread-count
                   (list :max-thread-count max-thread-count :max-accept-count max-accept-count)))))
    ;; START launches the acceptor's own thread and reports bind failures
    ;; synchronously. Clack holds the acceptor and calls STOP below.
    (hunchentoot:start
     (make-instance 'clack.handler.hunchentoot::clack-acceptor
                    :app app :debug debug :address address :port port
                    :listen-backlog listen-backlog :taskmaster taskmaster
                    :access-log-destination nil :error-template-directory nil))))

(defun stop (acceptor)
  (hunchentoot:stop acceptor))

(in-package #:fluxion.server)

(defmethod transport-worker-limit ((backend (eql :hunchentoot)))
  (hunchentoot:taskmaster-max-thread-count
   (make-instance 'hunchentoot:one-thread-per-connection-taskmaster)))

#+(and linux sbcl)
(defun wrap-hunchentoot-transport (handler)
  ;; Avoid delayed ACKs on separate header and body writes. Older Clack
  ;; adapters may not bind the accepted socket.
  (let ((socket-var (find-symbol "*CLIENT-SOCKET*" :clack.handler.hunchentoot)))
    (if socket-var
        (lambda (env)
          (when (and (boundp socket-var) (symbol-value socket-var))
            (setf (usocket:socket-option (symbol-value socket-var) :tcp-nodelay) t))
          (funcall handler env))
        handler)))

(defmethod open-transport ((backend (eql :hunchentoot)) app handler address debug)
  (let ((backlog (app-listen-backlog app))
        (threads (app-max-thread-count app)))
    (apply #'clack:clackup
           #+(and linux sbcl) (wrap-hunchentoot-transport handler)
           #-(and linux sbcl) handler
           :port (app-port app) :address address :debug debug :server :fluxion-hunchentoot
           (append (when backlog (list :use-thread nil :listen-backlog backlog))
                   (when threads
                     (list :max-thread-count threads :max-accept-count (app-max-accept-count app)))))))

(pushnew :hunchentoot *loaded-transports*)
