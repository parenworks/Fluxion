;;;; Clack's Hunchentoot adapter doesn't forward :listen-backlog. Keep its
;;;; request/response implementation, but construct our own acceptor when
;;;; the app explicitly requests a backlog. No global taskmaster overrides.
(defpackage #:clack/handler/fluxion-hunchentoot
  (:use #:cl)
  (:export #:run #:stop))

(in-package #:clack/handler/fluxion-hunchentoot)

(defun run (app &key address port debug listen-backlog max-thread-count max-accept-count
                     &allow-other-keys)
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
