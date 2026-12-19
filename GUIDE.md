# Fluxion Developer Guide

Practical patterns, deployment advice, and architecture notes for building applications with Fluxion.

For API reference, see [API.md](API.md). For a quick overview, see [README.md](README.md).

---

## Project Structure

A typical Fluxion application:

```text
my-app/
├── my-app.asd          ; ASDF system definition
├── src/
│   ├── package.lisp    ; package definitions
│   ├── components.lisp ; CLOS component classes + render methods
│   ├── actions.lisp    ; defaction handlers
│   ├── pages.lisp      ; page handlers (render-page calls)
│   └── app.lisp        ; make-fluxion-app, router, start/stop
├── static/
│   ├── style.css       ; your styles
│   └── fluxion.js      ; auto-generated client runtime
└── tests/
    └── ...
```

The `static/fluxion.js` file is compiled from Parenscript by calling `(fluxion.client:build-client)`. Commit it to your repo so deployment doesn't require a Parenscript toolchain.

---

## Component Patterns

### Basic Component

```lisp
(fluxion.components:defcomponent greeting
  :id "greeting"
  :slots ((name :initarg :name :accessor greeting-name))
  :render (spinneret:with-html-string
            (:div :id (component-id self)
              (:h1 (format nil "Hello, ~A!" (greeting-name self))))))
```

### Cell-Backed Component (Reactive)

Cell-backed slots automatically trigger patches when their values change. No manual dirty-tracking needed.

```lisp
(fluxion.components:defcomponent counter
  :id "counter"
  :slots ((count :cell t :initform 0 :accessor counter-count))
  :render (spinneret:with-html-string
            (:div :id (component-id self)
              (:p (format nil "Count: ~D" (counter-count self)))
              (:button :data-on-click "/action/counter/increment" "+1"))))

(fluxion.components:defaction counter :increment (c)
  (incf (counter-count c))
  '())  ; empty list = let the cell watcher handle the patch
```

### Multi-Cell Consistency

Use `with-transaction` to batch related writes. Read derived values after
the outer transaction returns, not between the writes. Transactions are
not a rollback mechanism.

```lisp
(fluxion.cells:with-transaction
  (setf (cell-a-value comp) new-a)
  (setf (cell-b-value comp) new-b))
;; Both values are now visible in one component patch.
```

Computed cells settle before ordinary observers. Multiple writes to one
cell produce one notification with its final and original values, unless
they compare equal. A watcher that writes another value starts a feedback
round. Prefer a pure computed cell for derived values and keep renders
read-only. Use the [diamond example](README.md#transactions-glitch-free-propagation)
to check when a transaction is needed.

### Computed Cells

Computed cells derive their value from other cells and recompute automatically.

```lisp
(let* ((first-name (fluxion.cells:make-cell "John" :name "first"))
       (last-name  (fluxion.cells:make-cell "Doe"  :name "last"))
       (full-name  (fluxion.cells:make-computed
                    (lambda ()
                      (format nil "~A ~A"
                              (fluxion.cells:cell-value first-name)
                              (fluxion.cells:cell-value last-name)))
                    :name "full")))
  ;; Changing first-name automatically recomputes full-name.
  (setf (fluxion.cells:cell-value first-name) "Jane"))
```

---

## Client Behaviour Attributes

### Debouncing Input Events

For live-as-you-type inputs (sliders, text fields), use `data-debounce` to throttle the frequency of POST requests. The value is in milliseconds:

```lisp
(:input :type "range"
        :data-on-input "/action/picker/set-red"
        :data-debounce "16")  ; ~60fps
```

Lower values feel more responsive but generate more server traffic. Good defaults:

- **5-16ms** for sliders (near-realtime feedback)
- **150-300ms** for text search/autocomplete
- **No debounce** for discrete events (click, submit, keydown with data-key)

### Disabling During Request

Prevent double-clicks by disabling the element while the POST is in flight:

```lisp
(:button :data-on-click "/action/order/submit"
         :data-disable-during-request t
         "Place Order")
```

The button is disabled immediately on click, then re-enabled when the server responds. Works with any `data-on-click` element.

---

## Component Lifecycle

Components can implement lifecycle callbacks to hook into session creation, SSE connection, and session destruction.

### Initialisation on mount

Use `component-mounted` to set initial state based on session context:

```lisp
(defmethod fluxion.components:component-mounted ((d dashboard) session)
  (let ((user (fluxion.server:session-user session)))
    (setf (dashboard-greeting d)
          (format nil "Welcome back, ~A" user))))
```

### Resource cleanup on unmount

Register cleanup when acquiring a resource. The component owns this
subscription and the application-provided timer cancellation function:

```lisp
(defmethod fx:component-mounted ((view worker-view) session)
  (let ((timer (start-poller view)))
    (fx:on-dispose view (lambda () (cancel-poller timer))))
  (fx:make-effect (list (status-cell view))
                  (lambda (status)
                    (fx:push-event session (status-event status)))
                  :owner view))
```

`start-poller`, `cancel-poller`, `status-cell` and `status-event` are
application functions. Stop and join background workers cooperatively;
Fluxion does not kill threads or infer cancellation from a variable name.
The [counter clock](examples/counter.lisp) is a runnable example with
one app-wide ticker instead of a thread per session.

- `make-effect` returns a handle. Call `(fx:dispose handle)` to unsubscribe
  early. `watch` also accepts `:owner`; `connect` defaults to its component.
  Use `on-dispose` for other resources such as `remove-propagator`.
- On expiry, failed mount or `stop`, the session stops accepting streams.
  Fluxion calls `component-unmounted` for factory components, then disposes
  those components and attached descendants outside the registry lock.
  A factory that fails before returning must unwind its own allocations.
- `remove-child` only detaches. If the child is not a reusable session
  component, explicitly dispose resources that are permanently discarded.
  Global components registered with `register-component` remain caller-owned.
- A standalone `make-resource-scope` follows the same cleanup rules.
  Disposal is idempotent. Callbacks run newest first, outside the scope
  lock. Late registrations run immediately. All cleanups are attempted
  before the first error is re-signalled; session teardown logs errors and
  continues. Avoid waiting for workers or disposing foreign subscriptions
  while holding a graph lock.

### Choosing a notification phase

Use a computed cell for a pure derived value. Use `watch` for synchronous
feedback under the graph lock. Use `make-effect` for a final notification.
Its nonempty input list must share a graph. There is no initial call.
Each argument is the final value of the corresponding input. Notification
is suppressed when all inputs return to their original values.

Effects run on the writing thread after the outer graph lock is released.
A slow callback can delay that thread, including a Woo request handler.
To hand off work, supply `:scheduler` with a function accepting a
zero-argument job. For example, `:scheduler (lambda (job) (enqueue jobs job))`
uses an application queue. Execute each job once outside locks. The queue
owns ordering, error handling, capacity limits and removal of stale jobs.
A job whose owner was disposed before execution skips its callback.
Disposal cannot interrupt a callback already in progress.

Concurrent writers may run effects concurrently. Use the captured arguments
rather than reading cells again for the same snapshot. Pass immutable data:
Fluxion does not deep-copy values. A Lattice effect is not a database
commit notification or guaranteed delivery. Use `fluxion.db:after-commit`
to publish a committed snapshot, then let effects react to that publication.

### Pushing state on SSE connect

Use `component-connected` to push the current state when the browser establishes the EventSource connection. This fires on initial connection and on every reconnect:

```lisp
(defmethod fluxion.components:component-connected ((f feed) session)
  (fluxion.server:push-component-patch session f))
```

This hook is useful for connection-specific initialization. For automatic
repair after a dropped update, use [recovery roots](#recovery-and-drafts)
instead of also pushing the same content here.

---

## Component Composition

### Parent-child nesting

Components can form trees. Use `add-child` to establish the relationship:

```lisp
(defmethod fluxion.components:component-mounted ((shell app-shell) session)
  (let ((dashboard (fluxion.server:session-component session "dashboard")))
    (setf (shell-content shell) dashboard)
    (fluxion.components:add-child shell dashboard)))
```

The child's `component-parent` and `component-session` are set automatically. If the child was previously parented elsewhere, `add-child` moves it.

### Dynamic page switching

Swap children at runtime in an action handler:

```lisp
(fluxion.components:defaction app-shell :navigate (c params)
  (let* ((page-name (cdr (assoc :page params)))
         (session (fluxion.components:component-session c))
         (new-page (fluxion.server:session-component session page-name)))
    (when (shell-content c)
      (fluxion.components:remove-child c (shell-content c)))
    (setf (shell-content c) new-page)
    (fluxion.components:add-child c new-page))
  nil)
```

### Session access from any component

Every component has a `component-session` back-pointer, eliminating the need to scan all sessions:

```lisp
(defun current-user (component)
  (fluxion.server:session-user
   (fluxion.components:component-session component)))
```

### Finding descendants

Search a component tree by ID:

```lisp
(fluxion.components:find-child shell "settings-panel")
```

### Child-only patching

When only a child changes, patch it independently without re-rendering the parent:

```lisp
(fluxion.server:push-component-patch session child-component)
```

This sends a patch targeting only the child's DOM selector, leaving the rest of the page untouched.

### Updating several small regions

For read-only labels with stable IDs, send the new contents instead of
rendering the entire parent. Derive both fragments from the same committed
snapshot. Send the revision label last so it never announces a missing row.

```lisp
(fx:push-events session
  (list (fx:make-patch-event "#task-3" "Task 3: done" :mode "inner")
        (fx:make-patch-event "#summary" "Revision 1: 11 open" :mode "inner")))
```

`push-events` wakes the stream reader once for the list. It does not make
the DOM updates atomic. Use a single parent patch if the browser must
never show an intermediate state. `inner` replaces child nodes and parses
HTML: escape user content and prefer morphing for editable controls.
For smaller messages without changing the application events, see
[compact patch streams](#compact-patch-streams).

Keep a full render of an authorised recovery root, including the target
IDs, for initial load, reconnect and overflow. Only reuse a batch across
sessions when all recipients may see exactly the same content. The
[task board](tools/compare/board.lisp) shows this for fixed public rows.

### Reactive keyed collections

Use `fx:make-keyed-collection` when rows can move, appear or disappear.
Register a fresh component per session and include its `fx:render` output
in the initial page. Rebuild and deploy `fluxion.js` with
`(fluxion.client:build-client)` before enabling this component. Older
clients do not understand `fluxion-keyed` events.

```lisp
(defun task-label (item)
  (spinneret:with-html-string
    (:span (second item))
    (:input :type "text" :data-fluxion-draft "note" :value "")))

(defun install-task-list (app)
  (fx:register-component-factory app "tasks"
    (lambda ()
      (fx:make-keyed-collection
        :id "tasks" :tag :ol
        :source (fx:make-cell '((12 "Review") (19 "Release")))
        :key #'first :render #'task-label))
    :recover t))

;; In the page handler:
(fx:render (fx:session-component session "tasks"))

;; In an action, move task 19 to the top and add task 23:
(let ((list-view (fx:session-component session "tasks")))
  (setf (fx:cell-value (fx:collection-source list-view))
        '((19 "Release") (12 "Review") (23 "Deploy")))
  nil) ; The collection already publishes via SSE.
```

`:selector "#tasks"` is equivalent to `:id "tasks"`. Use a simple ID
starting with an ASCII letter or underscore, then letters, digits,
underscores or hyphens. `:ul` (default) and `:ol` wrap each row in `li`;
`:div` uses `div` rows. Return the row's **inner** HTML. Fluxion inserts
it as trusted markup, so escape all user values as in `task-label`.

Use immutable sequences and replace changed items. The key function must
return a nonempty string or integer unique within the list. `12` and
`"12"` name the same row. Never use a position or recycle an identity for
a different record. Renderers must be pure functions of the item: `equal`
items reuse cached HTML. Include other display dependencies in the item,
for example via a computed source. An invalid key or failed renderer
signals an error without publishing a partial list. It does not roll back
the source cell. Correct the source to resume from the last good view.

The mounted component owns its subscription, not the source. Use a
session-specific source for private data. The recovery predicate controls
snapshots only, not live updates. Authorise the data before it enters the
source. `:recover t` above is for public example rows.

Draft names are local to each keyed row. Use unique names within a row
and keep the field structure stable. Moving a row retains its DOM node;
removing it discards its local draft. A full page reload, changing the
row key or replacing the collection root is not draft persistence.
Each session retains its own rendered rows, even when the input cell is
shared. An edit with no reordering reuses unchanged rows but still scans
the sequence. For large feeds, page or filter the source before rendering.
See the [payload measurements](BENCHMARKS.md#p32b-keyed-collection-payloads)
and [memory profile](BENCHMARKS.md#p32d-memory-and-allocation).

### Bounded pages

For an already ordered collection, filter **before** applying the offset.
`collection-page` returns a fresh list and a second value indicating
whether another match exists. It stops at that extra match. A computed
cell uses the first value, so an off-page edit that leaves the page
unchanged need not publish a patch.

```lisp
(let* ((items (fx:make-cell '((1 "one") (2 "two") (3 "three") (4 "four"))))
       (offset (fx:make-cell 0))
       (even-only (fx:make-cell nil))
       (page (fx:make-computed
              (lambda ()
                (fx:collection-page (fx:cell-value items) 2
                  :offset (fx:cell-value offset)
                  :test (when (fx:cell-value even-only)
                          (lambda (row) (evenp (first row)))))))))
  (incf (fx:cell-value offset) 2)          ; next page
  (fx:with-transaction                     ; reset on a new filter
    (setf (fx:cell-value offset) 0
          (fx:cell-value even-only) t))
  (fx:cell-value page))                    ; ((2 "two") (4 "four"))
```

Pass `page` as the keyed collection's `:source`. Keep a viewer's paging
state and input snapshot in the same session graph. A shared page is
appropriate only when all viewers should navigate together. Set the
limit on the server and validate offsets. A past-end offset yields NIL;
reset or step back when a deletion empties the final page. Keep a draft
editor outside the list if it must survive navigation away from its row.

This bounds **output**, not input storage, sorting or scan cost. A sparse
filter may inspect every row. For large database queries, restrict access
and filter in the query, order by a stable key with a unique tie-breaker
and fetch one extra row for lookahead. Prefer a key cursor over deep
offsets when records can move between requests.

---

## Server Push Patterns

### Broadcasting to All Sessions

Push updates to every connected browser (e.g. a live dashboard):

```lisp
(defun broadcast-update (app html)
  "Push an HTML patch to all connected sessions."
  (let ((event (fluxion.events:make-patch-event "#live-data" html)))
    (maphash (lambda (sid session)
               (declare (ignore sid))
               (fluxion.server:push-event session event))
             (fluxion.server:app-sessions app))))
```

### Background Threads Pushing Updates

A monitor thread that pushes data periodically:

```lisp
(defun start-monitor (app interval-seconds)
  (bt:make-thread
   (lambda ()
     (loop
       (sleep interval-seconds)
       (let ((html (render-current-metrics)))
         (broadcast-update app html))))
   :name "monitor"))
```

### Redirects and Scripts

```lisp
;; Redirect the browser after an action
(fluxion.events:make-redirect-event "/dashboard")

;; Execute arbitrary JS on the client
(fluxion.events:make-script-event "alert('Done!')")
```

---

## Routing

Use the router for multi-page applications:

```lisp
(let ((r (fluxion.server:make-router)))
  ;; Public pages
  (fluxion.server:defroute r :get "/" (app session env &key params)
    (declare (ignore params))
    (render-home-page app session))

  ;; Protected pages
  (fluxion.server:add-route r :get "/dashboard"
    (lambda (app session env &key params)
      (declare (ignore params))
      (render-dashboard app session))
    :guard (lambda (session) (fluxion.server:require-auth session)))

  ;; Role-based access
  (fluxion.server:add-route r :get "/admin"
    (lambda (app session env &key params)
      (declare (ignore params))
      (render-admin app session))
    :guard (lambda (session)
             (fluxion.server:require-role session :admin)))

  ;; Path parameters
  (fluxion.server:defroute r :get "/users/:id" (app session env &key params)
    (let ((user-id (cdr (assoc :id params))))
      (render-user-page app session user-id)))

  ;; Start with router
  (fluxion.server:start app (fluxion.server:router-handler r)))
```

---

## Server Backend

Fluxion uses [Clack](https://github.com/fukamachi/clack). The two backends
tested here are Woo and Hunchentoot. Select at build time, for example:

```lisp
(defsystem "my-app"
  :depends-on ("fluxion/hunchentoot" "fluxion/client"))
```

Replace `fluxion/hunchentoot` with `fluxion` for Woo. Declare both if
the application needs to switch between them without access to ASDF
sources. For compatibility, `start` will try to load a missing built-in
adapter via ASDF; this requires installed dependencies. It never silently
substitutes a different server. The constructor chooses Woo if both are
loaded, and Hunchentoot if it is the only loaded adapter.

For component libraries use `fluxion/core`. For a custom listener use
`fluxion/web` and the [transport protocol](ARCHITECTURE.org). Neither
loads a concrete server. Other Clack handlers need their streaming
behaviour checked before use.

### Woo (Default)

```lisp
(fluxion.server:make-fluxion-app)  ; Woo is the default
```

- libev event loop (async I/O)
- A shared pool prepares SSE batches. Idle streams cost no dedicated threads.
- Writes stay on the socket's owner loop; a stalled write pauses that stream, not the pool.
- Requires `libev-dev` system package
- The default for both development and production

### Hunchentoot (Alternative)

```lisp
(fluxion.server:make-fluxion-app :server :hunchentoot)
```

- Thread-per-connection model
- Excellent error messages and debug mode
- An SSE stream occupies its request thread until the writer exits
- Useful if you want Hunchentoot's interactive debugger during development

**Install libev (Woo only):**

```bash
# Debian/Ubuntu
sudo apt install libev-dev

# macOS
brew install libev

# Arch
sudo pacman -S libev
```

**Install Woo:**

```lisp
(ql:quickload "fluxion/woo")
```

For an app and page handler you have already defined, choose one of these
calls. The `:server` argument overrides the app setting at startup:

```lisp
;; Use the app's configured backend (Woo unless overridden)
(fluxion.server:start app handler)

;; Override to Hunchentoot for debugging
(fluxion.server:start app handler :server :hunchentoot)
```

### Choosing a Backend

Use Woo for many persistent connections or Hunchentoot for its request-thread
model and interactive debugger. For example, to bound live streams on Woo
and run four request loops alongside two shared SSE formatting workers:

```lisp
(fx:make-fluxion-app :server :woo :reactive-scope :session
                     :max-streams 256 :woo-http-workers 4 :woo-stream-workers 2)
```

`:max-streams` limits **streams**, not logins or stored sessions. Leave
`:woo-http-workers` unset for the backend default. Before enabling parallel
request loops, check that shared mutable application state and database
connections can handle simultaneous requests, including two from one session.
Graph isolation is not a request mutex. Keep renders and recovery predicates
short: they share the formatting pool, as does stream persistence.

Measure with live clients and a proxy. See [connection capacity](DEPLOYMENT.md#connection-capacity)
for Hunchentoot worker headroom and [the benchmark](BENCHMARKS.md) for
overload and slow-reader probes.

---

## Deployment

### Standalone

```lisp
;; production.lisp
(ql:quickload "my-app")
(my-app:start :port 8080 :server :woo)

;; Keep the process alive
(loop (sleep 3600))
```

```bash
sbcl --load production.lisp
```

### Behind Caddy (Recommended)

Caddy handles TLS, HTTP/2, and automatic certificates. Minimal config:

```text
myapp.example.com {
    reverse_proxy localhost:8080
}
```

Caddy does not buffer responses by default, so SSE works out of the box. No special configuration needed.

### Behind nginx

nginx buffers responses by default. Fluxion sends `X-Accel-Buffering: no` on SSE responses, which tells nginx to stream them through. If you're using a custom nginx config, ensure:

```nginx
server {
    listen 443 ssl;
    server_name myapp.example.com;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;

        # SSE support
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 86400s;
    }
}
```

The `proxy_read_timeout` is important — SSE connections are long-lived. The default 60s timeout will kill them.

### Building a Binary

For containerised deployments, build a standalone SBCL image:

```lisp
(ql:quickload "my-app")
(sb-ext:save-lisp-and-die "my-app"
  :toplevel (lambda ()
              (my-app:start :port 8080 :server :woo)
              (loop (sleep 3600)))
  :executable t
  :compression t)
```

This produces a single binary with no runtime dependencies (except libev if using Woo).

---

## SSE Connection Lifecycle

Understanding the SSE connection flow:

1. Browser loads the page (GET request creates a session)
2. Client runtime opens `EventSource` to `/sse?sync=1&since=` with the session cookie
3. Server installs the new queue, closes the previous one and calls `component-connected`
4. Client applies a `fluxion-sync` frame containing authorized recovery roots
5. By default the server pushes normal events and sends a `fluxion-cursor` after each batch
6. On disconnect, the client reconnects with its last processed cursor and exponential backoff

**Backoff schedule:** 1s → 2s → 4s → 8s → 16s → 30s (cap). Jitter prevents multiple tabs from reconnecting simultaneously. After 50 failed attempts, a manual reconnect button appears.

**Server keepalive:** An idle stream sends an SSE comment (`: keepalive`) after at most five seconds of queue wait, or sooner for short session TTLs.

**Session expiry:** Requests and active SSE streams refresh the session. An idle tab with a working stream can keep a session alive. After disconnect, normal expiry and reaping apply.

### Compact patch streams

For a page with frequent patches, rebuild the client with
`(fluxion.client:build-client)` and opt in using the page head:

```lisp
(fx:render-page :title "Tasks" :body-html board-html
                :csrf-token (fx:session-csrf-token session)
                :head-html "<meta name=\"fluxion-stream\" content=\"compact-v1\">")
```

The browser adds `compact=1` to its sync request. A compatible server can
send several patches and their final cursor as one `fluxion-batch` event.
The same `push-events`, `push-component-patch` and collection APIs work in
both formats. Single keyed moves, insertions and deletions can send a key
and destination instead of the complete order. The full order remains
available for more complex changes.

Keep the default if your application listens directly for individual
`fluxion-patch`, `fluxion-keyed` or `fluxion-cursor` events. A compact
stream can still contain regular events. A custom event, application
event ID or retry field makes the whole queued group use regular framing.
Initial renders, recovery snapshots, POST responses and unsynchronised
`/sse` clients are unchanged. The page setting does not enable replay,
atomic DOM changes or browser acknowledgements.

An older runtime ignores the meta tag and an older server ignores the
query option. Both must already support any component you use, including
keyed collections. See the [wire format](ARCHITECTURE.org) and
[measured costs](BENCHMARKS.md#p32c-compact-patch-streams).

### Recovery and drafts

Choose non-overlapping session components with stable DOM IDs. Render each
root on the page first. Recovery morphs existing elements; it is not a
router and cannot create a missing page. For a private board:

```lisp
(fx:register-component-factory app "board"
  (lambda () (make-instance 'board :id "board"))
  :recover (lambda (board session)
             (and (fx:authenticated-p session)
                  (may-view-board-p session board))))
```

`may-view-board-p` is your access check. The predicate runs on each
snapshot, including overflow. Omitting `:recover` opts out. `:recover t`
always sends the render, **even if the browser has no matching element**.
Do not use it for content gated by routing or a permission check. Returning
NIL withholds a render; it does not erase an old view or authorize actions.

The runtime asks for current state on every stream open, even if the cursor
matches: not every model change produces a push. A bounded queue that loses
events drops the incomplete batch and sends a fresh snapshot instead.
Unregistered UI, signals and discrete events are not reconstructed.
Model a feed as a renderable current window of records, not a series of
append commands that must all arrive. Keep application event IDs separate
from the transient stream cursor.

For a local text draft, put a stable, unique key on an input inside the
root. Include the record identity so different records never share a draft:

```html
<input type="text" data-fluxion-draft="task-42-title" value="Buy coffee">
```

On morph, Fluxion restores edits that differ from the field's default value,
including after blur. It preserves focus and selection for a focused draft.
This supports text inputs and textareas, not passwords, hidden fields,
other control types, `replace`/`inner` patches or page reloads. Remove or
change the key when the edit is accepted or intentionally discarded.
Drafts stay in the DOM, not browser storage.

If the browser receives no response to a POST, the outcome is unknown.
Fluxion shows a warning and resynchronizes, never automatically repeating
the action. Use application idempotency keys for operations that must
survive manual retries. When the session is missing, the browser shows an
expiry notice and stops reconnecting so the user can copy unsaved text.
Only one active stream per session is supported; two tabs sharing a cookie
are not independent subscribers.

---

## Thread Safety

Choose ownership according to what must change together:

- **Shared application state**: `:reactive-scope :shared` (default). All sessions select the app's creation graph. Create the app and shared cells inside the same `with-graph` to isolate one application from another.
- **Independent users**: `:reactive-scope :session`. Each new or restored session gets a fresh graph. Use factories for per-session state. Session actions, page handlers, lifecycle callbacks and `push-component-patch` select this graph. Actions dispatched to globally registered components select the app graph.
- **Standalone Lattice**: use `make-graph` and `with-graph` directly. Selection alone takes no lock. A single read or write enters the cell's owner automatically.

Factories can run concurrently for different sessions. Register them before
serving. Protect shared mutable data separately. A session graph does not
serialize whole requests, ordinary Lisp slots or database operations.
Use `with-transaction` for a read-modify-write or a multi-cell update.

**Background updates:** worker threads do not inherit a request's graph.
Read slow inputs first, then select the owner for a short transaction:

```lisp
(defun refresh-sensors (temperature-cell humidity-cell)
  (let ((temperature (read-sensor))
        (humidity (read-humidity)))
    (fluxion:with-graph ((fluxion:graph-of temperature-cell))
      (fluxion:with-transaction
        (setf (fluxion:cell-value temperature-cell) temperature
              (fluxion:cell-value humidity-cell) humidity)))))
```

Both cells must share an owner. If you see `fluxion:graph-mismatch`, compare
`graph-of` with `current-graph`. Computations, propagators, watcher callbacks
and connected renders cannot synchronously enter a second graph. Take a
snapshot before entering the destination transaction or queue a message
for later. A mismatch prevents the foreign access, not earlier writes:
Lattice transactions batch propagation and do not provide rollback.

---

## Form Validation

Fluxion includes a validation DSL for server-side form validation:

```lisp
(let ((result (fluxion.validation:validate params
                :username (fluxion.validation:required)
                           (fluxion.validation:min-length 3)
                           (fluxion.validation:max-length 32)
                :email    (fluxion.validation:required)
                           (fluxion.validation:email)
                :role     (fluxion.validation:one-of '("admin" "user")))))
  (if (fluxion.validation:valid-p result)
      (handle-valid-form params)
      ;; Send error events that populate .fluxion-error spans
      (fluxion.validation:validation-error-events result)))
```

In your HTML, add `<span class="fluxion-error" data-field="username"></span>` next to each field. The validation error events automatically patch those spans with the error messages.

---

## Comparison with Other Frameworks

| Feature             | Fluxion             | LiveView  | Datastar        | HTMX             |
| ------------------- | ------------------- | --------- | --------------- | ---------------- |
| Language            | Common Lisp         | Elixir    | Go/Any          | Any              |
| Transport           | SSE                 | WebSocket | SSE             | AJAX/SSE/WS      |
| State location      | Server              | Server    | Server          | Client or server |
| Reactive engine     | Cells + propagators | Assigns   | Signals         | None (manual)    |
| Client JS required  | None                | None      | Minimal         | Attributes only  |
| Component model     | CLOS classes        | Modules   | HTML attributes | HTML fragments   |
| Glitch-free updates | Yes (transactions)  | No        | No              | N/A              |

Fluxion's differentiators for CL developers:

- **CLOS-native** — components are classes, actions are methods, the whole OOP toolkit applies
- **Lattice reactive engine** — cells, computed cells, propagators, and glitch-free transactions go beyond what other frameworks offer for state management
- **Thread-safe by default** — the cell graph handles concurrent access without any developer effort
- **Single-language stack** — server logic in CL, client runtime in Parenscript, zero JavaScript for application developers

---

## Load Testing

To measure concurrent clients over real sockets, run this from the checkout
on Linux with SBCL, local ASDF dependencies, Node 22+ and bubblewrap:

```bash
LEVELS=1,8,32,64 WINDOW=4 SCOPES=session SOAK=120 tools/benchmark-http > trial.jsonl
```

This runs both servers sequentially. It validates each action result, checks
the session identity and revision in every broadcast, and measures how long
streams take to drain. Compare the `sustained` windows, not just the fastest
request rate. A failed run exits nonzero; require a `complete` record for
each server and scope. See [method and baseline](BENCHMARKS.md).

For a quick internal stress test with Dexador:

```bash
sbcl --load tests/load-test.lisp
```

This exercises:

- Cell engine throughput (80K writes across 8 threads)
- Session management at scale (5K sessions, concurrent access, reaping)
- SSE enqueue (50K events to 500 queues, not client receipts)
- Full HTTP stack (1,600 concurrent GET and POST requests)
- Memory stability (10 churn cycles checking for leaks)

---

## Observability

### Request Logging

Every request is logged to `*standard-output*` by default with method, path, status code, and elapsed time:

```text
[2026-04-22 19:32:10] GET / 200 2.3ms
[2026-04-22 19:32:10] POST /action/counter/increment 200 0.8ms
[2026-04-22 19:32:10] GET /health 200 0.1ms
[2026-04-22 19:32:11] GET /static/style.css 200 0.4ms
```

SSE streaming connections are not logged (they return a callback, not a status code). Disable logging with `:request-log nil`:

```lisp
(fluxion.server:make-fluxion-app :request-log nil)
```

### Health Endpoint

Every Fluxion app exposes `GET /health` with no session required. Useful for load balancer health checks and container orchestration:

```bash
curl http://localhost:5000/health
```

```json
{
  "status": "ok",
  "uptimeSeconds": 3661,
  "uptimeHuman": "0d 1h 1m 1s",
  "sessions": 42,
  "sseConnections": 38,
  "server": "woo",
  "port": 5000
}
```

### Programmatic Metrics

```lisp
(fluxion.server:app-uptime-seconds app)       ;=> 3661
(fluxion.server:app-session-count app)         ;=> 42
(fluxion.server:app-sse-connection-count app)  ;=> 38
```

These can be exposed to Prometheus, Grafana, or any monitoring system by adding a `/metrics` route.

---

## Middleware Patterns

Middleware wraps the Clack handler in an onion-style chain. Each middleware is a function that takes a handler and returns a new handler. Middleware runs in registration order (first = outermost).

### Authentication gate

```lisp
(defun api-key-middleware (handler)
  "Block requests without a valid API key header."
  (lambda (env)
    (let* ((headers (getf env :headers))
           (key (and headers (gethash "x-api-key" headers))))
      (if (valid-api-key-p key)
          (funcall handler env)
          (list 401 '(:content-type "text/plain") '("Invalid API key"))))))

(add-middleware app #'api-key-middleware :name :api-key)
```

### Request timing / metrics

```lisp
(defun metrics-middleware (handler)
  "Track request count and timing for monitoring."
  (let ((counter 0))
    (lambda (env)
      (let ((start (get-internal-real-time)))
        (incf counter)
        (let ((response (funcall handler env)))
          (record-metric :request-time
            (* 1000.0 (/ (- (get-internal-real-time) start)
                         (float internal-time-units-per-second))))
          response)))))
```

### Conditional middleware

Short-circuit selectively. Here only POST routes pass through the rate limiter:

```lisp
(add-middleware app
  (lambda (handler)
    (let ((limited (funcall (make-rate-limiter :requests-per-second 5) handler)))
      (lambda (env)
        (if (eq (getf env :request-method) :post)
            (funcall limited env)
            (funcall handler env)))))
  :name :post-limiter)
```

### Middleware ordering

Middleware applies in registration order. Typical ordering:

1. **CORS** (outermost - adds headers to all responses including errors)
2. **Request logger** (sees the final status code)
3. **Rate limiter** (rejects before any work is done)
4. **Custom auth** (runs after rate limiting passes)

```lisp
(add-middleware app (make-cors-middleware) :name :cors)
(add-middleware app (make-request-logger) :name :logger)
(add-middleware app (make-rate-limiter :requests-per-second 20) :name :limiter)
(add-middleware app #'my-auth-middleware :name :auth)
```

---

## Database Patterns

### Connecting to a database

```lisp
;; Load the SQLite backend
(ql:quickload :fluxion/db-sqlite)

;; Connect (in-memory for development/testing)
(fluxion.db:connect
  (fluxion.db.sqlite:make-sqlite-backend :database ":memory:"))

;; Or a file-backed database for production
(fluxion.db:connect
  (fluxion.db.sqlite:make-sqlite-backend :database "/var/data/app.db"))

;; PostgreSQL
(ql:quickload :fluxion/db-pg)
(fluxion.db:connect
  (fluxion.db.pg:make-pg-backend :database "myapp" :host "localhost"
                                  :user "myuser" :password "secret"))
```

### Collection CRUD

```lisp
;; Create a collection
(fluxion.db:create "posts"
  '((title :text) (body :text) (author :text) (likes :integer)))

;; Insert
(fluxion.db:insert "posts"
  '(("title" . "First Post") ("body" . "Hello!") ("author" . "alice") ("likes" . 0)))

;; Query DSL
(fluxion.db:select "posts"
  (fluxion.db:query (:= author "alice")))

;; Compound queries
(fluxion.db:select "posts"
  (fluxion.db:query (:and (:= author "alice") (:> likes 5)))
  :sort '((likes . :desc))
  :amount 10)

;; Update
(fluxion.db:update "posts"
  (fluxion.db:query (:= _id 1))
  '(("likes" . 42)))

;; Delete
(fluxion.db:remove "posts"
  (fluxion.db:query (:= _id 1)))
```

### Data Models

For object-oriented access, use `fluxion.db.model`:

```lisp
;; Create a model from scratch
(let ((post (fluxion.db.model:hull "posts")))
  (setf (fluxion.db.model:model-field post "title") "My Post")
  (setf (fluxion.db.model:model-field post "author") "bob")
  (fluxion.db.model:save post))

;; Query into models
(let ((posts (fluxion.db.model:get-all "posts"
               (fluxion.db:query (:= author "alice")))))
  (dolist (p posts)
    (format t "~A~%" (fluxion.db.model:model-field p "title"))))
```

### Joins (fluxion/rdb)

```lisp
(ql:quickload :fluxion/rdb)

;; Inner join with field selection and sorting
(rdb:join :inner "users" "orders"
  :on (:= users._id orders.user_id)
  :fields '(users.name orders.total)
  :where (:> orders.total 100)
  :sort '((orders.total . :desc)))

;; Left join (all users, even those without orders)
(rdb:join :left "users" "orders"
  :on (:= users._id orders.user_id))

;; Raw SQL for complex queries
(rdb:sql "SELECT author, count(*) AS n FROM posts GROUP BY author")
(rdb:sql-execute "UPDATE posts SET likes = likes + 1 WHERE _id = ?" 42)
```

### Transactions

```lisp
(fluxion.db:with-transaction ()
  (fluxion.db:insert "ledger" '(("account" . "alice") ("amount" . -100)))
  (fluxion.db:insert "ledger" '(("account" . "bob") ("amount" . 100))))
;; Both inserts succeed or neither does.
```

### Backend-agnostic code

Write your application against `fluxion.db` generics. Switch backends at startup:

```lisp
(defun connect-db (&key (backend :sqlite) (database "app.db"))
  (ecase backend
    (:sqlite
     (ql:quickload :fluxion/db-sqlite)
     (fluxion.db:connect
       (fluxion.db.sqlite:make-sqlite-backend :database database)))
    (:postgresql
     (ql:quickload :fluxion/db-pg)
     (fluxion.db:connect
       (fluxion.db.pg:make-pg-backend :database database)))))
```

---

## User Accounts and Authentication

### Loading and initialising

```lisp
(ql:quickload '(:fluxion/db-sqlite :fluxion/user :fluxion/auth))

(fluxion.db:connect (fluxion.db.sqlite:make-sqlite-backend :database "app.db"))
(fluxion.user:setup)  ; creates users, fields, permissions tables (idempotent)
```

### Creating users

```lisp
(fluxion.user:create "alice" :password "secret123"
  :fields '(("email" . "alice@example.com") ("org" . "acme")))

;; User without password (e.g. OAuth-only accounts)
(fluxion.user:create "bob")
```

### Authentication flow

In a login action handler:

```lisp
(fluxion.components:defaction login-form :submit (c params)
  (let ((username (cdr (assoc :username params)))
        (password (cdr (assoc :password params))))
    (handler-case
        (progn
          (fluxion.auth:login username password)
          (list (fluxion.events:make-redirect-event "/dashboard")))
      (fluxion.auth:authentication-failed ()
        (list (fluxion.events:make-script-event
               "fluxionShowError('Invalid credentials')"))))))
```

`fluxion.auth:login` verifies the password, binds the user to `*current-session*`, loads permissions into `session-user-roles`, and regenerates the CSRF token.

### Protecting routes

```lisp
;; Using the router guard
(fluxion.server:add-route r :get "/dashboard"
  #'render-dashboard
  :guard (lambda (session)
           (fluxion.server:require-auth session)))

;; Inside a handler
(fluxion.auth:require-authenticated)  ; signals not-authenticated if no user
```

### Permissions

Permissions are hierarchical strings. A grant of `"admin"` implies `"admin.users"`, `"admin.users.edit"`, etc.

```lisp
(fluxion.user:grant "alice" "admin")
(fluxion.user:check "alice" "admin.users.edit")  ; => T
(fluxion.user:check "alice" "billing")            ; => NIL

;; Default permissions for new users
(fluxion.user:add-default-permissions "user.read" "user.profile")
```

### Extensible fields

```lisp
(fluxion.user:set-field "alice" "theme" "dark")
(fluxion.user:field "alice" "theme")    ; => "dark"
(fluxion.user:fields "alice")           ; => (("email" . "...") ("org" . "...") ("theme" . "dark"))
(fluxion.user:remove-field "alice" "theme")
```

### Hooks

```lisp
(setf fluxion.auth:*on-login*
      (lambda (user session)
        (log:info "Login: ~A from ~A"
                  (fluxion.user:user-username user)
                  (fluxion.server:session-id session))))

(setf fluxion.auth:*on-logout*
      (lambda (username session)
        (log:info "Logout: ~A" username)))
```

---

## Ban System

### Banning and unbanning IPs

```lisp
(ql:quickload :fluxion/ban)
(fluxion.ban:setup)  ; creates bans table (idempotent)

;; Permanent ban
(fluxion.ban:jail "192.168.1.100" :reason "abuse")

;; Timed ban (1 hour)
(fluxion.ban:jail "10.0.0.5" :duration 3600 :reason "brute force")

;; Check and query
(fluxion.ban:banned-p "10.0.0.5")   ; => T
(fluxion.ban:jail-time "10.0.0.5")  ; => seconds remaining, or :permanent

;; Unban
(fluxion.ban:release "10.0.0.5")
```

### Middleware integration

Add the ban middleware to reject banned IPs before any request processing:

```lisp
(add-middleware app (fluxion.ban:make-ban-middleware) :name :bans)
```

Typical middleware ordering with bans:

```lisp
(add-middleware app (make-cors-middleware) :name :cors)
(add-middleware app (make-request-logger) :name :logger)
(add-middleware app (fluxion.ban:make-ban-middleware) :name :bans)
(add-middleware app (make-rate-limiter :requests-per-second 20) :name :limiter)
```

### Maintenance

```lisp
;; List all active bans
(fluxion.ban:list-bans)

;; Clean up expired timed bans
(fluxion.ban:clear-expired)
```

---

## Granular Rate Limiting

The core framework's `make-rate-limiter` provides global rate limiting. `fluxion/rate` adds named, per-resource limits with per-client tracking.

### Defining limits

```lisp
(ql:quickload :fluxion/rate)

;; 5 login attempts per 60 seconds per IP
(fluxion.rate:define-limit :login
  :window 60 :max-requests 5
  :key-fn #'fluxion.rate:client-ip)

;; 100 API calls per 60 seconds per authenticated user
(fluxion.rate:define-limit :api
  :window 60 :max-requests 100
  :key-fn #'fluxion.rate:client-user)

;; Custom on-exceeded handler
(fluxion.rate:define-limit :upload
  :window 300 :max-requests 10
  :on-exceeded (lambda (env)
                 (declare (ignore env))
                 '(503 (:content-type "text/plain") ("Upload limit reached"))))
```

### Using in handlers

```lisp
;; Macro form - returns 429 automatically when exceeded
(fluxion.rate:with-limitation (:login env)
  (handle-login-request ...))

;; Programmatic check
(multiple-value-bind (allowed remaining retry-after)
    (fluxion.rate:check-limit :login env)
  (if allowed
      (handle-request ...)
      (format nil "Try again in ~D seconds" retry-after)))

;; Query remaining without consuming
(fluxion.rate:left :api env)  ; => 87
```

### Key extractors

- `fluxion.rate:client-ip` - extract `:remote-addr` from env (default)
- `fluxion.rate:client-session` - use session ID for per-session limiting
- `fluxion.rate:client-user` - use authenticated user ID for per-user limiting

---

## Action parameters

Existing applications get keyword alists by default. For literal field names
(including underscores, as used in Strata), construct the application with
`(fluxion.server:make-fluxion-app :parameter-keys :string)`. This applies to
JSON objects, URL-encoded forms and component action query parameters.
Use `assoc` with `:test #'string=` for the string contract. Body fields come
before query fields; the first match wins. Do not mix the two conventions.

## Publishing committed changes

Inside `fluxion.db:with-transaction`, register a zero-argument function with
`fluxion.db:after-commit` to update the UI after a successful database commit.
Capture data inside the transaction, then use a cell transaction in the
callback. Callbacks run in order, outside the backend transaction. An error
stops subsequent callbacks but cannot reverse the commit. Re-read the data
to recover. These callbacks are not a durable event queue.

## Durable application events

Use `fluxion/outbox` when an application event must survive the writer
exiting immediately after commit. This optional system works with PostgreSQL
and SQLite 3.35 or later. Use a file-backed SQLite database for persistence.
It does not load a listener or start a background worker.

Run this example in a fresh directory. Run it again against the same file
to check that neither the item nor its event is duplicated.

```lisp
(asdf:load-system "fluxion/db-sqlite")
(asdf:load-system "fluxion/outbox")

(let ((fxdb:*backend* nil))
  (fxdb:with-connection ((fluxion.db.sqlite:make-sqlite-backend :database "tasks.db"))
    (fluxion.outbox:install)
    (fxdb:create "tasks" '((title :text)) :if-exists :ignore)
    (fxdb:with-transaction ()
      (multiple-value-bind (position new-p)
          (fluxion.outbox:enqueue "audit" "task-42-created" "task.created" "Review release")
        (declare (ignore position))
        (when new-p
          (fxdb:insert "tasks" '(("title" . "Review release"))))))
    ;; This can instead run in another process connected to the same file.
    (fluxion.outbox:deliver-next
     "audit" (lambda (key topic payload attempt)
               (format t "~&~A ~A ~A (attempt ~D)~%" key topic payload attempt)))
    (assert (= 1 (fxdb:count "tasks" (fxdb:query :all))))
    (assert (zerop (fluxion.outbox:pending-count "audit")))))
```

`install` creates two private tables and a pending-event index. Run it
outside a transaction. `enqueue` requires `fxdb:with-transaction` on the
same backend as the business write. A rollback discards both. Keys are
unique within a stream. Use a stable key across command retries. An identical
retry returns the original position and `nil`; changed topic or payload
signals `fluxion.outbox:event-key-conflict`. This does not undo arbitrary
business writes on a retry: guard those writes as in the example.

**Worker contract**

- Call `deliver-next` outside a transaction. It claims the oldest unfinished
  event, commits the claim, then calls the handler outside the database
  lock. Any normal return, including `nil`, means success. Signal an error
  for failure. The error propagates after scheduling a retry.
- A worker gets `:delivered` after acknowledgement, `:superseded` if a
  newer attempt owns the event, or `nil` if nothing is ready. Poll again
  after a delay on idle or failure. `pending-count` includes leased and
  delayed events. A stalled head blocks its stream, not other streams.
- `:retry-seconds` defaults to 5. Process exit or non-local escape leaves
  the event leased until `:lease-seconds` elapses (default 60). Use
  synchronised worker clocks and a lease longer than normal handler time.
  Slow attempts can overlap after expiry. A stale worker cannot acknowledge
  a newer attempt, but Fluxion cannot retract an external side effect.
- Delivery is **at least once** when workers keep retrying and the receiver
  eventually succeeds. The printing example can print twice after a crash.
  For durable effects, atomically record `(stream, key)` with the effect at
  the receiver, or pass the key to a service that supports idempotency.
  See [the recovery fixture](tools/outbox-recovery.lisp) for an example.

There is one acknowledgement per event, not one per subscriber. Use
separate streams for independent consumers. There is no automatic expiry,
dead-letter policy or pruning: acknowledged rows retain keys and payloads.
Size the store accordingly and avoid storing secrets. This is not browser
SSE replay or a native Kairos queue.

## Reactive queries

Use a query cell for state you can reconstruct from the database, not
for an event that must be delivered exactly once. This example runs in
a fresh Lisp without loading a web server:

```lisp
(asdf:load-system "fluxion/db-sqlite")
(asdf:load-system "fluxion/db-reactive")

(let ((fxdb:*backend* nil))
  (fxdb:with-connection ((fluxion.db.sqlite:make-sqlite-backend))
    (fxdb:create "tasks" '((title :text) (state :text)))
    (let* ((open (fluxion.db.reactive:make-reactive-query
                  (lambda () (fxdb:count "tasks" (fxdb:query (:= state "open"))))
                  :depends-on '("tasks")))
           (busy (fluxion.lattice:make-computed
                  (lambda () (plusp (fluxion.lattice:cell-value open))))))
      (fxdb:with-transaction ()
        (fxdb:insert "tasks" '(("title" . "Review") ("state" . "open")))
        (fxdb:insert "tasks" '(("title" . "Release") ("state" . "open")))
        (assert (zerop (fluxion.lattice:cell-value open))))
      (assert (= 2 (fluxion.lattice:cell-value open)))
      (assert (fluxion.lattice:cell-value busy))
      (fluxion.lattice:dispose open))))
```

The reader runs synchronously at construction and once per matching
successful outer commit, before `after-commit` callbacks. An autocommit
write is a commit too. Use `:backend` to capture a particular connection
and `:owner` to tie the query to a component or resource scope. Otherwise
dispose it explicitly. Disconnecting the backend also detaches its queries.
Treat the result as a read-only cell and return fresh, immutable data.
The default equality test is `equal`; supply `:test` for other result types.

**Dependencies.** Declare all the tables read by a join. SQL collection
strings match case-insensitively. `:depends-on t` (default) observes every
reported change on this backend. Ordinary CRUD and collection changes
report the target collection. `fluxion.rdb:sql-execute` conservatively
invalidates everything. For triggers, cascades or writes outside the
normal wrappers, call `(fxdb:invalidate-queries "other_table")` in the
same transaction. This is table-level invalidation, not SQL parsing.

**Kairos.** Use `:depends-on '(:task/name :task/status)` and native
`kairos:q` in the reader. The adapter binds the correct peer and collects
attributes from `kairos:tx-assert` and `kairos:tx-retract` inside
`fxdb:with-transaction`. It refreshes only after peer synchronisation.
For a versioned reader, return the value and its basis together:

```lisp
(lambda ()
  (let ((basis (kairos:db-basis)))
    (values (kairos:q :select (?name) :where ((?id :task/name ?name))
                      :in (:as-of basis))
            basis)))
```

**Concurrent and external writers.** By default a newer refresh request
supersedes an older in-flight read. With `:versioned t`, the second return
value must be a nonnegative integer revision from the same snapshot.
Only a strictly higher revision can replace the current one, even if the
query result compared equal last time. Do not substitute a Lattice epoch
or a row count. Other connections, processes and direct native transactions
are not monitored. After receiving their commit notification, bind
`fxdb:*backend*` to the local reader backend and call
`(fxdb:invalidate-queries "tasks")`, or `(fxdb:invalidate-queries)` if
keys are unknown. Reconcile on reconnect or by polling with
`(fluxion.db.reactive:refresh-query open)`. There is no background poller.

**Session delivery.** Construct the query when mounting a component. Capture
the authorised filter and session explicitly, not the writing thread's
request bindings. Use a component-owned effect to publish to its own queue:

```lisp
(fx:make-effect (list open)
                (lambda (total)
                  (declare (ignore total))
                  (fx:push-component-patch session badge))
                :owner badge)
```

The badge's `render` method reads `open`. A refresh never appends patches
to the writer's private POST response. See the
[two-session test](tests/test-db-reactive.lisp) for the complete pattern.

**Failure and cost.** A reader must not write to the database or rely on a
graph lock. Construct and refresh outside both kinds of transaction.
Keep reads short: they run on the caller's thread. Matching queries are
read separately, then successful results settle together per graph. If two
values require exactly the same database snapshot, read them in one query.
On `fluxion.db.reactive:projection-refresh-error`, the write already
committed. Inspect `fluxion.db.reactive:refresh-error-cause` and retry
the read, not the write. A failed reader retains its last value; other
readers and registered commit hooks are still attempted.

## Kairos

With Kairos visible to ASDF, load `fluxion/db-kairos` for native Datalog,
time travel and atomic datom batches. It does not emulate tables, raw SQL,
joins or SQL-backed services. Use a relational backend alongside it when
needed. Loading the web framework alone does not load Kairos.

```lisp
(asdf:load-system "fluxion/db-kairos")
(let* ((fluxion.db:*backend* nil)
       (schema (kairos:defschema (:task/name :db.type/string :db.card/one)))
       (store (fluxion.db.kairos:make-kairos-backend :memory :schema schema)))
  (fluxion.db:with-connection (store)
    (fluxion.db:with-transaction ()
      (kairos:tx-assert 1 :task/name "Plan"))
    (let ((basis (fluxion.db.kairos:with-kairos (store) (kairos:db-basis))))
      (fluxion.db:with-transaction ()
        (kairos:tx-assert 1 :task/name "Done")
        (fluxion.db:after-commit (lambda () (format t "Saved~%"))))
      (fluxion.db.kairos:with-kairos (store)
        (kairos:q :select (?name) :where ((?id :task/name ?name))
                  :in (:as-of basis)))))) ; the earlier name, "Plan"
```

Replace `:memory` with a dedicated WAL path for durability. Keep one open
backend per WAL and use the original schema on reopen. In a request thread
bind `(let ((fluxion.db:*backend* store)) ...)` around writes. Use only
`kairos:tx-assert` and `kairos:tx-retract` for staged changes, not a
separate `kairos:transact`. Reads see the last committed basis. Do not
nest transactions or perform network I/O under the peer lock. The adapter
serialises access per backend; there is no cross-database atomic commit.
Run `(asdf:test-system "fluxion/db-kairos")` to verify the adapter.

## Session Persistence

By default, sessions live in memory and are lost on restart. For production, use `fluxion/session-db` to persist sessions to the database.

```lisp
(ql:quickload '(:fluxion/db-sqlite :fluxion/session-db))

(let* ((backend (fluxion.db.sqlite:make-sqlite-backend :database "app.db"))
       (store (fluxion.session.db:make-db-session-store backend)))
  (fluxion.db:connect backend)
  (let ((app (fluxion.server:make-fluxion-app
              :session-store store :session-persistence :automatic)))
    ;; Register component factories here before serving.
    (fluxion.server:start app handler)))
```

Automatic mode prepares the store, discards expired rows and restores active
sessions when constructing the Clack handler. It writes after normal dispatch
of requests with a session, not after every assignment or SSE tick. Live
streams also refresh the session roughly every half TTL. A store
failure propagates to the caller. Use a dedicated connection per app and
store, not a SQLite handle shared with other transactions. Use a single
server process per store; this is not distributed session coordination.

In default `:manual` mode call `(fluxion.session.db:restore-sessions app)`
before starting and `(fluxion.session.db:persist-session app session)` after
changes. Also save explicitly for background changes in automatic mode.
Select a trusted store and serialisable values. Components and
live connections are not persisted. Existing PostgreSQL installations need
64-bit timestamp columns for Common Lisp universal time.

Session garbage collection removes expired sessions from the database:

```lisp
(fluxion.server:gc-sessions store 3600)  ; remove sessions older than 1 hour
```

---

## Troubleshooting

**SSE connections drop immediately:** Check your reverse proxy config. nginx needs `proxy_buffering off` and a long `proxy_read_timeout`. Caddy works without changes.

**Session expired unexpectedly:** Check that the SSE connection remains open, that the browser sends the session cookie and that the configured TTL covers expected disconnections.

**CSRF 403 on POST:** Make sure you pass `:csrf-token` to `render-page`. The client reads the token from a `<meta name="fluxion-csrf">` tag.

**Component not updating:** If the slot is cell-backed, return `'()` from the action (not `nil`). `nil` means "auto-patch the component", which duplicates the cell watcher's patch. `'()` means "I returned an empty event list, do nothing" - the cell handles it.

**Computed cell not recomputing:** Dependencies are tracked by which cells are read during the compute function. If you read a cell conditionally, it won't be tracked on runs where the branch isn't taken. Keep compute functions deterministic in their reads.

**Woo won't start:** Install libev: `sudo apt install libev-dev`. Then `(ql:quickload "fluxion/woo")`.

**Slider/input values not updating on morph:** The DOM `value` property diverges from the HTML `value` attribute after user interaction. Fluxion's morph syncs both the attribute and the property on non-focused inputs. If you see stale values, ensure you are using the latest `fluxion.js` build.
