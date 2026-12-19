;;;; -*- encoding:utf-8 -*-
;;;; Fluxion - Package definitions

(defpackage #:fluxion.protocol
  (:use #:cl)
  (:export
   ;; SSE event types
   #:sse-event
   #:event-type
   #:event-data
   #:event-id
   #:event-retry
   #:format-sse-event
   #:write-sse-event
   ;; Event type constants
   #:+patch-elements+
   #:+patch-keyed+
   #:+remove-elements+
   #:+append-elements+
   #:+prepend-elements+
   #:+patch-signals+
   #:+execute-script+
   #:+redirect+))

(defpackage #:fluxion.events
  (:use #:cl #:fluxion.protocol)
  (:export
   #:make-patch-event
   #:make-remove-event
   #:make-append-event
   #:make-prepend-event
   #:make-signal-event
   #:make-script-event
   #:make-redirect-event))

(defpackage #:fluxion.signals
  (:use #:cl)
  (:export
   #:signal-store
   #:make-signal-store
   #:get-signal
   #:set-signal
   #:signals-to-alist
   #:alist-to-signals
   #:merge-signals))

(defpackage #:fluxion.components
  (:use #:cl)
  (:export
   #:component
   #:component-id
   #:component-signals
   #:render
   #:handle-action
   #:defaction
   #:defcomponent
   #:keyed-collection #:make-keyed-collection #:collection-source #:collection-page
   #:patch-component
   #:component-selector
   #:component-dirty-p
   #:component-last-html
   #:mark-dirty
   #:clear-dirty
   ;; Lifecycle callbacks
   #:component-mounted
   #:component-unmounted
   #:component-connected
   ;; Composition
   #:component-parent
   #:component-children
   #:component-session
   #:add-child
   #:remove-child
   #:propagate-session
   #:component-root
   #:find-child))

(defpackage #:fluxion.render
  (:use #:cl #:fluxion.components)
  (:export
   #:render-to-string
   #:render-page
   #:fluxion-script-tag
   #:csrf-meta-tag))

(defpackage #:fluxion.validation
  (:use #:cl)
  (:export
   #:validation-result
   #:make-validation-result
   #:add-error
   #:field-error
   #:valid-p
   #:errors-alist
   #:errors-plist
   #:validate
   #:action-field
   #:validation-error-events
   #:clear-error-events
   ;; Built-in validators
   #:required
   #:min-length
   #:max-length
   #:matches-pattern
   #:email
   #:integer-string
   #:number-string
   #:one-of
   #:predicate
   #:confirmed))

(defpackage #:fluxion.server
  (:use #:cl
        #:fluxion.protocol
        #:fluxion.events
        #:fluxion.signals
        #:fluxion.components
        #:fluxion.cells
        #:fluxion.render)
  (:local-nicknames (#:bt #:bordeaux-threads))
  (:export
   #:fluxion-app
   #:make-fluxion-app
   #:register-component
   #:register-component-factory
   #:find-component
   #:register-action
   #:open-transport
   #:close-transport
   #:serve-stream
   #:transport-worker-limit
   #:start
   #:stop
   #:patch
   #:send-event
   #:*current-session*
   #:session
   #:session-id
   #:session-graph
   #:session-component
   #:session-components
   #:session-csrf-token
   #:session-user
   #:session-user-roles
   #:authenticated-p
   #:authenticate
   #:logout
   #:has-role-p
   #:require-auth
   #:require-role
   #:router
   #:make-router
   #:add-route
   #:defroute
   #:dispatch-route
   #:router-handler
   #:app-handler
   #:app-server
   #:app-port
   #:app-session-lock
   #:app-sessions
   #:push-event
   #:push-events
   #:push-component-patch
   #:parse-request-body
   #:parse-form-body
   #:app-session-ttl
   #:app-reaper-interval
   #:reap-sessions
   #:touch-session
   #:session-expired-p
   #:close-event-queue
   #:ensure-event-queue
   #:session-event-queue
   #:session-stream-count
   #:eq-closed-p
   #:start-session-reaper
   #:stop-session-reaper
   #:app-request-log
   #:app-session-store
   #:restore-sessions
   #:serialize-session
   #:app-component-factories
   ;; Session store protocol
   #:store-session
   #:load-session
   #:delete-session
   #:load-all-sessions
   #:gc-sessions
   #:store-setup
   #:memory-session-store
   #:session-created-at
   #:session-last-accessed-at
   #:app-started-at
   #:app-uptime-seconds
   #:app-session-count
   #:app-sse-connection-count
   #:app-capacity
   #:health-response
   #:log-request
   #:format-log-timestamp
   ;; Conditions
   #:fluxion-error
   #:fluxion-error-message
   #:session-not-found
   #:session-not-found-id
   #:csrf-validation-error
   #:action-dispatch-error
   #:action-dispatch-error-path
   #:action-dispatch-error-cause
   #:component-not-found
   #:component-not-found-id
   #:request-parse-error
   ;; Middleware
   #:add-middleware
   #:remove-middleware
   #:clear-middleware
   #:app-middleware
   #:wrap-handler
   #:make-request-logger
   #:make-rate-limiter
   #:make-cors-middleware))

(defpackage #:fluxion
  (:use #:cl)
  (:nicknames #:fx)
  (:import-from #:fluxion.components
   #:component #:component-id #:render #:handle-action #:defaction
   #:defcomponent #:patch-component #:mark-dirty #:clear-dirty
   #:keyed-collection #:make-keyed-collection #:collection-source #:collection-page
   #:component-selector
   #:component-mounted #:component-unmounted #:component-connected
   #:component-parent #:component-children #:component-session
   #:add-child #:remove-child #:component-root #:find-child)
  (:import-from #:fluxion.server
   #:fluxion-app #:make-fluxion-app
   #:register-component #:register-component-factory #:register-action
   #:start #:stop #:patch #:send-event
   #:session #:session-component #:session-csrf-token #:session-graph
   #:session-user #:session-user-roles
   #:authenticated-p #:authenticate #:logout #:has-role-p
   #:require-auth #:require-role
   #:router #:make-router #:add-route #:defroute #:dispatch-route
   #:router-handler
   #:push-event #:push-events #:push-component-patch
   #:find-component #:*current-session*
   #:app-handler #:app-sessions #:app-session-lock
   #:add-middleware #:remove-middleware #:clear-middleware
   #:make-request-logger #:make-rate-limiter #:make-cors-middleware)
  (:import-from #:fluxion.events
   #:make-patch-event #:make-remove-event #:make-append-event
   #:make-prepend-event #:make-signal-event #:make-script-event
   #:make-redirect-event)
  (:import-from #:fluxion.cells
   #:graph #:make-graph #:current-graph #:with-graph #:graph-of #:graph-mismatch
   #:graph-epoch #:cell-version #:cell-changed-at #:cell-verified-at #:cell-snapshot
   #:with-reactive-trace #:trace-events #:trace-truncated-p #:trace-dot
   #:resource-scope #:make-resource-scope #:on-dispose #:dispose #:disposed-p
   #:effect #:make-effect
   #:cell #:make-cell #:cell-value #:cell-name
   #:watch #:unwatch #:connect #:disconnect
   #:computed-cell #:make-computed #:recompute
   #:propagator #:make-propagator #:fire-propagator #:remove-propagator
   #:make-constraint #:make-constraint-network #:solve-constraints
   #:constraint-conflict #:constraint-nonconvergence
   #:with-cell-lock #:with-transaction)
  (:import-from #:fluxion.render
   #:render-to-string #:render-page #:fluxion-script-tag #:csrf-meta-tag)
  (:import-from #:fluxion.protocol
   #:format-sse-event #:write-sse-event)
  (:import-from #:fluxion.validation
   #:validate #:valid-p #:field-error #:errors-alist #:action-field
   #:validation-error-events #:clear-error-events)
  (:export
   ;; Components
   #:component #:component-id #:component-selector
   #:render #:handle-action #:defaction #:defcomponent
   #:keyed-collection #:make-keyed-collection #:collection-source #:collection-page
   #:patch-component #:mark-dirty #:clear-dirty
   #:component-mounted #:component-unmounted #:component-connected
   ;; Composition
   #:component-parent #:component-children #:component-session
   #:add-child #:remove-child #:component-root #:find-child
   ;; Server
   #:fluxion-app #:make-fluxion-app
   #:register-component #:register-component-factory #:register-action
   #:start #:stop #:patch #:send-event
   #:session #:session-component #:session-csrf-token #:session-graph
   #:session-user #:session-user-roles
   #:authenticated-p #:authenticate #:logout #:has-role-p
   #:require-auth #:require-role
   #:router #:make-router #:add-route #:defroute #:dispatch-route
   #:router-handler
   #:push-event #:push-events #:push-component-patch
   #:find-component #:*current-session*
   #:app-handler #:app-sessions #:app-session-lock
   ;; Middleware
   #:add-middleware #:remove-middleware #:clear-middleware
   #:make-request-logger #:make-rate-limiter #:make-cors-middleware
   ;; Events
   #:make-patch-event #:make-remove-event #:make-append-event
   #:make-prepend-event #:make-signal-event #:make-script-event
   #:make-redirect-event
   ;; Cells
   #:graph #:make-graph #:current-graph #:with-graph #:graph-of #:graph-mismatch
   #:graph-epoch #:cell-version #:cell-changed-at #:cell-verified-at #:cell-snapshot
   #:with-reactive-trace #:trace-events #:trace-truncated-p #:trace-dot
   #:resource-scope #:make-resource-scope #:on-dispose #:dispose #:disposed-p
   #:effect #:make-effect
   #:cell #:make-cell #:cell-value #:cell-name
   #:watch #:unwatch #:connect #:disconnect
   #:computed-cell #:make-computed #:recompute
   #:propagator #:make-propagator #:fire-propagator #:remove-propagator
   #:make-constraint #:make-constraint-network #:solve-constraints
   #:constraint-conflict #:constraint-nonconvergence
   #:with-cell-lock #:with-transaction
   ;; Render
   #:render-to-string #:render-page #:fluxion-script-tag #:csrf-meta-tag
   ;; Protocol
   #:format-sse-event #:write-sse-event
   ;; Validation
   #:validate #:valid-p #:field-error #:errors-alist #:action-field
   #:validation-error-events #:clear-error-events))
