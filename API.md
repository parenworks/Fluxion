# Fluxion API Reference

Auto-generated from source docstrings.

---

## Components - CLOS component model, rendering, patching

Package: `fluxion.components`

### Class: `component`

Base class for all Fluxion components.

Slots:

- **`id`** - Unique identifier, used as the DOM element ID and CSS selector target.
- **`signals`** - Optional signal-store for this component's reactive state.
- **`dirty-p`** - Whether this component needs re-rendering.
- **`last-html`** - Cached HTML from the last render, used for dirty comparison.
- **`parent`** - Parent component, or NIL for top-level components.
- **`children`** - List of child components nested inside this component.
- **`session-ref`** - Back-pointer to the owning session. Set during session creation.

### Class: `keyed-collection`

A session component that reconciles an ordered sequence by stable row key.

Slots:

- **`source`**
- **`key`**
- **`renderer`**
- **`tag`**
- **`lock`**
- **`view`**

### Generic Functions

**`add-child (parent child)`** - Add CHILD as a nested child of PARENT.
Sets the child's parent back-pointer and propagates the session reference.
If CHILD was previously parented elsewhere, it is removed from the old parent first.

**`collection-source (collection)`** - Return the Lattice cell supplying COLLECTION's ordered items.

**`component-children (component)`** - List of child components nested inside this component.

**`component-connected (component session)`** - Called when the SSE stream is established for SESSION.
This fires each time the browser opens (or re-opens) the EventSource
connection. Override to push initial state or start session-specific
background work.
Default method does nothing.

**`component-dirty-p (component)`** - Whether this component needs re-rendering. Set by mark-dirty, cleared by patch-component.

**`component-id (component)`** - Unique identifier string, used as the DOM element ID and CSS selector target.

**`component-last-html (component)`** - Cached HTML from the last render. Used for dirty comparison to avoid sending no-op patches.

**`component-mounted (component session)`** - Called when COMPONENT is first created for a SESSION.
This happens during session creation when component factories run.
Override to perform per-session initialisation (start timers, open
resources, set initial state based on session context).
Default method does nothing.

**`component-parent (component)`** - The parent component, or NIL if this is a top-level component.

**`component-root (component)`** - Walk up the parent chain to find the root (top-level) component.

**`component-session (component)`** - Back-pointer to the session that owns this component. Set automatically during session creation.

**`component-signals (component)`** - Optional signal-store for this component's client-side reactive state.

**`component-unmounted (component session)`** - Called before disposing a factory component on expiry, stop or failed mount.
Override to perform cleanup (cancel timers, close connections, release
resources). Called after registry removal, outside the session lock.
Registered cleanups run even if this callback fails.

**`find-child (component id)`** - Find a descendant component by ID. Searches breadth-first.

**`handle-action (component action params)`** - Handle an incoming ACTION for COMPONENT.
ACTION is a keyword symbol identifying the action.
PARAMS is an alist of request parameters / signals.
Methods should mutate component state and return a list of SSE
events to send to the client, or use (patch component) as a
convenience.

**`patch-component (component &key mode force)`** - Return a list containing a single patch event for COMPONENT.
Re-renders the component and targets its DOM selector.
If the rendered HTML is identical to the cached version and FORCE
is NIL, returns an empty list (no patch sent).

**`remove-child (parent child)`** - Remove CHILD from PARENT's children list.
Clears the child's parent back-pointer. This is not disposal: session
components can be detached and reused. Dispose permanently discarded children explicitly.

**`render (component)`** - Render COMPONENT to an HTML string.  This is the primary method
application code must specialise.  Should return a string of HTML
with an element whose id matches (component-id component).

### Macros

**`defaction (component-class action-name (component-var &optional
                             (params-var (gensym params))) &body body)`** *(macro)* - Define an action handler for COMPONENT-CLASS.
ACTION-NAME is a keyword symbol (e.g. :increment).
COMPONENT-VAR is bound to the component instance.
PARAMS-VAR is bound to the request params alist.
BODY should mutate state and return a list of SSE events.
If BODY returns NIL, a default patch of the component is sent.

**`defcomponent (name &key id slots render)`** *(macro)* - Define a Fluxion component in a single form.

NAME is the class name.
ID is the component DOM id (string). Defaults to the downcased name.
SLOTS is a list of slot specs. Each spec is (slot-name &key cell initform accessor test).
  When :cell is T, the slot is backed by a reactive cell and automatically
  connected to the component. The accessor reads/writes through cell-value.
RENDER is a body form that returns an HTML string. Inside the body, SELF
  is bound to the component instance.

Example:
  (defcomponent counter
    :id "counter"
    :slots ((count :cell t :initform 0 :accessor counter-count))
    :render (spinneret:with-html-string
              (:div :id (component-id self)
                (:p (format nil "Count: ~D" (counter-count self))))))

### Functions

**`clear-dirty (component)`** - Clear the dirty flag on COMPONENT.

**`collection-page (items limit &key (offset 0) test)`** - Return at most LIMIT matching items in source order as a fresh list,
and a second value indicating another match. OFFSET counts matches, not
input rows. Stop at the first match beyond the page. Use in a computed
cell over an ordered sequence; apply authorization before paging.

**`component-selector (component)`** - Return the CSS selector string that targets COMPONENT's root element.

**`make-keyed-collection (&key id selector source key render (tag ul))`** - Create a collection rooted at ID or SELECTOR (a simple #id). SOURCE is
a cell of immutable sequences. KEY returns a unique string or integer.
RENDER returns trusted inner HTML for an item, reused for EQUAL items.
TAG is :UL or :OL with LI rows, or :DIV with DIV rows. Register a fresh
instance per session with an appropriate recovery policy.

**`mark-dirty (component)`** - Mark COMPONENT as needing re-rendering.

**`propagate-session (component session)`** - Set the session reference on COMPONENT and all its descendants.

---

## Cells / Lattice - reactive cells, computed cells, propagators, transactions

Package: `fluxion.cells`

### Class: `cell`

A reactive value container that notifies watchers on change.

Slots:

- **`value`** - The current value held by this cell.
- **`version`**
- **`changed-at`**
- **`verified-at`**
- **`name`** - Optional name for debugging.
- **`watchers`** - List of functions called with (new-value old-value) on change.
- **`equalfn`** - Comparison function to detect value changes.
- **`height`** - Topological height. 0 for base cells, max(dep)+1 for derived.

### Class: `cell-watcher`

A watcher entry pairing a callback with an optional target cell for transaction ordering.

Slots:

- **`fn`**
- **`target`**
- **`owner`**
- **`cleanup`**

### Class: `computed-cell`

A cell whose value is derived from other cells.
The thunk is re-run whenever a dependency changes, and watchers on
this cell are notified if the computed value changes.

Slots:

- **`thunk`** - Zero-argument function that computes the value.
- **`dependencies`** - List of cells this computed depends on.
- **`update-fn`** - The watcher function installed on dependencies.

### Class: `constraint`

One directed equation in an explicit constraint network.

Slots:

- **`inputs`**
- **`output`**
- **`fn`**
- **`name`**

### Class: `constraint-conflict`

An equation disagrees with a pinned value or another writer.

Slots:

- **`cell`**
- **`rule`**
- **`expected`**
- **`proposed`**

### Class: `constraint-network`

A reusable dependency plan for explicit, staged constraint solves.

Slots:

- **`writers`**
- **`groups`**
- **`absolute`**
- **`relative`**
- **`limit`**
- **`rational-limit`**

### Class: `constraint-nonconvergence`

A cyclic group hit :OSCILLATION, :ITERATION-LIMIT or :RATIONAL-LIMIT.

Slots:

- **`reason`**
- **`iterations`**
- **`cells`**

### Class: `effect`

A disposable subscription to a settled tuple of cell values.

Slots:

- **`inputs`**
- **`fn`**
- **`scheduler`**
- **`owner`**
- **`cleanup`**
- **`subscriptions`**

### Class: `graph`

An independent reactive domain with its own transaction lock.

Slots:

- **`clock`**
- **`lock`**

### Class: `graph-mismatch`

An operation attempted to nest locks or dependencies across graphs.

### Class: `propagation-limit-exceeded`

Slots:

- **`rounds`**
- **`remaining`**

### Class: `propagator`

A propagator connects input cells to output cells.
When any input cell changes, the function is applied to all input values
and the result(s) written to the output cell(s).

Slots:

- **`name`** - Optional name for debugging.
- **`inputs`** - List of input cells.
- **`outputs`** - List of output cells.
- **`fn`** - Function: receives input values as arguments, returns output value(s).
- **`installed-watchers`** - Watcher functions installed on input cells.
- **`active-p`** - Re-entrance guard. Prevents direct cycles.

### Class: `resource-scope`

Owner of cleanup callbacks. Components are resource scopes.

Slots:

- **`lock`**
- **`cleanups`**
- **`closed`**

### Generic Functions

**`cell-height (cell)`** - Graph height for inspection: 0 for base cells, max(dependency heights) + 1 for computed cells.

**`cell-name (cell)`** - Optional name (string or symbol) for debugging and print representation.

**`cell-test (cell)`** - Equality function used to detect value changes (default #'equal). The cell only notifies watchers when the new value differs by this test.

**`cell-watchers (cell)`** - List of watcher entries called with (new-value old-value) on change.

**`computed-dependencies (computed-cell)`** - List of cells this computed cell depends on. Automatically tracked and updated on each recomputation.

**`conflict-cell (condition)`**

**`conflict-expected (condition)`**

**`conflict-proposed (condition)`**

**`conflict-rule (condition)`**

**`constraint-cells (condition)`**

**`constraint-iterations (condition)`**

**`constraint-reason (condition)`**

**`dispose (resource)`** - Release RESOURCE once. Already claimed callbacks may finish.
Scope cleanups run newest first. All are attempted before the first error is re-signalled.

**`disposed-p (resource)`** - True once RESOURCE has been closed to new work.

**`graph-of (node)`** - Return the owning graph of a cell, propagator or effect.

**`propagation-limit-remaining (condition)`**

**`propagation-limit-rounds (condition)`**

**`propagator-inputs (propagator)`** - List of input cells that trigger this propagator when changed.

**`propagator-name (propagator)`** - Optional name (string or symbol) for debugging and print representation.

**`propagator-outputs (propagator)`** - List of output cells written by this propagator when it fires.

### Macros

**`with-cell-lock (&body body)`** *(macro)* - Execute BODY while holding the selected graph's lock.

**`with-graph ((graph) &body body)`** *(macro)* - Select GRAPH for BODY without locking it. Use WITH-TRANSACTION to batch writes.

**`with-reactive-trace ((log &key (graph '(current-graph)) (limit 1024)) &body body)`** *(macro)* - Bind LOG to an empty trace and run BODY, preserving its return values.
Record at most LIMIT events for GRAPH on this thread. Return LOG from BODY
to inspect it later. No names, application values or rendered text are saved.

**`with-transaction (&body body)`** *(macro)* - Batch writes in BODY. Settle computed dependencies and propagators
before delivering coalesced watcher notifications. This is not rollback.
Transactions nest: only the outermost transaction flushes.
The outermost transaction locks the current graph. In a worker thread,
select the owner with WITH-GRAPH before starting the transaction.

### Functions

**`cell-changed-at (cell)`** - Graph epoch when CELL last changed value, or its construction epoch.

**`cell-snapshot (cell)`** - Read value, version, changed epoch and verified epoch together as four values.
Tracks the value as a dependency like CELL-VALUE. The value is not copied.

**`cell-value (cell)`** - Read the current value of CELL.
When called inside a computed cell's thunk, records the read for dependency tracking.
Thread-safe: acquires the cell graph lock.

**`cell-verified-at (cell)`** - Graph epoch when CELL was last initialized, changed, evaluated or checked by settlement.

**`cell-version (cell)`** - Count accepted value changes since construction, including changes within one epoch.

**`collect-event (event)`** - Append EVENT to *pending-events* if we are inside an action dispatch.

**`collect-events (events)`** - Append a list of EVENTS to *pending-events*.

**`connect (cell component &key (mode morph) (owner
                                  (when (typep component 'resource-scope)
                                    component)))`** - Connect CELL to COMPONENT so that changes auto-patch.
When CELL's value changes, COMPONENT is re-rendered and a patch event
is collected into *pending-events* (if bound).
Transactions coalesce patches for the same component and mode.
The component owns the subscription by default. Pass :OWNER NIL for manual lifetime.
Returns the watcher entry (useful for later disconnection).

**`constraint-name (instance)`**

**`current-graph ()`** - Return the graph selected for new cells and explicit transactions.

**`disconnect (cell watcher)`** - Remove a previously connected watcher from CELL.

**`drain-pending-events ()`** - Return and clear all pending events collected during this action.
Returns them in the order they were collected.

**`fire-propagator (propagator)`** - Run the propagator: read inputs, apply function, write outputs.
Returns immediately if this propagator is already firing (re-entrance guard).
Wraps output writes in a transaction to prevent glitches.

**`graph-epoch (&optional (graph (current-graph)))`** - Read GRAPH's logical update clock. Epochs are local to a graph, not durable revisions.

**`make-cell (value &key name (test #'equal))`** - Create a new cell with initial VALUE.

**`make-cell-watcher (&key ((fn fn) nil) ((target target) nil) ((owner owner) nil) ((cleanup cleanup)
                                                              nil))`**

**`make-computed (thunk &key name (test #'equal))`** - Create a computed cell. THUNK is a zero-argument function that reads
other cells to produce a value. Dependencies are tracked automatically.
All dependencies must belong to the current graph.

**`make-constraint (&key inputs output fn name)`** - Describe one equation OUTPUT = FN(INPUTS) on ordinary source cells.
FN must be pure and use only its arguments. This installs no watchers.

**`make-constraint-network (rules &key (absolute-tolerance 0) (relative-tolerance 0) (max-iterations 100) (rational-limit
                                                                               (ash
                                                                                1
                                                                                128)))`** - Compile a nonempty list of equations for one graph. The first rule for
each output supplies a candidate; all other rules must agree. Only cycles
use numerical tolerances, iteration bounds and the optional rational size guard.

**`make-effect (inputs fn &key owner (scheduler #'funcall))`** - Subscribe FN to a nonempty list of cells in one graph. No initial call.
After a net change, pass final values as positional arguments once per outer
transaction. SCHEDULER receives a zero-argument job after graph unlock;
by default it runs on the writing thread. Dispose the handle or its OWNER
to detach subscriptions and invalidate jobs that have not yet started.

**`make-graph ()`**

**`make-propagator (&key inputs fn outputs name)`** - Create and activate a propagator.
FN receives the current values of INPUTS as arguments.
For a single output, FN returns one value.
For multiple outputs, FN returns a list of values.
All endpoints must share one graph, which also owns the propagator.

**`make-resource-scope ()`** - Make a standalone owner for subscriptions and application resources.

**`on-dispose (owner cleanup)`** - Register a zero-argument CLEANUP with OWNER. Run immediately if already closed.

**`rational-too-large-p (value &optional (limit (expt 2 128)))`** - Return T if VALUE is a rational whose numerator or denominator
exceeds LIMIT (default 2^128).  Useful for detecting runaway growth
in propagator cycles that converge to irrational fixed points.

**`recompute (computed)`** - Recalculate COMPUTED's value by running its thunk.
Discovers dependencies via *tracking-reads* and rewires watchers.
Updates height to max(dep heights) + 1 for graph inspection.

**`remove-propagator (propagator)`** - Remove the propagator's watchers from its input cells.

**`solve-constraints (network &rest edits)`** - Solve NETWORK with alternating CELL VALUE edits pinned for this solve.
Return NETWORK and the total cyclic sweeps. Conflicts and nonconvergence
signal before publication. Success publishes in one Lattice transaction.

**`trace-dot (log)`** - Return a Graphviz DOT diagram of the captured event history.
Edges show recorded triggers, not every static dependency in the graph.

**`trace-events (log)`** - Return a detached chronological list of event plists. :CAUSES refers to
earlier event IDs. :NODE is a trace-local identity, :US elapsed microseconds.

**`trace-truncated-p (instance)`**

**`unwatch (cell entry)`** - Remove a watcher ENTRY from CELL's watchers.
ENTRY may be a cell-watcher struct or the original function.
Thread-safe: acquires the cell graph lock.

**`watch (cell fn &key target owner)`** - Register FN as a watcher on CELL.
FN is called with (new-value old-value) whenever the cell changes.
Inside a transaction, ordinary watchers receive the settled value and
the first old value once per round, unless these compare equal.
TARGET optionally references the downstream cell (for transaction scheduling).
OWNER optionally removes the watcher when disposed.
Thread-safe: acquires the cell graph lock.
Returns the watcher entry.

### Variables

**`*cell-lock*`** *(variable)* - Recursive lock of the selected graph. Use WITH-CELL-LOCK to enter it.

**`*implicit-transactions*`** *(variable)* - When true, a single source write settles the graph before notifying watchers.
Bind to NIL for the legacy immediate, possibly glitching propagation order.

**`*max-propagation-rounds*`** *(variable)* - Maximum number of propagation and feedback rounds before signalling
PROPAGATION-LIMIT-EXCEEDED.  Set to NIL to disable the cap (not recommended).

**`*pending-events*`** *(variable)* - When bound to a list, cell-triggered watchers append SSE events here.
Bound by the action dispatch machinery so that cell changes during an
action automatically produce patch events in the response.

---

## Server - application, sessions, routing, auth, SSE push, conditions

Package: `fluxion.server`

### Class: `action-dispatch-error`

Signalled when an action handler fails.

Slots:

- **`path`**
- **`cause`**

### Class: `component-not-found`

Signalled when a component ID cannot be resolved.

Slots:

- **`component-id`**

### Class: `csrf-validation-error`

Signalled when a CSRF token is missing or invalid.

### Class: `fluxion-app`

Top-level Fluxion application.

Slots:

- **`components`** - Registry of global component instances, keyed by component-id.
- **`component-factories`** - Factory functions keyed by component-id. Called to create per-session instances.
- **`recovery-policies`**
- **`actions`** - Registry of action handlers, keyed by URL path string.
- **`sessions`** - Session store, keyed by session-id string.
- **`session-lock`**
- **`session-generation`**
- **`stream-budget`**
- **`stream-pool`**
- **`woo-http-workers`**
- **`woo-stream-workers`**
- **`listen-backlog`**
- **`max-thread-count`**
- **`max-accept-count`**
- **`graph`**
- **`reactive-scope`**
- **`session-ttl`** - Session time-to-live in seconds. Default 1 hour.
- **`reaper-thread`** - Background thread that periodically removes expired sessions.
- **`reaper-stop-flag`** - When T, the reaper thread exits on its next cycle.
- **`reaper-interval`** - Seconds between session reaper runs. Default 60.
- **`static-dir`** - Directory path for serving static files (fluxion.js, etc).
- **`handler`** - The running Clack handler (used for stopping).
- **`port`**
- **`server`** - Clack server backend. :woo (default) or :hunchentoot.
- **`started-at`** - Universal time when the server was started.
- **`request-log`** - When non-nil, log every request to *standard-output*.
- **`middleware`** - List of middleware-entry structs applied at start time.
- **`parameter-keys`**
- **`session-persistence`**
- **`session-store-lock`**
- **`session-store`** - Pluggable session store for persistence. Default is in-memory only.

### Class: `fluxion-error`

Base condition for all Fluxion framework errors.

Slots:

- **`message`**

### Class: `memory-session-store`

No-op session store. Sessions live only in memory.
This is the default and preserves existing behaviour.

### Class: `request-parse-error`

Signalled when a request body cannot be parsed.

Slots:

- **`body`**

### Class: `router`

Path-based request router.

Slots:

- **`routes`** - List of route objects in registration order.
- **`not-found-handler`** - Optional handler for 404. Signature: (app session env).

### Class: `session`

A per-browser session holding its own component instances.

Slots:

- **`id`**
- **`graph`**
- **`components`** - Component instances for this session, keyed by component-id.
- **`created-at`**
- **`last-accessed-at`** - Universal time of last request using this session.
- **`event-queue`** - Event queue for persistent SSE push. Created on first /sse connect.
- **`stream-lock`**
- **`stream-revision`**
- **`closed`**
- **`csrf-token`** - Random token for CSRF protection. Validated on every POST.
- **`user`** - Application-defined user data. NIL when not authenticated.
- **`user-roles`** - List of role keywords for the authenticated user, e.g. (:admin :editor).

### Class: `session-not-found`

Signalled when a session ID cannot be resolved.

Slots:

- **`session-id`**

### Generic Functions

**`action-dispatch-error-cause (condition)`** - The underlying error that caused the action dispatch failure.

**`action-dispatch-error-path (condition)`** - The URL path of the action that failed.

**`add-middleware (app middleware &key name)`** - Add MIDDLEWARE to APP's middleware chain.
MIDDLEWARE is a function of (handler) that returns a new handler.
NAME is an optional keyword for identification and removal.
Middleware is applied in registration order (first = outermost).

**`app-component-factories (object)`**

**`app-handler (app)`** - The running Clack handler reference (used for stopping the server).

**`app-middleware (object)`**

**`app-port (object)`**

**`app-reaper-interval (app)`** - Seconds between session reaper runs.

**`app-request-log (app)`** - When non-nil, every request is logged to *standard-output*.

**`app-server (app)`** - Clack server backend keyword (:woo or :hunchentoot).

**`app-session-lock (app)`** - Lock protecting concurrent access to the session store.

**`app-session-store (object)`**

**`app-session-ttl (app)`** - Session time-to-live in seconds before idle expiry.

**`app-sessions (app)`** - Hash table of active sessions keyed by session-id string.

**`app-started-at (app)`** - Universal time when the server was started.

**`clear-middleware (app)`** - Remove all middleware from APP.

**`close-transport (backend app handle)`** - Release a listener and its resources. HANDLE may be NIL after failed startup.

**`component-not-found-id (condition)`** - The component-id string that could not be resolved.

**`delete-session (store session-id)`** - Remove a session from the backing store. Does not evict live sessions.

**`eq-closed-p (queue)`** - Whether the event queue has been closed.

**`find-component (app id &key session)`** - Find a component by ID. Checks session first, then global registry.

**`fluxion-error-message (condition)`** - Human-readable error message for the condition.

**`gc-sessions (store ttl)`** - Remove sessions from the backing store that have not been accessed
within TTL seconds. Returns the number of sessions removed.

**`load-all-sessions (store)`** - Load all sessions from the backing store.
Used on server restart to restore active sessions.
Returns a list of SESSION instances.

**`load-session (store session-id)`** - Load a session by ID from the backing store.
Returns a SESSION instance or NIL if not found.
Components and event queues are not restored (they are runtime-only).

**`open-transport (backend app handler address debug)`** - Start HANDLER and return a non-NIL listener handle for CLOSE-TRANSPORT.

**`parse-request-body (env)`** - Parse the request body from a Clack ENV as a JSON alist.
Returns NIL if no body or parse failure.
Override or wrap with :around methods for custom content types.

**`push-component-patch (session component &key mode)`** - Re-render COMPONENT and push a patch event to SESSION's SSE stream.

**`register-action (app path handler-fn)`** - Register an action handler function for PATH.
HANDLER-FN is a function of (app env) that should return a list
of SSE events to send, or write directly to an event stream.

**`register-component (app component)`** - Register a global (shared) COMPONENT instance in APP.

**`register-component-factory (app id factory-fn &key recover)`** - Register a factory function for per-session component creation.
ID is the component-id string. FACTORY-FN is a function of zero arguments
that returns a fresh component instance. RECOVER defaults to NIL. Set it to
T for a public recovery root, or a predicate of (component session) that
authorizes sending its current render on stream open and overflow.

**`remove-middleware (app name)`** - Remove middleware identified by NAME from APP.

**`serve-stream (backend app env queue writer batch initial-p period)`** - Own QUEUE and WRITER until disconnect. Call BATCH with a sink and timeout in seconds.

**`session-component (session id)`** - Find a component by ID within a SESSION.

**`session-components (session)`** - Hash table of component instances for this session, keyed by component-id.

**`session-created-at (object)`**

**`session-csrf-token (session)`** - The session's CSRF token string. Validated on every POST request.

**`session-event-queue (session)`** - The SSE event queue for this session. Created on first /sse connection.

**`session-graph (session)`** - Runtime graph used by this session's factories and requests.

**`session-id (session)`** - Unique session identifier string (used as the cookie value).

**`session-last-accessed-at (object)`**

**`session-not-found-id (condition)`** - The session-id string that could not be resolved.

**`session-user (session)`** - Application-defined user data. NIL when not authenticated.

**`session-user-roles (session)`** - List of role keywords for the authenticated user, e.g. (:admin :editor).

**`start (app page-handler &key)`** - Start the Fluxion application server. FLUXION-APP accepts
:PORT and :SERVER overrides, :ADDRESS (default 127.0.0.1) and :DEBUG (default T).

**`stop (app)`** - Stop the server, close streams and dispose live session components.
Does not delete stored session records or dispose caller-owned global components.

**`store-session (store session)`** - Persist SESSION to the backing store. Automatic mode calls this
after request dispatch, not on every in-memory mutation.

**`store-setup (store)`** - One-time initialization for the store (create tables, etc.).
Idempotent: safe to call multiple times.

**`transport-worker-limit (backend)`** - Default finite request-thread limit, or NIL if unknown or inapplicable.

### Macros

**`defroute (router-var method pattern args &body body)`** *(macro)* - Define a route on ROUTER-VAR.
METHOD is :get, :post, or :any.
PATTERN is a URL path like "/users/:id".
ARGS is a lambda list (app session env &key params).

Example:
  (defroute *router* :get "/" (app session env &key params)
    (list 200 '(:content-type "text/html") (list "Hello")))

  (defroute *router* :get "/users/:id" (app session env &key params)
    (let ((user-id (cdr (assoc :id params))))
      ...))

### Functions

**`add-route (router method pattern handler &key guard name)`** - Add a route to the router. METHOD is :get, :post, or :any.
PATTERN is a URL path like "/users/:id".
HANDLER is (app session env &key params) -> response.
GUARD is an optional (session) -> response-or-nil.

**`app-capacity (app)`** - Return an alist of configured transport limits and live SSE admission counters.
Missing limits use backend defaults. Counts are per app, not per process.

**`app-session-count (app)`** - Return the current number of active sessions.

**`app-sse-connection-count (app)`** - Return the number of sessions with active (not closed) event queues.

**`app-uptime-seconds (app)`** - Return seconds since the app was started, or 0 if not started.

**`authenticate (session user &key roles)`** - Set the authenticated user on SESSION.
USER can be any application-defined value (string, plist, CLOS object, etc.).
ROLES is an optional list of role keywords.
Regenerates the CSRF token to prevent session fixation.

**`authenticated-p (session)`** - Return T if SESSION has an authenticated user.

**`close-event-queue (queue)`** - Close QUEUE, release its admission slot once and wake any waiting reader.

**`dispatch-route (router app session env)`** - Find and dispatch the first matching route. Returns a Clack response.
If no route matches, calls the not-found-handler or returns 404.

**`ensure-event-queue (session)`** - Return a fresh manual event queue, closing the previous one.
Only HTTP streams reserve application capacity.

**`format-log-timestamp ()`** - Return a timestamp string for log output.

**`has-role-p (session role)`** - Return T if SESSION's user has ROLE in their roles list.

**`health-response (app)`** - Return a JSON health check response.

**`log-request (method path status elapsed-ms)`** - Log a request in structured format.

**`logout (session)`** - Clear the authenticated user from SESSION.
Regenerates the CSRF token.

**`make-cors-middleware (&key (allowed-origins '(*)) (allowed-methods '(get post options)) (allowed-headers
                                                                   '(content-type
                                                                     x-csrf-token)) (max-age
                                                                                     86400))`** - Return a middleware that adds CORS headers to responses.
ALLOWED-ORIGINS: list of origin strings, or '("*") for any origin.
ALLOWED-METHODS: list of HTTP method strings.
ALLOWED-HEADERS: list of header name strings.
MAX-AGE: preflight cache duration in seconds (default 86400).

**`make-fluxion-app (&key (port 5000) static-dir (session-ttl 3600) max-streams listen-backlog max-thread-count max-accept-count woo-http-workers (woo-stream-workers
                                                                                                                              2) (reactive-scope
                                                                                                                                  shared) (parameter-keys
                                                                                                                                           keyword) (session-store
                                                                                                                                                     (make-instance
                                                                                                                                                      'memory-session-store)) (session-persistence
                                                                                                                                                                               manual) (reaper-interval
                                                                                                                                                                                        60) (server
                                                                                                                                                                                             (default-transport)) (request-log
                                                                                                                                                                                                                   t))`** - Create a new Fluxion application instance.
SERVER defaults to :woo unless only the Hunchentoot adapter is loaded.
Woo uses libev for async I/O. Install libev-dev to use it.
MAX-STREAMS caps admitted SSE queues per app (NIL unlimited, 0 disabled).
WOO-HTTP-WORKERS opts into parallel Woo request loops (NIL: backend default).
WOO-STREAM-WORKERS sets the number of shared SSE formatting workers (default 2).
LISTEN-BACKLOG is the requested TCP listen backlog (Woo: 1 to 128).
MAX-THREAD-COUNT and MAX-ACCEPT-COUNT are paired Hunchentoot limits.
Keep MAX-STREAMS below the worker count and the accept count above it.
Omitted transport limits preserve backend defaults.
REQUEST-LOG: when non-nil (default T), logs every request.
REACTIVE-SCOPE: :SHARED uses the application's creation graph (default).
:SESSION selects a fresh graph per session, including restored sessions.
PARAMETER-KEYS: :KEYWORD for legacy actions, :STRING for literal JSON keys.
SESSION-PERSISTENCE :AUTOMATIC restores SESSION-STORE at startup, saves
after request dispatch and collects expired records. Default :MANUAL.
Middleware is added after creation via ADD-MIDDLEWARE.

**`make-rate-limiter (&key (requests-per-second 10) (burst 20) (key-fn nil))`** - Return a middleware that rate-limits requests using a token bucket.
REQUESTS-PER-SECOND: refill rate.
BURST: maximum tokens (allows short bursts above the steady rate).
KEY-FN: function of (env) returning a string key for per-client limiting.
         Default NIL means global (all clients share one bucket).

**`make-request-logger (&key (stream *standard-output*) (skip-health nil))`** - Return a middleware that logs each request.
STREAM: output stream (default *standard-output*).
SKIP-HEALTH: when T, omit GET /health from the log.

**`make-router (&key not-found-handler)`** - Create a new router instance.

**`parse-form-body (env)`** - Parse a URL-encoded form body from ENV, returning an alist of string pairs.
Caches the raw body string on ENV so the stream only needs to be read once.

**`patch (stream component &key (mode morph))`** - Convenience: render COMPONENT and write a patch event to STREAM.

**`push-event (session event)`** - Publish one SSE event. Delivery is best effort, not a durable log.

**`push-events (session events)`** - Publish a batch to the current stream. Disconnected pushes advance the
session cursor but are not retained for replay.

**`reap-sessions (app)`** - Remove expired sessions from APP. Closes event queues so SSE
threads unblock and terminate cleanly. Returns the number reaped.

**`require-auth (session &key (login-url /login))`** - If SESSION is not authenticated, return a redirect response to LOGIN-URL.
Returns NIL if the user is authenticated (meaning: proceed normally).
Use in page handlers as a guard:
  (or (require-auth session) (render-protected-page ...))

**`require-role (session role &key (login-url /login) (forbidden-url nil))`** - If SESSION's user lacks ROLE, return a redirect or 403 response.
Returns NIL if the user has the role (meaning: proceed normally).
If the user is not authenticated at all, redirects to LOGIN-URL.
If authenticated but lacking the role, returns 403 (or redirects to FORBIDDEN-URL).

**`restore-sessions (app)`** - Restore active sessions before serving, without remounting existing sessions.

**`router-handler (router)`** - Return a page-handler function suitable for passing to start.
This bridges the router into the existing Fluxion server.

**`send-event (stream event)`** - Write a single SSE-EVENT to STREAM.

**`serialize-session (session)`** - Convert SESSION's persistent fields to an alist for storage.
Components and event queues are runtime-only and not serialized.

**`session-expired-p (session ttl)`** - Return T if SESSION has not been accessed within TTL seconds.

**`start-session-reaper (app)`** - Start the background session reaper thread for APP.

**`stop-session-reaper (app)`** - Stop the background session reaper thread gracefully.
Sets the stop flag, interrupts the sleeping thread, and waits briefly.

**`touch-session (session)`** - Update the last-accessed-at timestamp on SESSION.

**`wrap-handler (handler app)`** - Compose all registered middleware around HANDLER.
Middleware is applied in registration order: first registered = outermost.

### Variables

**`*current-session*`** *(variable)* - The session for the current request. Bound during request dispatch.

---

## Events - SSE event constructors

Package: `fluxion.events`

### Functions

**`make-append-event (selector fragment &key id)`** - Create an append-elements event.
Appends FRAGMENT as a child of the element matching SELECTOR.

**`make-patch-event (selector fragment &key (mode morph) id)`** - Create a patch-elements event.
SELECTOR is a CSS selector string.
FRAGMENT is the HTML string to patch into the DOM.
MODE is one of "morph", "replace", "inner" (default: "morph").

**`make-prepend-event (selector fragment &key id)`** - Create a prepend-elements event.
Prepends FRAGMENT as a child of the element matching SELECTOR.

**`make-redirect-event (url &key id)`** - Create a redirect event.
URL is the location to navigate to.

**`make-remove-event (selector &key id)`** - Create a remove-elements event.
SELECTOR is a CSS selector for the element(s) to remove.

**`make-script-event (script &key id)`** - Create an execute-script event.
SCRIPT is a JavaScript string to evaluate on the client.

**`make-signal-event (signals &key id)`** - Create a patch-signals event.
SIGNALS is an alist of signal-name / value pairs to update on the client.

---

## Protocol - low-level SSE formatting

Package: `fluxion.protocol`

### Class: `sse-event`

Slots:

- **`event-type`** - The SSE event type field.
- **`event-data`** - The event payload, will be JSON-encoded.
- **`event-id`** - Optional SSE event ID.
- **`event-retry`** - Optional SSE retry interval in milliseconds.

### Generic Functions

**`event-data (event)`** - The event payload (alist), JSON-encoded when formatted.

**`event-id (event)`** - Optional SSE event ID. The browser uses this for reconnection (Last-Event-ID).

**`event-retry (event)`** - Optional SSE retry interval in milliseconds. Tells the browser how long to wait before reconnecting.

**`event-type (event)`** - The SSE event type field (e.g. "fluxion-patch", "fluxion-script").

### Functions

**`format-sse-event (event)`** - Format an SSE-EVENT as a string suitable for text/event-stream output.

**`write-sse-event (event stream)`** - Write an SSE-EVENT to STREAM in text/event-stream format.

### Variables

**`+append-elements+`** *(variable)* - SSE event type string for appending child elements.

**`+execute-script+`** *(variable)* - SSE event type string for executing JavaScript on the client.

**`+patch-elements+`** *(variable)* - SSE event type string for DOM patch operations.

**`+patch-keyed+`** *(variable)* - SSE event for a keyed collection's changed rows and optional new order.

**`+patch-signals+`** *(variable)* - SSE event type string for updating client-side signals.

**`+prepend-elements+`** *(variable)* - SSE event type string for prepending child elements.

**`+redirect+`** *(variable)* - SSE event type string for browser navigation.

**`+remove-elements+`** *(variable)* - SSE event type string for DOM element removal.

---

## Render - HTML page rendering helpers

Package: `fluxion.render`

### Functions

**`csrf-meta-tag (token)`** - Return an HTML meta tag containing the CSRF token.
The client runtime reads this and includes it in every POST request.

**`fluxion-script-tag (&key (path /static/fluxion.js))`** - Return an HTML <script> tag that loads the Fluxion client runtime.

**`render-page (&key title body-html head-html csrf-token (script-path /static/fluxion.js))`** - Render a full HTML page shell with the Fluxion client runtime included.
TITLE is the page title.
BODY-HTML is a string of HTML to place in the <body>.
HEAD-HTML is optional extra HTML for the <head>.
CSRF-TOKEN is the session's CSRF token (included as a meta tag).
SCRIPT-PATH is the URL path to fluxion.js.

**`render-to-string (component)`** - Call the RENDER generic function on COMPONENT and return the HTML string.

---

## Validation - server-side form validation

Package: `fluxion.validation`

### Class: `validation-result`

Container for validation errors from a set of rules.

Slots:

- **`errors`** - Hash table mapping field name strings to error message strings.

### Functions

**`add-error (result field message)`** - Add an error MESSAGE for FIELD to RESULT. Only the first error per field is kept.

**`clear-error-events (fields &key (selector-fn nil))`** - Generate SSE patch events to clear error messages for FIELDS.
FIELDS is a list of field name strings.
SELECTOR-FN works the same as in VALIDATION-ERROR-EVENTS.

**`confirmed (params confirm-field &optional message)`** - Validator: value must match the value of CONFIRM-FIELD in PARAMS.
Useful for password confirmation.

**`email (&optional message)`** - Validator: value must look like an email address.

**`errors-alist (result)`** - Return the errors as an alist of (field . message) pairs.

**`errors-plist (result)`** - Return the errors as a plist (:field message ...).

**`field-error (result field)`** - Return the error message for FIELD, or NIL if the field is valid.

**`integer-string (&optional message)`** - Validator: value must be a string that parses as an integer.

**`make-validation-result ()`** - Create an empty validation result.

**`matches-pattern (regex &optional message)`** - Validator: string must match REGEX (a CL-PPCRE pattern).
Returns the error message if the value does not match.

**`max-length (n &optional message)`** - Validator: string must be at most N characters.

**`min-length (n &optional message)`** - Validator: string must be at least N characters.

**`number-string (&optional message)`** - Validator: value must be a string that parses as a number.

**`one-of (choices &optional message)`** - Validator: value must be one of CHOICES (list of strings).

**`predicate (fn &optional message)`** - Validator: custom predicate. FN takes a value and returns T if valid.

**`required (&optional message)`** - Validator: field must be present and non-empty.

**`valid-p (result)`** - Return T if RESULT has no validation errors.

**`validate (params rules)`** - Validate PARAMS (an alist) against RULES.
RULES is a list of (field-name validator1 validator2 ...) lists.
FIELD-NAME is a string matching a key in PARAMS.
Each validator is a function returned by required, min-length, etc.

Returns a VALIDATION-RESULT. Use VALID-P to check if validation passed.

Example:
  (validate params
    (list (list "username" (required) (min-length 3))
          (list "email"    (required) (email))))

**`validation-error-events (result &key (selector-fn nil) (class field-error))`** - Generate SSE patch events to display validation errors in the DOM.
For each field with an error, patches an element with the error message.

SELECTOR-FN is an optional function (field-name) -> CSS selector.
Defaults to "#error-{field-name}".

CLASS is the CSS class added to the error element (default: "field-error").

Returns a list of SSE events suitable for returning from an action handler.

---

## Hooks - inter-module event communication with triggers, priorities, and switches

Package: `fluxion.hooks`

### Class: `hook-not-found`

Slots:

- **`name`**

### Class: `trigger-error`

Slots:

- **`hook`**
- **`trigger`**
- **`cause`**

### Functions

**`add-trigger (hook-name trigger-name &key (priority 0) handler)`** - Register a trigger on a hook.
HOOK-NAME is the hook to attach to.
TRIGGER-NAME is a unique identifier for this trigger.
PRIORITY controls execution order (lower runs first).
HANDLER is a function that receives the hook's arguments.

**`all-hooks ()`** - Return a list of all defined hook-def structs.

**`clear-all ()`** - Remove all hooks and triggers.

**`define-hook (name &key (description ) (args 'nil))`** - Define a named hook (extension point).
NAME is a keyword symbol identifying the hook.
DESCRIPTION documents what the hook does.
ARGS is a list of argument names for documentation.

**`disable-trigger (hook-name trigger-name)`** - Disable a trigger without removing it.

**`enable-trigger (hook-name trigger-name)`** - Enable a previously disabled trigger.

**`hook-defined-p (name)`** - Return T if a hook with NAME is defined.

**`hook-info (name)`** - Return the hook-def struct for NAME, or NIL.

**`remove-trigger (hook-name trigger-name)`** - Remove a trigger from a hook.

**`trigger (hook-name &rest args)`** - Fire a hook, running all enabled triggers in priority order.
Returns the result of the last trigger, or NIL if none ran.
Signals TRIGGER-ERROR if a handler fails.

**`trigger-collect (hook-name &rest args)`** - Fire a hook and collect results from all enabled triggers.
Returns a list of (trigger-name . result) pairs.

**`triggers-for (hook-name)`** - Return the list of trigger-def structs for a hook, sorted by priority.

**`undefine-hook (name)`** - Remove a hook definition and all its triggers.

---

## Log - structured logging with categories and levels

Package: `fluxion.log`

### Class: `file-log-backend`

Log backend that writes to a file with size-based rotation.

Slots:

- **`path`**
- **`max-size`**
- **`max-files`**
- **`lock`**
- **`stream`**

### Class: `log-backend`

Abstract base class for log backends.

### Class: `log-entry`

A structured log entry.

Slots:

- **`level`**
- **`category`**
- **`message`**
- **`timestamp`**
- **`data`**

### Class: `multi-log-backend`

Log backend that writes to multiple backends.

Slots:

- **`backends`**

### Class: `null-log-backend`

Log backend that discards all messages.

### Class: `stream-log-backend`

Log backend that writes formatted text to a stream.

Slots:

- **`stream`**
- **`lock`**

### Generic Functions

**`backend-write (backend entry)`** - Write a log entry to the backend.

### Functions

**`debug (format-string &rest args)`** - Log a message at DEBUG level.
The last keyword arguments :category and :data are extracted if present.

**`error (format-string &rest args)`** - Log a message at ERROR level.
The last keyword arguments :category and :data are extracted if present.

**`fatal (format-string &rest args)`** - Log a message at FATAL level.
The last keyword arguments :category and :data are extracted if present.

**`info (format-string &rest args)`** - Log a message at INFO level.
The last keyword arguments :category and :data are extracted if present.

**`level-value (level)`** - Return the numeric severity of LEVEL. Higher = more severe.

**`log (level message &key category data)`** - Log a message at LEVEL.
CATEGORY is an optional keyword for filtering.
DATA is a plist of structured key-value pairs.

**`make-file-log-backend (path &key (max-size (* 10 1024 1024)) (max-files 5))`** - Create a file log backend.
PATH is the log file path.
MAX-SIZE is the maximum file size before rotation (default 10MB).
MAX-FILES is the number of rotated files to keep (default 5).

**`make-multi-log-backend (&rest backends)`** - Create a multi backend that fans out to all given backends.

**`make-null-log-backend ()`** - Create a null log backend.

**`make-stream-log-backend (&key (stream *standard-output*))`** - Create a stream log backend.

**`set-category-level (category level)`** - Set the minimum log level for a specific CATEGORY.
Pass NIL as LEVEL to remove the override.

**`severe (format-string &rest args)`** - Log a message at SEVERE level.
The last keyword arguments :category and :data are extracted if present.

**`trace (format-string &rest args)`** - Log a message at TRACE level.
The last keyword arguments :category and :data are extracted if present.

**`warn (format-string &rest args)`** - Log a message at WARN level.
The last keyword arguments :category and :data are extracted if present.

### Variables

**`*backend*`** *(variable)* - The currently active log backend.

**`*category-levels*`** *(variable)* - Per-category minimum log levels. Overrides *level* for specific categories.

**`*level*`** *(variable)* - Minimum log level. Messages below this level are suppressed.

**`*timestamp-format*`** *(variable)* - Timestamp format specification.

**`+levels+`** *(variable)* - Log levels in ascending severity order.

### Other

**`entry-category`**

**`entry-data`**

**`entry-level`**

**`entry-message`**

**`entry-timestamp`**

---

## Config - application settings and environments

Package: `fluxion.config`

### Macros

**`define-section (section &body defaults)`** *(macro)* - Define a configuration section with default values.
SECTION is a keyword. DEFAULTS are (key value) pairs.

  (define-section :database
    (:host "localhost")
    (:port 5432))

### Functions

**`all-values ()`** - Return a plist of (section . alist) for all sections.

**`environment-config-path (base-dir &optional (env *environment*))`** - Return the config file path for ENV under BASE-DIR.
E.g. (environment-config-path "config/") => "config/development.lisp"

**`get (section key &optional default)`** - Get a configuration value. Falls back to section default, then DEFAULT.

**`load-file (path)`** - Load configuration from a Lisp file.
The file should contain s-expressions of the form:
  (:section-name (:key1 value1) (:key2 value2) ...)

**`reset (section key)`** - Reset a single key to its default value.

**`reset-all ()`** - Reset all sections to their defaults.

**`reset-section (section)`** - Reset all keys in SECTION to their defaults.

**`save ()`** - Save configuration to *config-path*. Signals an error if no path is set.

**`save-to (path)`** - Save the current configuration to PATH.

**`section-defaults (section)`** - Return the default alist for SECTION.

**`section-keys (section)`** - Return a list of key names for SECTION.

**`section-values (section)`** - Return the current values alist for SECTION.

**`sections ()`** - Return a list of all defined section names.

**`set (section key value)`** - Set a configuration value. Fires *on-change* if the value changes.

**`undefine-section (section)`** - Remove a configuration section and its values.

### Variables

**`*config-path*`** *(variable)* - Path to the current configuration file. NIL means no persistence.

**`*environment*`** *(variable)* - Current environment name. Used to resolve config file paths.

**`*on-change*`** *(variable)* - Hook function called after a value changes.
Receives (section key old-value new-value).

---

## API - endpoints and response formats

Package: `fluxion.api`

### Macros

**`define-api (router method pattern lambda-list &body body)`** *(macro)* - Define an API endpoint with a body.
LAMBDA-LIST is (params) or (params &key auth rate-limit).

Example:
  (define-api *router* :get "/api/users" (params)
    (list :users (fetch-all-users)))

  (define-api *router* :post "/api/users" (params &key auth)
    :auth t
    (let ((name (cdr (assoc :name params))))
      (create-user name)
      (list :created t :name name)))

### Functions

**`encode-json (data)`** - Encode DATA as a JSON string. DATA can be a plist, alist, hash table, or atom.

**`encode-sexp (data)`** - Encode DATA as a readable s-expression string.

**`endpoint (router method pattern handler &key guard name (auth nil auth-p) rate-limit)`** - Register an API endpoint on ROUTER.
METHOD is :get, :post, :put, :delete, or :any.
PATTERN is a URL path like "/api/users/:id".
HANDLER is a function (params) -> data, where params is an alist merging
  path parameters, query parameters, and JSON body fields.
  The return value is automatically serialized.
GUARD is an optional guard function (session) -> response-or-nil.
AUTH if T requires the session to be authenticated.
RATE-LIMIT is an optional rate limit name (for fluxion.rate integration).

**`error-response (message &key (status 400) (code nil))`** - Create a JSON error response.

**`json-response (data &key (status 200) (headers nil))`** - Create a JSON response from DATA.

**`not-found-response (&optional (message not found))`** - Create a 404 JSON response.

**`parse-query-params (query-string)`** - Parse a URL query string into an alist of (name . value) pairs.

**`request-accepts-json-p (env)`** - Return T if the request Accept header includes application/json.

**`request-content-type (env)`** - Return the Content-Type of the request.

**`request-json-body (env)`** - Parse the request body as JSON. Returns a decoded Lisp structure or NIL.

**`request-param (env name)`** - Get a query parameter by NAME from the Clack ENV.

**`sexp-response (data &key (status 200) (headers nil))`** - Create an s-expression response from DATA.

**`success-response (&optional data)`** - Create a success JSON response.

### Variables

**`*auth-failure-response*`** *(variable)* - Default response when authentication fails.

**`*default-format*`** *(variable)* - Default response format. :json or :sexp.

**`*require-auth*`** *(variable)* - When T, API endpoints require authentication by default.

---

## Client - Parenscript runtime compilation

Package: `fluxion.client`

### Functions

**`build-client (&key (output-path (system-relative-pathname fluxion static/fluxion.js)))`** - Compile the Fluxion Parenscript runtime and write it to OUTPUT-PATH.

**`client-js-string ()`** - Return the Fluxion browser runtime as a JavaScript string.

---

## Umbrella Package (fluxion / fx) - re-exports key symbols

Package: `fluxion`

This package re-exports symbols from other Fluxion packages for convenience. All symbols below are documented in full under their home package.

### From `fluxion.cells`

- `cell`
- `cell-changed-at`
- `cell-name`
- `cell-snapshot`
- `cell-value`
- `cell-verified-at`
- `cell-version`
- `computed-cell`
- `connect`
- `constraint-conflict`
- `constraint-nonconvergence`
- `current-graph`
- `disconnect`
- `dispose`
- `disposed-p`
- `effect`
- `fire-propagator`
- `graph`
- `graph-epoch`
- `graph-mismatch`
- `graph-of`
- `make-cell`
- `make-computed`
- `make-constraint`
- `make-constraint-network`
- `make-effect`
- `make-graph`
- `make-propagator`
- `make-resource-scope`
- `on-dispose`
- `propagator`
- `recompute`
- `remove-propagator`
- `resource-scope`
- `solve-constraints`
- `trace-dot`
- `trace-events`
- `trace-truncated-p`
- `unwatch`
- `watch`
- `with-cell-lock`
- `with-graph`
- `with-reactive-trace`
- `with-transaction`

### From `fluxion.components`

- `add-child`
- `clear-dirty`
- `collection-page`
- `collection-source`
- `component`
- `component-children`
- `component-connected`
- `component-id`
- `component-mounted`
- `component-parent`
- `component-root`
- `component-selector`
- `component-session`
- `component-unmounted`
- `defaction`
- `defcomponent`
- `find-child`
- `handle-action`
- `keyed-collection`
- `make-keyed-collection`
- `mark-dirty`
- `patch-component`
- `remove-child`
- `render`

### From `fluxion.events`

- `make-append-event`
- `make-patch-event`
- `make-prepend-event`
- `make-redirect-event`
- `make-remove-event`
- `make-script-event`
- `make-signal-event`

### From `fluxion.protocol`

- `format-sse-event`
- `write-sse-event`

### From `fluxion.render`

- `csrf-meta-tag`
- `fluxion-script-tag`
- `render-page`
- `render-to-string`

### From `fluxion.server`

- `*current-session*`
- `add-middleware`
- `add-route`
- `app-handler`
- `app-session-lock`
- `app-sessions`
- `authenticate`
- `authenticated-p`
- `clear-middleware`
- `defroute`
- `dispatch-route`
- `find-component`
- `fluxion-app`
- `has-role-p`
- `logout`
- `make-cors-middleware`
- `make-fluxion-app`
- `make-rate-limiter`
- `make-request-logger`
- `make-router`
- `patch`
- `push-component-patch`
- `push-event`
- `push-events`
- `register-action`
- `register-component`
- `register-component-factory`
- `remove-middleware`
- `require-auth`
- `require-role`
- `router`
- `router-handler`
- `send-event`
- `session`
- `session-component`
- `session-csrf-token`
- `session-graph`
- `session-user`
- `session-user-roles`
- `start`
- `stop`

### From `fluxion.validation`

- `clear-error-events`
- `errors-alist`
- `field-error`
- `valid-p`
- `validate`
- `validation-error-events`

---

## Database - backend protocol, connection management, collection CRUD, query DSL

Package: `fluxion.db`

### Class: `backend`

Abstract base class for database backends.
Every backend (SQLite, PostgreSQL, etc.) subclasses this and implements
the required generic functions.

Slots:

- **`subscriptions`**
- **`subscription-lock`**

### Class: `collection-already-exists`

### Class: `collection-error`

Slots:

- **`name`**

### Class: `connection-already-open`

### Class: `connection-failed`

### Class: `database-error`

Slots:

- **`message`**

### Class: `invalid-collection`

### Class: `invalid-field`

Slots:

- **`name`**

### Generic Functions

**`%alter (backend name structure)`** - Alter collection NAME to match STRUCTURE.
Adds missing columns. Does not remove or rename existing columns.

**`%collection-exists-p (backend name)`** - Return T if collection NAME exists.

**`%collection-structure (backend name)`** - Return the structure of collection NAME as a list
of (field-name field-type) pairs.

**`%collections (backend)`** - Return a list of collection name strings.

**`%count (backend collection query)`** - Count records in COLLECTION matching QUERY.

**`%create (backend name structure &key if-exists)`** - Create a collection NAME with STRUCTURE.
STRUCTURE is a list of (field-name field-type) pairs.
IF-EXISTS is :error (default) or :ignore.

**`%drop (backend name)`** - Drop (delete) collection NAME.

**`%empty (backend name)`** - Remove all records from collection NAME.

**`%ensure-index (backend collection index-name fields &key unique method)`** - Create an index on COLLECTION named INDEX-NAME covering FIELDS if it does
not already exist. UNIQUE, if T, creates a unique index. METHOD is a
backend-specific index type string (e.g. "GIN" for PostgreSQL full-text
search). Implementations must be idempotent.

**`%execute-transaction (backend thunk)`** - Execute THUNK within a database transaction.
Commits on normal return, rolls back on error.

**`%insert (backend collection data)`** - Insert DATA (an alist of field-value pairs) into COLLECTION.
Returns the new record's ID.

**`%iterate (backend collection query function &key fields skip amount sort unique)`** - Call FUNCTION once per record from COLLECTION matching QUERY.
FUNCTION receives an alist for each record.

**`%remove (backend collection query &key skip amount sort)`** - Remove records from COLLECTION matching QUERY.

**`%select (backend collection query &key fields skip amount sort unique)`** - Select records from COLLECTION matching QUERY.
Returns a list of alists. Each alist has string keys.
FIELDS: list of field names to return, or NIL for all.
SKIP: number of records to skip.
AMOUNT: max records to return.
SORT: list of (field . :asc/:desc) pairs.
UNIQUE: if T, return only distinct records.

**`%select-query (backend sql params)`** - Execute a parameterised SQL SELECT string SQL with PARAMS and return
a list of string-keyed alists, one per row.  Use only when the query DSL
cannot express the required predicate (e.g. full-text search operators).
PARAMS is a list of values bound to positional placeholders ($1, $2, ...).

**`%update (backend collection query data &key skip amount sort)`** - Update records in COLLECTION matching QUERY with DATA.
DATA is an alist of field-value pairs to set.

**`%update-expr (backend collection query data)`** - Update COLLECTION records matching QUERY using DATA, where each element
of DATA is (field-name . value).  Value may be a literal or a cons
(:expr "sql-expression") to embed a raw SQL fragment in the SET clause.
Only literal values are passed as query parameters; :expr values are
inlined verbatim.  Use with care: :expr strings must be trusted content.

**`collection-error-name (condition)`**

**`connect (backend &key)`** - Open a database connection using BACKEND.
Sets *backend* to the connected backend instance. Returns the backend.
Keyword arguments are backend-specific (e.g. :database, :host, :port).

**`connected-p (backend)`** - Return T if BACKEND has an active connection.

**`database-error-message (condition)`**

**`disconnect (backend)`** - Close the database connection for BACKEND.
Clears *backend* if it points to this backend.

**`invalid-field-name (condition)`**

### Macros

**`query (expr)`** *(macro)* - Compile a query DSL expression into (sql-string . parameter-list).
Field names (second element in comparisons) are always treated as symbols.
Value positions are evaluated at runtime, so variables work.

Usage:
  (db:query :all)
  (db:query (:= name "Alice"))
  (db:query (:= _id some-variable))
  (db:query (:and (:= role "admin") (:> age 21)))

**`with-connection ((backend &rest connect-args) &body body)`** *(macro)* - Execute BODY with BACKEND connected. Disconnects on exit.

**`with-transaction (nil &body body)`** *(macro)* - Execute BODY within a database transaction.
Commits on normal return, rolls back on error.

### Functions

**`after-commit (function)`** - Queue a zero-argument function inside DB:WITH-TRANSACTION.
Callbacks run in registration order after a successful commit, outside
the backend lock. Errors propagate after commit; delivery is not durable.

**`alter (name structure)`** - Alter collection NAME to match STRUCTURE.
Adds missing columns. Does not remove existing columns.

**`collection-exists-p (name)`** - Return T if collection NAME exists.

**`collection-structure (name)`** - Return the structure of collection NAME as a list of (field-name field-type) pairs.

**`collections ()`** - Return a list of collection name strings.

**`compile-query (expr)`** - Compile a query expression at runtime.
Same as the query macro but accepts a runtime value.

**`count (collection query)`** - Count records in COLLECTION matching QUERY.
Example: (db:count "users" (db:query :all))

**`create (name structure &key (if-exists error))`** - Create a collection NAME with STRUCTURE.
STRUCTURE is a list of (field-name field-type) pairs, e.g.:
  ((title :text) (count :integer) (active :boolean))
An _id :integer primary key is added automatically.
IF-EXISTS may be :error (default) or :ignore.

**`current-backend ()`** - Return the currently active database backend, signalling an error if none.

**`delete-by-id (collection id)`** - Delete a single record by primary key (_id).
Example: (db:delete-by-id "tracks" 7)

**`drop (name)`** - Drop (delete) collection NAME and all its data.

**`empty (name)`** - Remove all records from collection NAME.

**`ensure-id (value)`** - Coerce VALUE to a database ID (positive integer).
Accepts integers and strings containing integers.

**`ensure-index (collection index-name fields &key unique method)`** - Create an index on COLLECTION named INDEX-NAME covering FIELDS if it does not exist.
FIELDS is a list of field name symbols or strings.
UNIQUE, if T, creates a UNIQUE index.
METHOD is a backend-specific type string (e.g. "GIN" for PostgreSQL).
Safe to call on every restart; existing indexes are left untouched.

**`exists-p (collection query)`** - Return T if at least one record in COLLECTION matches QUERY.
Example: (db:exists-p "users" (db:query (:= email "a@b.com")))

**`find-by-id (collection id &key fields)`** - Find a single record by primary key (_id).
Returns an alist or NIL if not found.
Example: (db:find-by-id "users" 42)

**`insert (collection data)`** - Insert DATA (an alist) into COLLECTION. Returns the new record's ID.
Example: (db:insert "users" '(("name" . "Alice") ("role" . "admin")))

**`invalidate-queries (&rest keys)`** - Refresh projections of the current backend matching any collection string or
attribute symbol. No keys means all. Inside WITH-TRANSACTION wait for commit;
otherwise call only after the external writer has committed.

**`iterate (collection query function &key fields skip amount sort unique)`** - Call FUNCTION once per matching record (as alist) from COLLECTION.
Example: (db:iterate "users" (db:query :all) #'print)

**`remove (collection query &key skip amount sort)`** - Remove records from COLLECTION matching QUERY.
Example: (db:remove "users" (db:query (:= name "test")))

**`select (collection query &key fields skip amount sort unique)`** - Select records from COLLECTION matching QUERY.
Returns a list of alists.
Example: (db:select "users" (db:query (:= name "Alice")))

**`select-one (collection query &key fields)`** - Select a single record from COLLECTION matching QUERY, or NIL.

**`select-query (sql &optional params)`** - Execute a parameterised SQL SELECT string SQL with optional PARAMS list.
Returns a list of string-keyed alists, one per row.
Use only when the query DSL cannot express the required predicate.

**`update (collection query data &key skip amount sort)`** - Update records in COLLECTION matching QUERY with DATA (alist).
Example: (db:update "users" (db:query (:= _id 1)) '(("role" . "admin")))

**`update-expr (collection query data)`** - Update COLLECTION records matching QUERY using DATA.
Each element of DATA is (field-name . value).
Use (:expr "sql") as the value to inline a SQL expression verbatim.
Example: (db:update-expr "posts" q '(("search_vector" . (:expr "to_tsvector('english', \"body\")"))))

### Variables

**`*backend*`** *(variable)* - The currently active database backend instance.

### Other

**`backend-connected-p`**

**`backend-name`**

**`field-type`**

**`id`**

---

## Query DSL - s-expression query compiler, SQL generation helpers

Package: `fluxion.db.query`

### Macros

**`query (expr)`** *(macro)* - Compile a query DSL expression at macro-expansion time when possible.
Returns a (sql-string . parameter-list) cons at runtime.

Usage:
  (db:query :all)
  (db:query (:= 'name "Alice"))
  (db:query (:and (:= 'role "admin") (:> 'age 21)))

### Functions

**`compile-alter-table (name new-columns)`** - Generate ALTER TABLE statements to add NEW-COLUMNS to NAME.
Returns a list of SQL strings.

**`compile-create-table (name structure)`** - Generate a CREATE TABLE SQL string for NAME with STRUCTURE.
STRUCTURE is a list of (field-name field-type) pairs.
An _id INTEGER PRIMARY KEY AUTOINCREMENT column is prepended.
Returns the SQL string (no parameters needed).

**`compile-delete (table query-compiled)`** - Generate a DELETE statement for TABLE.
QUERY-COMPILED is (where-sql . params) from compile-query.
Returns (sql-string . parameter-list).

**`compile-fields (fields)`** - Compile a field list to a SQL column list string.
NIL means all columns (*).

**`compile-insert (table data)`** - Generate an INSERT statement for TABLE with DATA (alist).
Returns (sql-string . parameter-list).

**`compile-query (expr)`** - Compile a query expression into (sql-string . reversed-parameter-list).
Example:
  (compile-query '(:and (:= name "Alice") (:> age 21)))
  => ("(\"name\" = ? AND \"age\" > ?)" "Alice" 21)

**`compile-select (table query-compiled &key fields sort skip amount unique)`** - Generate a SELECT statement for TABLE.
QUERY-COMPILED is (where-sql . params) from compile-query.
Returns (sql-string . parameter-list).

**`compile-sort (sort)`** - Compile a sort specification to a SQL ORDER BY clause.
SORT is a list of (field . :asc/:desc) pairs.
Returns a string like: ORDER BY "name" ASC, "age" DESC
or NIL if sort is empty.

**`compile-update (table query-compiled data)`** - Generate an UPDATE statement for TABLE.
QUERY-COMPILED is (where-sql . params) from compile-query.
DATA is an alist of fields to set.
Returns (sql-string . parameter-list).

**`field-name-sql (field)`** - Convert a field name (symbol or string) to a SQL column name string.
Symbols are lowercased and hyphens become underscores.
Strings are used verbatim (for literal column names with hyphens).

**`field-type-sql (type)`** - Convert a portable field type keyword to SQL type string.

**`quote-identifier (name)`** - Quote a SQL identifier (table or column name) with double quotes.
Handles qualified names like users._id by quoting each part separately.

---

## Data Model - record objects with field access, model-level CRUD

Package: `fluxion.db.model`

### Class: `data-model`

A database record as a first-class object.
Provides field-level access without SQL.

Slots:

- **`collection`** - The collection (table) this model belongs to.
- **`id`** - The record's database ID, or NIL if not yet persisted.
- **`fields`** - Hash table of field-name -> value.

### Generic Functions

**`model-collection (object)`**

**`model-field-table (object)`**

**`model-id (object)`**

### Functions

**`alist-to-model (collection alist)`** - Create a data model for COLLECTION from ALIST.
If ALIST contains an "_id" key, it is set as the model ID.

**`delete-model (model)`** - Delete MODEL from the database.

**`get-all (collection query &key fields skip amount sort unique)`** - Select records from COLLECTION matching QUERY, returning data models.

**`get-one (collection query &key fields)`** - Select a single record from COLLECTION matching QUERY, returning a data model or NIL.

**`hull (collection)`** - Create an empty, unsaved data model for COLLECTION.
This is a blank record ready to have fields set on it.

**`hull-p (model)`** - Return T if MODEL is an empty hull (no ID and no fields set).

**`insert-model (model)`** - Insert MODEL into the database. Sets MODEL's ID from the returned value.
Returns MODEL.

**`model-field (model field)`** - Get the value of FIELD (string) from MODEL.

**`model-fields (model)`** - Return a list of field name strings for MODEL.

**`model-new-p (model)`** - Return T if MODEL has not yet been persisted (no ID).

**`model-to-alist (model)`** - Convert MODEL's fields to an alist of (field-name . value) pairs.
Includes _id if set.

**`save (model)`** - Save MODEL to the database.
If the model is new (no ID), inserts it.
If the model has an ID, updates the existing record.

---

## Reactive queries - commit-driven Lattice projections

Package: `fluxion.db.reactive`

### Class: `projection-refresh-error`

A committed invalidation failed to refresh a projection. Do not replay the write.

Slots:

- **`cause`**

### Class: `reactive-query`

A disposable, database-backed cell. Read it with CELL-VALUE.

Slots:

- **`backend`**
- **`keys`**
- **`reader`**
- **`owner`**
- **`cleanup`**
- **`ready`**
- **`generation`**
- **`versioned`**
- **`revision`**

### Generic Functions

**`refresh-error-cause (condition)`**

### Functions

**`make-reactive-query (reader &key (backend (current-backend)) (depends-on t) owner name (test #'equal) versioned)`** - Read READER now and after matching commits. Return a disposable Lattice cell
in the selected graph. DEPENDS-ON is T for all writes, or a nonempty list of
collection strings or attribute symbols. With VERSIONED, READER must return
a strictly increasing nonnegative revision as its second value for each new
database snapshot. OWNER may be a resource scope.

**`refresh-query (query)`** - Synchronously reread one live projection outside a transaction, e.g. on reconnect.

---

## Kairos - native temporal reads and transaction integration

Package: `fluxion.db.kairos`

### Class: `kairos-backend`

One Kairos connection, shared by request threads through WITH-KAIROS.

Slots:

- **`path`**
- **`schema`**
- **`lock`**
- **`peer`**
- **`transactor`**
- **`rules`**

### Macros

**`with-kairos ((backend) &body body)`** *(macro)* - Bind BACKEND for a short block of native Kairos reads on this thread.
Use DB:WITH-TRANSACTION separately for writes and after-commit publication.

### Functions

**`make-kairos-backend (path &key schema)`** - Use :MEMORY or a dedicated WAL path. Supply the same schema when reopening.

---

## Relational Extension - joins between collections, raw SQL queries

Package: `fluxion.rdb`

### Generic Functions

**`%join (backend type left-collection right-collection &key on query fields sort skip amount)`** - Execute a JOIN between LEFT-COLLECTION and RIGHT-COLLECTION.
TYPE is one of :inner, :left, :right, or :cross.
ON is a join condition as a query DSL expression using qualified field names.
QUERY is an optional WHERE filter (compiled query cons).
FIELDS is an optional list of qualified field names to return.
SORT, SKIP, AMOUNT work as in db:select.
Returns a list of alists.

**`%sql-execute (backend sql params)`** - Execute raw SQL that does not return rows (INSERT, UPDATE, DELETE, DDL).
PARAMS is a list of parameter values for ? placeholders.
Returns the backend-specific result (typically row count or NIL).

**`%sql-query (backend sql params)`** - Execute raw SQL that returns rows. PARAMS is a list of parameter values
for ? placeholders. Returns a list of alists with string keys.

### Macros

**`join (type left-collection right-collection &key on query fields sort skip amount)`** *(macro)* - Execute a JOIN between two collections and return matching records.
TYPE is :inner, :left, :right, or :cross.
ON is the join condition as a query DSL expression with qualified field names.
QUERY is an optional WHERE filter (from db:query).
FIELDS is an optional list of qualified field symbols to select.
SORT, SKIP, AMOUNT control ordering and pagination.

Example:
  (rdb:join :inner "users" "orders"
    :on (:= users._id orders.user_id)
    :query (db:query (:> orders.total 100))
    :fields '(users.name orders.total)
    :sort '((orders.total . :desc)))

### Functions

**`sql (sql &rest params)`** - Execute raw SQL that returns rows. Use ? placeholders for parameters.
Returns a list of alists with string keys.

This is an escape hatch for queries that the DSL cannot express.
Prefer the structured API (db:select, rdb:join) when possible.

Example:
  (rdb:sql "SELECT u.name, COUNT(o._id) AS order_count
             FROM users u JOIN orders o ON u._id = o.user_id
             GROUP BY u.name HAVING COUNT(o._id) > ?" 5)

**`sql-execute (sql &rest params)`** - Execute raw SQL that does not return rows (DDL, INSERT, UPDATE, DELETE).
Use ? placeholders for parameters.

Example:
  (rdb:sql-execute "CREATE INDEX idx_users_name ON users (name)")

---

## Durable application events - SQL outbox and leased delivery

Package: `fluxion.outbox`

### Class: `event-key-conflict`

An event key was reused with a different topic or payload.

### Functions

**`deliver-next (stream handler &key (lease-seconds 60) (retry-seconds 5))`** - Claim one committed event outside a transaction. Call HANDLER with key,
topic, payload and attempt number, outside the database lock. Normal return
acknowledges the event. Errors reschedule it and propagate. A process exit
leaves it eligible after the lease. Deduplicate by (stream, key) at the sink.
Return :DELIVERED, :SUPERSEDED or NIL when nothing is ready.

**`enqueue (stream key topic payload)`** - Record a text event in the current DB:WITH-TRANSACTION. Return its stream
position and true if new. An identical retry returns the original position
and NIL, even after delivery. Different content signals EVENT-KEY-CONFLICT.

**`install ()`** - Create the outbox tables and pending index on SQLite 3.35+ or PostgreSQL.
Run at installation or startup outside a transaction. Existing events survive.

**`pending-count (stream)`** - Count all unacknowledged events in STREAM, including retries and active leases.

---

## Session Persistence - database-backed session store

Package: `fluxion.session.db`

### Class: `db-session-store`

Session store backed by a fluxion.db database.
Persists session metadata to a database table. Components and event
queues are not persisted (they are recreated at runtime).

Slots:

- **`backend`** - The fluxion.db backend used for session storage.
- **`collection`** - Name of the DB collection (table) for sessions.

### Generic Functions

**`session-store-backend (object)`**

**`session-store-collection (object)`**

### Functions

**`make-db-session-store (backend &key (collection fluxion_sessions))`** - Create a database-backed session store.
BACKEND is a connected fluxion.db backend instance.

**`persist-session (app session)`** - Write a single session to the app's session store.

**`restore-sessions (app)`** - Load persisted sessions into the app's in-memory session table.
Call once after registering factories, before accepting requests.
Per-session components are recreated from factories.

---

## User System - accounts, extensible fields, hierarchical permissions

Package: `fluxion.user`

### Class: `permission-denied`

Slots:

- **`username`**
- **`permission`**

### Class: `user-already-exists`

Slots:

- **`username`**

### Class: `user-error`

Slots:

- **`message`**

### Class: `user-not-found`

Slots:

- **`username`**

### Functions

**`add-default-permissions (&rest permissions)`** - Add PERMISSIONS to the default set granted to new users.

**`check (username permission)`** - Check if USERNAME has PERMISSION (or a parent of it).
Hierarchical: "admin.users.edit" implies "admin.users" and "admin".
Returns T if granted, NIL otherwise.

**`create (username &key password fields)`** - Create a new user with USERNAME and optional PASSWORD and FIELDS.
PASSWORD is hashed before storage. FIELDS is an alist of string key-value pairs.
Returns the user's database ID.
Signals USER-ALREADY-EXISTS if the username is taken.

**`field (username field-name)`** - Return the value of FIELD-NAME for USERNAME, or NIL if not set.

**`fields (username)`** - Return all extensible fields for USERNAME as an alist.
Signals USER-NOT-FOUND if the user does not exist.

**`get (username)`** - Get a user record as an alist by USERNAME.
Returns an alist with "_id", "username", "password_hash" keys, or NIL.

**`grant (username permission)`** - Grant PERMISSION to USERNAME. Idempotent.

**`hash-password (password)`** - Hash PASSWORD using PBKDF2-SHA256. Returns a string encoding
the salt and derived key in hex, separated by a colon.

**`list-users ()`** - Return a list of all user records (alists).

**`permissions (username)`** - Return a list of all permission strings granted to USERNAME.

**`remove (username)`** - Remove a user and all associated fields and permissions.
Signals USER-NOT-FOUND if the user does not exist.

**`remove-field (username field-name)`** - Remove FIELD-NAME from USERNAME's extensible fields.

**`revoke (username permission)`** - Revoke PERMISSION from USERNAME. Idempotent.

**`set-field (username field-name value)`** - Set FIELD-NAME to VALUE for USERNAME.
Creates the field if it does not exist, updates if it does.

**`setup ()`** - Create the user, fields, and permissions tables if they do not exist.
Idempotent: safe to call multiple times.

**`user-id (user-or-username)`** - Return the database ID of a user. Accepts a user alist or username string.

**`user-password-hash (user-alist)`** - Return the password hash from a user alist.

**`user-username (user-alist)`** - Return the username from a user alist.

**`user= (a b)`** - Return T if two user references identify the same user.
Accepts user alists or username strings.

**`verify-password (password hash-string)`** - Verify PASSWORD against a stored HASH-STRING (salt:key in hex).
Returns T if the password matches.

### Variables

**`*default-permissions*`** *(variable)* - List of permission strings automatically granted to new users.
Set before calling user:create to apply defaults.

---

## Authentication - login/logout, session-to-user binding, hooks

Package: `fluxion.auth`

### Class: `authentication-failed`

Slots:

- **`username`**

### Class: `not-authenticated`

### Functions

**`current ()`** - Return the user alist for the current session, or NIL if not authenticated.

**`current-user-id ()`** - Return the database ID of the current user, or NIL.

**`login (username password)`** - Authenticate USERNAME with PASSWORD and bind to the current session.
Returns the user alist on success.
Signals AUTHENTICATION-FAILED if credentials are invalid.
Requires *current-session* to be bound (i.e. called within a request).

**`logout ()`** - Unbind the current user from the session.
Clears user data, roles, and regenerates CSRF token.
Returns T if a user was logged out, NIL if no user was bound.

**`require-authenticated ()`** - Signal NOT-AUTHENTICATED if no user is bound to the current session.
Use at the start of handlers that require login.

### Variables

**`*login-timeout*`** *(variable)* - Optional override for session TTL after login (in seconds).
When set, the session expiry is adjusted after successful login.
NIL means use the default session TTL.

**`*on-login*`** *(variable)* - Function called after successful login with (user-alist session).
Use for audit logging, analytics, etc.

**`*on-logout*`** *(variable)* - Function called after logout with (username session).
Use for cleanup, audit logging, etc.

---

## Ban System - IP-based access control with database persistence

Package: `fluxion.ban`

### Functions

**`banned-p (ip)`** - Return T if IP is currently banned, NIL otherwise.
Expired bans are treated as not banned (and cleaned up).

**`clear-expired ()`** - Remove all expired bans from the database.
Returns the number of bans removed.

**`jail (ip &key (duration nil) (reason ))`** - Ban an IP address.
DURATION is optional seconds until expiry (NIL = permanent).
REASON is an optional description.
If the IP is already banned, the ban is updated.

**`jail-time (ip)`** - Return seconds remaining on the ban for IP, or NIL if not banned.
Returns :permanent for permanent bans.

**`list-bans ()`** - Return a list of all active ban records (alists).
Expired bans are excluded.

**`make-ban-middleware (&key (response-code 403) (response-body forbidden))`** - Return a Clack middleware that rejects requests from banned IPs.
RESPONSE-CODE: HTTP status for banned requests (default 403).
RESPONSE-BODY: response body string.

**`release (ip)`** - Remove the ban on IP. Idempotent (no error if not banned).

**`setup ()`** - Create the bans table if it does not exist. Idempotent.

---

## Rate Limiting - named per-resource limits with per-client tracking

Package: `fluxion.rate`

### Class: `rate-limit-exceeded`

Slots:

- **`limit-name`**
- **`retry-after`**

### Macros

**`with-limitation ((name env) &body body)`** *(macro)* - Execute BODY if the named rate limit allows the request.
If the limit is exceeded:
  - Calls the on-exceeded handler if defined (uses its return value if non-nil)
  - Otherwise returns a 429 Too Many Requests response
ENV is the Clack request environment.

### Functions

**`check-limit (name env)`** - Check if the named rate limit allows this request.
Returns (values allowed-p remaining retry-after).
ALLOWED-P is T if the request is within limits.
REMAINING is the number of requests left in the current window.
RETRY-AFTER is seconds until the window resets (only meaningful when denied).

**`client-ip (env)`** - Extract client IP from a Clack environment.

**`client-session (env)`** - Extract session ID from a Clack environment (via cookie).

**`client-user (env)`** - Extract authenticated user identifier from the current session.
Falls back to IP if no user is bound.

**`define-limit (name &key (window 60) (max-requests 10) (key-fn nil) (on-exceeded nil))`** - Define or redefine a named rate limit.
NAME: keyword identifier.
WINDOW: time window in seconds (default 60).
MAX-REQUESTS: maximum requests per window (default 10).
KEY-FN: function (env) returning a string key for per-client tracking.
         NIL means use client IP.
ON-EXCEEDED: optional function (env) called when limit is hit.
             If it returns a response list, that response is used.

**`find-limit (name)`** - Look up a rate limit by name. Returns the rate-limit struct or NIL.

**`left (name env)`** - Return the number of requests remaining for the named limit.
Does not consume a request.

**`remove-limit (name)`** - Remove a named rate limit.

**`reset-limit (name)`** - Clear all tracking data for a named limit. Useful for testing.

### Variables

**`*limits*`** *(variable)* - Registry of named rate limits, keyed by keyword.

---

## Cache - in-memory and persistent caching with TTL expiry

Package: `fluxion.cache`

### Class: `cache-backend`

Abstract base class for cache backends.

### Class: `db-cache-backend`

Database-backed cache using fluxion.db.

Slots:

- **`table-name`**

### Class: `memory-cache-backend`

In-memory cache backend using a hash table.

Slots:

- **`store`**
- **`lock`**

### Generic Functions

**`cache-clear (backend)`** - Remove all cache entries.

**`cache-exists-p (backend name &optional variant)`** - Return T if a non-expired entry exists for NAME and optional VARIANT.

**`cache-get (backend name &optional variant)`** - Retrieve a cached entry for NAME and optional VARIANT.
Returns the cache-entry struct or NIL.

**`cache-put (backend name value &key variant ttl)`** - Store VALUE under NAME with optional VARIANT and TTL (seconds).

**`cache-remove (backend name &optional variant)`** - Remove the cache entry for NAME and optional VARIANT.

### Macros

**`with-cache ((name &optional ttl variant) &body body)`** *(macro)* - Execute BODY and cache the result under NAME.
If a valid cached value exists, return it without executing BODY.
TTL is the time-to-live in seconds (NIL = no expiry).
VARIANT allows multiple cached values under the same NAME.

### Functions

**`clear ()`** - Remove all cache entries.

**`exists-p (name &optional variant)`** - Return T if a non-expired cache entry exists for NAME.

**`gc-expired ()`** - Remove all expired cache entries. Returns count removed.

**`get (name &optional variant)`** - Retrieve the cached value for NAME (and optional VARIANT).
Returns the value and T as second value if found, or NIL NIL if not cached.

**`make-db-cache-backend (&key (table-name fluxion_cache))`** - Create a database-backed cache backend.

**`make-memory-cache-backend ()`** - Create a new in-memory cache backend.

**`put (name value &key variant ttl)`** - Store VALUE under NAME with optional VARIANT and TTL (seconds).
Returns VALUE.

**`remove (name &optional variant)`** - Remove the cached entry for NAME (and optional VARIANT).

**`renew (name &optional variant)`** - Invalidate the cached entry for NAME (and optional VARIANT).
Alias for REMOVE.

**`setup (&optional (backend *backend*))`** - Create the cache table if it does not exist. Idempotent.

### Variables

**`*backend*`** *(variable)* - The currently active cache backend.

---

## Mail - email sending with templates and SMTP support

Package: `fluxion.mail`

### Class: `log-mail-backend`

Mail backend that logs messages to a stream. Useful for development and testing.

Slots:

- **`stream`**
- **`messages`**

### Class: `mail-backend`

Abstract base class for mail backends.

### Class: `null-mail-backend`

Mail backend that silently discards all messages.

### Class: `sendmail-mail-backend`

Mail backend using the sendmail command-line tool.

Slots:

- **`command`**

### Class: `smtp-mail-backend`

SMTP mail backend. Requires cl-smtp to be loaded.

Slots:

- **`host`**
- **`port`**
- **`ssl`**
- **`username`**
- **`password`**

### Generic Functions

**`backend-log (object)`**

**`backend-send (backend to subject body &key from html-p headers)`** - Send an email via BACKEND.
TO is a string (single recipient) or list of strings.
SUBJECT is the email subject.
BODY is the email body text.
FROM is the sender address (defaults to *from*).
HTML-P if true, the body is HTML.
HEADERS is an alist of additional headers.

### Functions

**`make-log-mail-backend (&key (stream *standard-output*))`** - Create a logging mail backend.

**`make-null-mail-backend ()`** - Create a null mail backend that discards all messages.

**`make-sendmail-mail-backend (&key (command /usr/sbin/sendmail))`** - Create a sendmail mail backend.

**`make-smtp-mail-backend (&key (host localhost) (port 25) ssl username password)`** - Create an SMTP mail backend.

**`send (to subject body &key from html-p headers)`** - Send an email.
TO is a string or list of strings (recipients).
SUBJECT is the email subject line.
BODY is the email body.
FROM overrides the default *from* address.
HTML-P if true, the body is HTML content.
HEADERS is an alist of additional email headers.

### Variables

**`*backend*`** *(variable)* - The currently active mail backend. Defaults to log backend.

**`*from*`** *(variable)* - Default sender address for outgoing mail.

**`*on-send*`** *(variable)* - Hook function called before sending. Receives (to subject body &key from html-p headers).
Return NIL to abort the send.

---

## Profile - request profiling and performance measurement

Package: `fluxion.profile`

### Functions

**`all-fields (username)`** - Return an alist of all profile field values for USERNAME.
Keys are field names (without the profile. prefix).

**`avatar-url (username &key (size *default-avatar-size*) (default identicon))`** - Return a Gravatar URL for USERNAME.
Uses the user's email field if available, otherwise hashes the username.
SIZE is the image size in pixels. DEFAULT is the fallback image type.

**`define-field (name &key (type text) (visibility public) label validator)`** - Define a profile field that users can populate.
TYPE is one of :text, :url, :date, :boolean, :integer.
VISIBILITY is :public or :private.
LABEL is a human-readable name (defaults to NAME).
VALIDATOR is an optional function that receives a value and returns T if valid.

**`define-panel (name &key (label name) (order 0) renderer)`** - Register a profile panel.
NAME is a unique string identifier.
LABEL is the human-readable title.
ORDER controls display ordering (lower first).
RENDERER is a function (username) -> HTML string.

**`defined-fields ()`** - Return a list of all defined field definitions.

**`display-name (username)`** - Return the display name for USERNAME.
Falls back to the username itself if no display name is set.

**`field-definition (name)`** - Return the field-def for NAME, or NIL.

**`get (username field-name)`** - Get the value of a profile field for USERNAME.

**`panel-definition (name)`** - Return the panel-def for NAME, or NIL.

**`panels ()`** - Return all registered panel definitions, sorted by order.

**`public-fields (username)`** - Return an alist of public profile fields for USERNAME.
Only includes fields that have a definition with :public visibility.

**`remove (username field-name)`** - Remove a profile field value for USERNAME.

**`set (username field-name value)`** - Set a profile field for USERNAME. Validates if a validator is defined.

**`set-display-name (username name)`** - Set the display name for USERNAME.

**`undefine-field (name)`** - Remove a profile field definition.

**`undefine-panel (name)`** - Remove a profile panel definition.

### Variables

**`*default-avatar-size*`** *(variable)* - Default avatar size in pixels.

---

## Migrate - database schema migrations with version tracking

Package: `fluxion.migrate`

### Macros

**`define-migration (module version &key up down (description ))`** *(macro)* - Define a migration for MODULE at VERSION.
UP is a function to apply the migration.
DOWN is an optional function to reverse it.

### Functions

**`clear-migrations (&optional module)`** - Clear registered migrations. If MODULE is given, clear only that module.

**`current-version (module)`** - Return the highest applied migration version for MODULE, or 0.

**`history (module)`** - Return the migration history for MODULE as an alist of rows.

**`migrate (module &key (to nil))`** - Run all pending migrations for MODULE in version order.
If TO is specified, only run up to and including that version.
Returns the number of migrations applied.

**`migrations-for (module)`** - Return the list of registered migrations for MODULE, sorted by version.

**`pending (module)`** - Return a list of migration structs that have not yet been applied.

**`rollback (module &key (steps 1))`** - Roll back the last STEPS applied migrations for MODULE.
Returns the number of migrations rolled back.

**`rollback-to (module target-version)`** - Roll back all migrations for MODULE above TARGET-VERSION.
Returns the number of migrations rolled back.

**`setup ()`** - Create the migrations tracking table. Idempotent.

---

## Client Runtime (JavaScript)

Package: `fluxion.js` (served at `/static/fluxion.js`)

These functions are available globally in the browser after loading the Fluxion client runtime.

### Functions

**`fluxionOnNavigate(callback)`** - Register a CALLBACK to be invoked after SPA content navigation.

**`fluxionNavigated(container)`** - Notify Fluxion that SPA navigation has occurred on CONTAINER.

**`fluxionGetCsrfToken()`** - Read the CSRF token from the meta tag in the page head.

**`fluxionGetSignal(name)`**

**`fluxionSetSignal(name value)`**

**`fluxionGetAllSignals()`**

**`fluxionPost(url &optional body callback)`** - Send a POST request to URL with optional JSON BODY.

**`fluxionCollectParams(el)`** - Collect data-param-* attributes from EL into an object.

**`fluxionMergeBody(el)`** - Build the POST body: signals merged with element data-param-* attributes.

**`fluxionBindActions(&optional root)`** - Scan for data-on-* attributes and bind event listeners.

### Data Attributes

- **`data-on-click`** - URL to POST when element is clicked
- **`data-on-submit`** - URL to POST when form is submitted
- **`data-on-change`** - URL to POST when input value changes
- **`data-on-input`** - URL to POST on each input keystroke
- **`data-on-keydown`** - URL to POST on keydown (filters by data-key)
- **`data-param-*`** - Parameters collected and sent with the POST body
- **`data-bind`** - Two-way signal binding for input elements
- **`data-text`** - One-way text binding from signal to element content
- **`data-confirm`** - Confirmation prompt before executing action

### Signals

Signals are client-side reactive state that persist across morphs and are automatically included in POST request bodies.

---
