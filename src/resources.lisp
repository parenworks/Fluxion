;;;; Standalone Lattice resource ownership.

(in-package #:fluxion.cells)

(defclass resource-scope ()
  ((lock :initform (bordeaux-threads:make-lock "fluxion-resources") :reader scope-lock)
   (cleanups :initform nil :accessor scope-cleanups)
   (closed :initform nil :accessor scope-closed-p))
  (:documentation "Owner of cleanup callbacks. Components are resource scopes."))

(defun make-resource-scope ()
  "Make a standalone owner for subscriptions and application resources."
  (make-instance 'resource-scope))

(defgeneric disposed-p (resource)
  (:documentation "True once RESOURCE has been closed to new work."))

(defgeneric dispose (resource)
  (:documentation "Release RESOURCE once. Already claimed callbacks may finish.
Scope cleanups run newest first. All are attempted before the first error is re-signalled."))

(defmethod disposed-p ((owner resource-scope))
  (bordeaux-threads:with-lock-held ((scope-lock owner))
    (scope-closed-p owner)))

(defun on-dispose (owner cleanup)
  "Register a zero-argument CLEANUP with OWNER. Run immediately if already closed."
  (check-type cleanup function)
  (let ((closed (bordeaux-threads:with-lock-held ((scope-lock owner))
                  (if (scope-closed-p owner)
                      t
                      (progn (push cleanup (scope-cleanups owner)) nil)))))
    (when closed (funcall cleanup)))
  cleanup)

(defun forget-cleanup (owner cleanup)
  ;; Manual disconnection must not retain a closure until the owner expires.
  (bordeaux-threads:with-lock-held ((scope-lock owner))
    (setf (scope-cleanups owner) (delete cleanup (scope-cleanups owner) :count 1))))

(defmethod dispose ((owner resource-scope))
  (let ((cleanups (bordeaux-threads:with-lock-held ((scope-lock owner))
                    (when (scope-closed-p owner) (return-from dispose nil))
                    (setf (scope-closed-p owner) t)
                    (shiftf (scope-cleanups owner) nil)))
        (failure nil))
    ;; Never call application code or acquire a graph lock under the scope lock.
    (dolist (cleanup cleanups)
      (handler-case (funcall cleanup)
        (error (e) (unless failure (setf failure e)))))
    (when failure (error failure))
    t))
