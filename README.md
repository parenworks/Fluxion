# Fluxion

**A batteries-included Common Lisp web framework built around a reactive core.**

Fluxion is a full-stack framework for building live, server-driven web applications entirely in Common Lisp. Components are ordinary CLOS classes. You render them server-side with Spinneret and the framework streams HTML updates to the browser over Server-Sent Events. The browser runtime is written in Parenscript and compiles to a single small JS file. Application developers write zero JavaScript. All behaviour is expressed through `data-*` attributes in the HTML.

The server owns the state. The browser follows instructions.

The reactive layer is called Lattice. Cells hold values, computed cells derive from them automatically, and propagators wire up bidirectional constraints. Use `with-transaction` to batch related writes so components render settled values. If you know the Radul/Sussman propagator work, that is the lineage. If you don't, it means your components react to state changes without you wiring every update by hand.

Beyond the reactive UI, Fluxion provides the full application stack as modular ASDF systems: database abstraction (SQLite and PostgreSQL), relational joins, session persistence, user accounts with hierarchical permissions, authentication, IP bans, and granular rate limiting. Load only what you need.

## Core Ideas

- **CLOS components** - UI components are ordinary CLOS classes with `render` and `handle-action` methods.
- **Server-side state** - all application logic and state live on the server.
- **HTML over the wire** - the server sends rendered HTML fragments, not JSON.
- **SSE patches** - Server-Sent Events carry patch instructions (morph, append, remove) as JSON payloads.
- **DOM morphing** - the client diffs the new HTML against the live DOM tree and only updates what changed, preserving input focus, cursor position, and scroll state.
- **Persistent SSE** - each browser opens a long-lived EventSource connection. The server can push updates at any time without the user doing anything. Reconnects automatically with exponential backoff if the connection drops.
- **Parenscript client** - the browser runtime is authored in Parenscript and compiled to one small JS file.
- **No JavaScript** - application developers write none. Behaviour is expressed with `data-*` attributes.

## Quick Start

With Linux, SBCL and Quicklisp installed, run `cd starter && ./app dev`
and open `http://127.0.0.1:5000/`. For two browsers and durable tasks,
stop the tally and run `./app dev board` with SQLite available.
[Fieldnotes](starter/README.md) includes a copyable ASDF application,
development commands, a standalone executable and packaging instructions.

Read the [architecture](ARCHITECTURE.org) and [Lattice semantics](LATTICE.org)
for the framework boundaries, behavioural guarantees and design trade-offs.
The [development roadmap](ROADMAP.org) tracks completed and upcoming work.
The [developer experience plan](DEVELOPER-EXPERIENCE.org) describes the
application and deployment exercises we want each release to pass.
For reactive computation without the web stack, load
`(ql:quickload "fluxion/lattice")` and use `fluxion.cells` or `fluxion.lattice`.

```lisp
;; Load the system
(ql:quickload :fluxion/examples)

;; Counter with live server-pushed clock
(fluxion.examples.counter:start-counter :port 5222)

;; Todo list (sessions, data-* attributes)
(fluxion.examples.todo:start-todo :port 5222)

;; Temperature converter (bidirectional propagators)
(fluxion.examples.converter:start-converter :port 5222)

;; Colour picker (bidirectional propagators, live sliders)
(fluxion.examples.colour-picker:start-colour-picker :port 5222)
```

## Running the tests

With Quicklisp, the checkout visible to ASDF and the native dependencies
(including libev for Woo) available, run:

```lisp
(ql:quickload "fluxion/tests")
(asdf:test-system "fluxion")
```

This runs the FiveAM suites, including real local HTTP and SSE traffic.
The integration tests generate `static/fluxion.js`. A failure signals an
error, so a non-interactive SBCL job exits unsuccessfully. For just the
ordering regressions use `(fiveam:run! 'fluxion.tests::transactions-suite)`.

For SQLite and optional services, load `fluxion/db-tests` and run
`(asdf:test-system "fluxion/db-tests")`. For standalone measurements, load
`fluxion/lattice` and `(load "tools/benchmark-lattice.lisp")`.
For the shared versus isolated session comparison, load `fluxion` and
`(load "tools/benchmark-session-graphs.lisp")`. Neither measures HTTP throughput.
For real sockets and verified SSE deliveries see the
[HTTP and streaming benchmark](BENCHMARKS.md). The separate
[shared board comparison](tools/compare/README.md) measures edits in
Chromium across Fluxion, htmx, Datastar and Phoenix LiveView.
The [scaling sweep](tools/compare/README.md#scaling-sweep) uses a saved
Fluxion executable, up to 1,000 tasks and 24 browser contexts. A separate
[keyed exercise](tools/compare/README.md#keyed-collection-exercise) checks
filtering, ordering and recovery with an active draft.

The following checks require Linux, Bash, SBCL, bubblewrap and locally
available ASDF dependencies. Run from the repository root, outside `/tmp`.
They use private network namespaces and temporary writable filesystems.
Preload the systems you intend to test before entering the offline sandbox.

```bash
tools/test-postgres                      # initdb, pg_ctl and createdb on PATH
tools/test-outbox                        # process exits and file-backed SQLite recovery
tools/test-transports                    # independent ASDF loads and listener checks
tools/test-browser                       # Node, playwright-core and Chromium
tools/benchmark-http                     # Node 22+; keep other load tests idle
STRATA=/path/to/strata tools/test-postgres    # also run Strata database suites
PROJECTS=/path/to/checkouts STRATA=/path/to/strata tools/test-downstream
```

`PROJECTS` defaults to the parent of this checkout. Downstream checks use
the committed HEADs of `cloak`, `switchyard`, `Observatory`, `sleevenotes.cc`
and `Strata`. Point `STRATA` at the checkout with the literal field-name
opt-in. For the browser check, make `playwright-core` resolvable by Node
(e.g. via `NODE_PATH`), and set `CHROMIUM` if not `/usr/bin/chromium`.
The scripts also accept a custom non-interactive SBCL invocation as arguments.
See the [test matrix](ARCHITECTURE.org#compatibility-and-release-gates).

### Local release check

Run at the repository root. `tools/package-source` archives the selected
commit (default `HEAD`), not uncommitted edits. Use a destination outside
the checkout. No tag, upload or installation is performed.

```bash
archive=$(tools/package-source /tmp/fluxion-releases)
FX_DEPS=/path/to/asdf-dependency-sources tools/test-distribution "$archive"
```

The check requires the browser prerequisites above and an offline tree
of Lisp dependencies, not another Fluxion installation. It checks the
source checksum, copies the starter to a separate path, builds both
applications with a fresh HOME and compiler cache, verifies and extracts
their packages, and runs Chromium against development and source-free
packaged processes. The packaged sandbox assumes Linux x86-64 with
merged `/usr` libraries. This checks an offline ASDF installation, not
a network download or a cross-platform build. Also run the framework,
database and downstream checks before publishing.

## Architecture

```text
fluxion/
  fluxion.asd              ; ASDF system definitions
  src/                     ; Core framework (fluxion)
    package.lisp           ; package definitions and umbrella re-exports
    protocol.lisp          ; SSE/JSON event protocol
    events.lisp            ; event type constructors
    signals.lisp           ; server-side signal store
    resources.lisp         ; resource scopes and disposal
    cells.lisp             ; Lattice: cells, computed cells, propagators, effects
    tracing.lisp           ; Opt-in causal events and Graphviz export
    components.lisp        ; CLOS component model, defaction, defcomponent
    render.lisp            ; Spinneret rendering helpers
    session.lisp           ; session management and component lookup
    session-store.lisp     ; session store protocol and memory-session-store
    auth.lisp              ; session authentication and role-based access
    app.lisp               ; fluxion-app class, component/session registration
    middleware.lisp        ; middleware chain (logger, rate limiter, CORS)
    router.lisp            ; URL router with path parameters and guards
    handler.lisp           ; Clack app builder, SSE streaming, action dispatch
    transport.lisp         ; listener and stream protocol
    woo-stream.lisp        ; optional Woo event-loop and worker integration
    hunchentoot-transport.lisp ; optional Hunchentoot adapter
    csrf.lisp              ; CSRF token validation
    event-queue.lisp       ; thread-safe SSE event queue
    reaper.lisp            ; background session expiry
    conditions.lisp        ; framework condition types
    validation.lisp        ; server-side form validation DSL
  db/                      ; Database and application services
    package.lisp           ; fluxion.db, fluxion.db.query, fluxion.db.model packages
    backend.lisp           ; backend protocol generics
    query.lisp             ; query DSL: s-expression to parameterized SQL compiler
    model.lisp             ; data-model objects with field access and CRUD
    sqlite.lisp            ; fluxion/db-sqlite: SQLite backend
    postgresql.lisp        ; fluxion/db-pg: PostgreSQL backend
    rdb.lisp               ; fluxion/rdb: relational extension (joins, raw SQL)
    session-store.lisp     ; fluxion/session-db: DB-backed session persistence
    user.lisp              ; fluxion/user: user accounts, fields, permissions
    auth.lisp              ; fluxion/auth: login/logout, session-to-user binding
    ban.lisp               ; fluxion/ban: IP-based access control
    rate.lisp              ; fluxion/rate: granular per-resource rate limiting
  client/
    package.lisp           ; client package
    runtime.lisp           ; Parenscript browser runtime (morph, EventSource, data-*)
  static/
    fluxion.js             ; compiled client runtime (generated by build-client)
  examples/
    counter.lisp           ; counter with cells, defcomponent, and server-pushed clock
    todo.lisp              ; todo list with sessions and data-* attributes
    converter.lisp         ; temperature converter with bidirectional propagators
    colour-picker.lisp     ; colour picker with bidirectional RGB/HSV propagators
```

### ASDF Systems

| System | Description |
| --- | --- |
| `fluxion` | Default application stack, including Woo but not Hunchentoot |
| `fluxion/core` | Components, rendering, validation and the event protocol, without Clack |
| `fluxion/web` | Core plus sessions, routing, middleware and Clack, without a listener |
| `fluxion/woo` | Web plus Woo, libev and the shared SSE worker pool |
| `fluxion/hunchentoot` | Web plus Hunchentoot, without Woo or libev |
| `fluxion/client` | Parenscript browser runtime |
| `fluxion/db` | Database abstraction layer and query DSL |
| `fluxion/db-reactive` | Commit-driven Lattice query cells, independent of HTTP and database drivers |
| `fluxion/outbox` | [Durable application events](GUIDE.md#durable-application-events) for SQLite and PostgreSQL |
| `fluxion/db-sqlite` | SQLite backend |
| `fluxion/db-pg` | PostgreSQL backend |
| `fluxion/rdb` | Relational extension: joins and raw SQL |
| `fluxion/session-db` | Database-backed session persistence |
| `fluxion/user` | User accounts with extensible fields and hierarchical permissions |
| `fluxion/auth` | Authentication: login/logout with session binding |
| `fluxion/ban` | IP-based ban system with middleware |
| `fluxion/rate` | Granular per-resource rate limiting |

## Defining Components

### The quick way: defcomponent

`defcomponent` generates the class, cell setup, accessor functions, and render method from a single form. Slots marked `:cell t` are backed by reactive cells and automatically connected to the component for live patching.

```lisp
(fluxion.components:defcomponent counter
  :id "counter"
  :slots ((count :cell t :initform 0 :accessor counter-count))
  :render (spinneret:with-html-string
            (:div :id (fluxion.components:component-id self)
              (:p (format nil "Count: ~D" (counter-count self)))
              (:button :data-on-click "/action/counter/increment" "+1"))))
```

Inside the `:render` body, `self` is bound to the component instance.

Slot options:

- **`:cell t`** - back the slot with a reactive cell. The accessor reads/writes through `cell-value`.
- **`:initform value`** - initial value for the cell (or plain slot).
- **`:accessor name`** - generate reader and writer functions.
- **`:test fn`** - equality test for the cell (default is `equal`). The cell only notifies watchers if the new value is different.

### The manual way: defclass + defmethod

For full control, define the class and render method yourself:

```lisp
(defclass my-widget (fluxion.components:component)
  ((value :initform "" :accessor widget-value))
  (:default-initargs :id "my-widget"))

(defmethod fluxion.components:render ((w my-widget))
  (spinneret:with-html-string
    (:div :id (fluxion.components:component-id w)
      (:p (widget-value w))
      (:button :data-on-click "/action/my-widget/update" "Update"))))
```

## Component Lifecycle

Components have optional lifecycle callbacks that fire at key points in the session lifecycle:

```lisp
(defclass my-widget (fluxion.components:component)
  ((timer :initform nil :accessor widget-timer))
  (:default-initargs :id "my-widget"))

(defmethod fluxion.components:component-mounted ((w my-widget) session)
  "Called when the component is created for a new session."
  (setf (widget-timer w)
        (start-background-poll w session)))

(defmethod fluxion.components:component-unmounted ((w my-widget) session)
  "Called before the session component is discarded."
  (when (widget-timer w)
    (stop-timer (widget-timer w))))

(defmethod fluxion.components:component-connected ((w my-widget) session)
  "Called each time the browser opens the SSE connection."
  (push-initial-state w session))
```

- **`component-mounted`** - fires once when the factory creates the component for a new session. Use for per-session initialisation.
- **`component-unmounted`** - fires on expiry, app stop or failed mount for factory components already returned. Owned resources are disposed even if the hook signals an error.
- **`component-connected`** - fires each time the browser opens (or re-opens) the EventSource connection. Push current state here, not a new long-lived subscription.

All three have no-op default methods on `component`, so you only override what you need.

Components are resource scopes. Pass `:owner component` to `make-effect`
or `watch`, or register a cancellation function with `on-dispose`. Connected
cell slots already belong to their component. See [resource cleanup](GUIDE.md#resource-cleanup-on-unmount).

## Component Composition

Components can be nested into parent-child trees. Every component has a `component-parent`, `component-children`, and `component-session` back-pointer.

```lisp
;; Build a tree
(let ((shell (session-component session "app-shell"))
      (page  (session-component session "dashboard")))
  (add-child shell page)
  ;; page now has parent = shell, session = session's session ref
  (component-parent page)   ; => shell
  (component-session page)  ; => session (propagated from parent)
  (component-root page)     ; => shell (walks up to top-level)
  (find-child shell "dashboard") ; => page (searches descendants))
```

- **`add-child`** - establishes parent-child link; moves the child if already parented elsewhere. Propagates session reference.
- **`remove-child`** - breaks the link and clears the child's parent.
- **`component-root`** - walks up to the top-level ancestor.
- **`find-child`** - searches descendants by component ID.
- **`component-session`** - set automatically during factory creation. Propagated to children via `add-child`.

Patching a child independently of its parent works naturally: `(patch-component child)` targets only the child's DOM selector.

For an ordered list, [keyed collections](GUIDE.md#reactive-keyed-collections)
turn a Lattice cell into a session component. Editing an item sends just
its row. Reordering sends keys instead of HTML and moves existing DOM
nodes, including on recovery. Rebuild the browser runtime before use.

## Actions

The `defaction` macro defines a CLOS method that handles a specific action on a component. The URL pattern is `/action/{component-id}/{action-name}`. Actions automatically mark the component dirty and send a patch after the body runs.

```lisp
(fluxion.components:defaction counter :increment (c)
  (incf (counter-count c))
  nil)  ; nil = auto-patch. Or return a list of SSE events.
```

If the slot is cell-backed, the cell's watcher handles the patch. Return `'()` to suppress the default patch and let the cell do it:

```lisp
(fluxion.components:defaction counter :increment (c)
  (incf (counter-count c))
  '())  ; cell watcher handles patching
```

The second argument to the action body is the params alist (from JSON POST body). Keys are keywords:

```lisp
(fluxion.components:defaction my-widget :set-value (w params)
  (let ((v (cdr (assoc :value params))))
    (setf (widget-value w) v)))
```

## Sessions

Each browser gets its own session with its own component instances. Register a factory function and the framework creates instances per session.

```lisp
(let ((app (fluxion.server:make-fluxion-app :port 5222)))
  (fluxion.server:register-component-factory app "counter"
    (lambda () (make-instance 'counter)))

  (fluxion.server:start app
    (lambda (app session env)
      (declare (ignore app env))
      (let ((c (fluxion.server:session-component session "counter")))
        (list 200
              '(:content-type "text/html")
              (list (fluxion.render:render-page
                     :title "My App"
                     :csrf-token (fluxion.server:session-csrf-token session)
                     :body-html (fluxion.components:render c))))))))
```

Options on `make-fluxion-app`:

- **`:server :woo`** - Clack backend (default). Woo uses libev for async I/O. Use `:hunchentoot` for development if you prefer its debug mode. See [GUIDE.md](GUIDE.md).
- **`:max-streams`** - optional per-app limit on live SSE queues. Reconnecting the same session replaces its queue without taking another slot.
- **`:woo-stream-workers 2`** - shared SSE formatting workers, independent of the number of Woo streams. Use `:woo-http-workers` to opt into multiple request loops.
- **`:listen-backlog`** - requested TCP backlog. Hunchentoot also accepts paired `:max-thread-count` and `:max-accept-count` settings. See [capacity planning](DEPLOYMENT.md#connection-capacity).
- **`:session-ttl 3600`** - seconds before idle sessions expire (default 1 hour).
- **`:reactive-scope :session`** - give each session an independent graph. The default `:shared` uses the graph selected when creating the app.
- **`:reaper-interval 60`** - how often the background reaper checks for expired sessions.
- **`:request-log t`** - structured request logging to `*standard-output*`. Set to `nil` to disable.

Choose `fluxion/hunchentoot` **instead of** `fluxion` in ASDF for a
Hunchentoot-only application. `fluxion/client` no longer pulls in a listener.
If both adapters are loaded, Woo is the default. If only Hunchentoot is loaded,
it is the default. For a saved image, include every adapter you plan to use
at build time. See [server selection](GUIDE.md#server-backend).
On `start`, `:port` and `:server` override the app settings. The `:address`
and `:debug` arguments go to Clack and default to `"127.0.0.1"` and `t`.

Every app exposes `GET /health` automatically (no session required) returning JSON with uptime, session count, SSE connection count, and server backend. See [DEPLOYMENT.md](DEPLOYMENT.md) for production setup.

The reaper runs in a background thread and uses a stop flag for graceful shutdown. Reaping a session closes its SSE queue, releases its slot and wakes its transport. The reaper catches and logs errors so a single corrupt session won't take down the cleanup loop.

## Middleware

Fluxion supports an onion-style middleware chain. Middleware wraps the Clack handler and can intercept, transform, or short-circuit requests. Middleware is applied in registration order (first registered = outermost).

```lisp
(let ((app (fluxion.server:make-fluxion-app)))
  ;; Add request logging (skips /health by default)
  (add-middleware app (make-request-logger :skip-health t) :name :logger)

  ;; Add rate limiting (token bucket)
  (add-middleware app (make-rate-limiter :requests-per-second 10 :burst 20)
    :name :limiter)

  ;; Add CORS headers
  (add-middleware app (make-cors-middleware
                       :allowed-origins '("https://myapp.example.com"))
    :name :cors)

  (start app page-handler))
```

### Writing custom middleware

A middleware is a function that takes a handler and returns a new handler. Both handlers have the Clack signature `(lambda (env) ...)`.

```lisp
(defun my-auth-middleware (handler)
  "Reject requests without a valid API key."
  (lambda (env)
    (let ((headers (getf env :headers)))
      (if (and headers (gethash "x-api-key" headers))
          (funcall handler env)
          (list 401 '(:content-type "text/plain") '("Unauthorized"))))))

(add-middleware app #'my-auth-middleware :name :api-auth)
```

### Built-in middleware

- **`make-request-logger`** - logs method, path, status, and elapsed time. Options: `:stream`, `:skip-health`.
- **`make-rate-limiter`** - token bucket rate limiter. Options: `:requests-per-second`, `:burst`, `:key-fn` (for per-client limiting). Returns 429 when over limit.
- **`make-cors-middleware`** - adds CORS headers and handles OPTIONS preflight. Options: `:allowed-origins`, `:allowed-methods`, `:allowed-headers`, `:max-age`.

### Managing middleware

```lisp
(remove-middleware app :limiter)  ; remove by name
(clear-middleware app)            ; remove all
```

## CSRF Protection

Every session has a unique CSRF token. Pass it to `render-page` and it gets embedded in a `<meta>` tag. The client runtime reads the tag and includes the token as an `X-CSRF-Token` header on every POST request. The server validates the header before dispatching any action. Requests with a missing or wrong token get a 403 Forbidden response.

```lisp
;; In your page handler, pass the token to render-page:
(fluxion.render:render-page
 :title "My App"
 :csrf-token (fluxion.server:session-csrf-token session)
 :body-html (fluxion.components:render my-component))
```

This is automatic. Once you pass `:csrf-token`, the client handles the rest. No extra wiring needed.

## Authentication

Fluxion provides two levels of authentication support.

### Low-level session auth (core framework)

The core `fluxion` system has simple session-based auth primitives. You bring your own credential checking logic:

```lisp
;; Authenticate a session (stores user data and roles)
(fluxion.server:authenticate *current-session* username
  :roles '(:admin :editor))

;; Guard a page handler
(or (fluxion.server:require-auth session)      ; redirect if not logged in
    (render-dashboard session))

(or (fluxion.server:require-role session :admin) ; 403 if lacking role
    (render-admin-panel session))

;; Logout (clears user, roles, regenerates CSRF token)
(fluxion.server:logout session)
```

### Full user system (fluxion/user + fluxion/auth)

For applications that need persistent user accounts, load the `fluxion/user` and `fluxion/auth` systems. These build on the database layer.

```lisp
(ql:quickload '(:fluxion/db-sqlite :fluxion/user :fluxion/auth))

;; Set up the database
(fluxion.db:connect (fluxion.db.sqlite:make-sqlite-backend :database "app.db"))
(fluxion.user:setup)

;; Create users with PBKDF2-hashed passwords
(fluxion.user:create "alice" :password "secret123"
  :fields '(("email" . "alice@example.com")))

;; Hierarchical permissions
(fluxion.user:grant "alice" "admin.users")
(fluxion.user:check "alice" "admin.users.edit")  ; => T (prefix match)
(fluxion.user:check "alice" "billing")            ; => NIL

;; In a login action handler:
(handler-case
    (let ((user (fluxion.auth:login "alice" "secret123")))
      ;; user is now bound to *current-session*
      ;; permissions are loaded into session-user-roles
      (list (fluxion.events:make-redirect-event "/dashboard")))
  (fluxion.auth:authentication-failed ()
    (list (fluxion.events:make-script-event
           "fluxionShowError('Invalid credentials')"))))

;; Query current user
(fluxion.auth:current)          ; => user alist or NIL
(fluxion.auth:current-user-id)  ; => database ID or NIL
(fluxion.auth:require-authenticated) ; signals if not logged in

;; Logout
(fluxion.auth:logout)
```

User fields are extensible (EAV pattern):

```lisp
(fluxion.user:set-field "alice" "phone" "555-0100")
(fluxion.user:field "alice" "phone")  ; => "555-0100"
(fluxion.user:fields "alice")         ; => (("email" . "...") ("phone" . "..."))
```

## Database

Fluxion includes a database abstraction layer with SQLite and PostgreSQL backends. All queries use a portable s-expression DSL that compiles to parameterized SQL.

```lisp
(ql:quickload :fluxion/db-sqlite)

(fluxion.db:connect (fluxion.db.sqlite:make-sqlite-backend :database "app.db"))

;; Create a collection (table)
(fluxion.db:create "articles"
  '((title :text) (body :text) (published :boolean)))

;; Insert
(fluxion.db:insert "articles"
  '(("title" . "Hello") ("body" . "World") ("published" . t)))

;; Query with the DSL
(fluxion.db:select "articles"
  (fluxion.db:query (:and (:= published t) (:like title "%Hello%")))
  :sort '((title . :asc)) :amount 10)

;; Transactions
(fluxion.db:with-transaction ()
  (fluxion.db:insert "articles" '(("title" . "A")))
  (fluxion.db:insert "articles" '(("title" . "B"))))
```

### Relational extension

`fluxion/rdb` adds join support and raw SQL:

```lisp
(ql:quickload :fluxion/rdb)

(rdb:join :inner "users" "orders"
  :on (:= users._id orders.user_id)
  :fields '(users.name orders.total)
  :sort '((orders.total . :desc)))

;; Raw SQL escape hatch
(rdb:sql "SELECT count(*) AS n FROM users WHERE role = ?" "admin")
```

### Session persistence

`fluxion/session-db` persists sessions to the database so they survive server restarts:

```lisp
(ql:quickload '(:fluxion/db-sqlite :fluxion/session-db))

(let* ((backend (fluxion.db.sqlite:make-sqlite-backend :database "app.db"))
       (store (fluxion.session.db:make-db-session-store backend)))
  (fluxion.db:connect backend)
  (fluxion.server:store-setup store)
  (fluxion.server:make-fluxion-app :session-store store))
```

Select `:session-persistence :automatic` to restore at startup, save after
request dispatch and expire stale records. The default is manual. See
the [session guide](GUIDE.md#session-persistence) for lifecycle details.

### Reactive queries

Load `fluxion/db-reactive` alongside your chosen driver. A query returns
a disposable Lattice cell. Each matching commit refreshes it once, and
equal results suppress downstream updates. Use collection names for SQL
or attribute keywords for native Kairos transactions. Other connections
and processes need an explicit change signal.
See [reactive queries](GUIDE.md#reactive-queries) for a working example.

### Native temporal storage

`fluxion/db-kairos` integrates [Kairos](https://github.com/parenworks/kairos)
with the database transaction and after-commit protocol. Use Datalog, not
the relational collection API. See [the example](GUIDE.md#kairos).
Kairos is optional and licensed AGPL-3.0-or-later. Review its licence
before distributing or hosting a combined application.

## Ban System

`fluxion/ban` provides IP-based access control with database persistence:

```lisp
(ql:quickload :fluxion/ban)
(fluxion.ban:setup)

(fluxion.ban:jail "10.0.0.5" :duration 3600 :reason "brute force")
(fluxion.ban:banned-p "10.0.0.5")  ; => T
(fluxion.ban:jail-time "10.0.0.5") ; => seconds remaining
(fluxion.ban:release "10.0.0.5")

;; As middleware (rejects banned IPs with 403)
(add-middleware app (fluxion.ban:make-ban-middleware) :name :bans)
```

## Rate Limiting (Per-Resource)

The core framework includes a global token-bucket rate limiter middleware. `fluxion/rate` adds named, per-resource limits with per-client tracking:

```lisp
(ql:quickload :fluxion/rate)

;; Define a limit: 5 login attempts per 60 seconds, keyed by IP
(fluxion.rate:define-limit :login
  :window 60 :max-requests 5
  :key-fn #'fluxion.rate:client-ip)

;; Use in a handler
(fluxion.rate:with-limitation (:login env)
  (handle-login-request ...))
;; Returns 429 Too Many Requests when exceeded

;; Check remaining without consuming
(fluxion.rate:left :login env)  ; => 3
```

## Routing

For multi-page apps, use the built-in router instead of a single page-handler lambda. Routes support path parameters, per-route guards, and method filtering.

```lisp
(let ((r (fluxion.server:make-router)))

  ;; Static path
  (fluxion.server:add-route r :get "/"
    (lambda (app session env &key params)
      (declare (ignore app env params))
      (list 200 '(:content-type "text/html")
            (list (render-home session)))))

  ;; Path parameters
  (fluxion.server:add-route r :get "/users/:id"
    (lambda (app session env &key params)
      (declare (ignore app env))
      (let ((user-id (cdr (assoc :id params))))
        (list 200 '(:content-type "text/html")
              (list (render-user session user-id))))))

  ;; Protected route with auth guard
  (fluxion.server:add-route r :get "/admin"
    (lambda (app session env &key params)
      (declare (ignore app env params))
      (list 200 '(:content-type "text/html")
            (list (render-admin session))))
    :guard (lambda (session)
             (fluxion.server:require-role session :admin)))

  ;; Pass the router to start
  (fluxion.server:start app (fluxion.server:router-handler r)))
```

The `defroute` macro is a shorthand for `add-route` with an inline lambda:

```lisp
(fluxion.server:defroute r :get "/about" (app session env &key params)
  (declare (ignore app env params))
  (list 200 '(:content-type "text/html") (list "<h1>About</h1>")))
```

Path parameters use `:name` syntax in the pattern. The extracted values are strings in the params alist with keyword keys. Routes are matched in registration order and the first match wins.

## Server Push (Persistent SSE)

Every browser automatically opens an EventSource connection to `/sse`. The server holds it open and can push updates at any time. No user interaction needed.

### Pushing from server code

```lisp
;; Push a single event
(fluxion.server:push-event session
  (fluxion.events:make-patch-event "#clock" new-html :mode "morph"))

;; Push multiple events
(fluxion.server:push-events session events)

;; Re-render a component and push the patch
(fluxion.server:push-component-patch session my-component)
```

For pages with frequent small patches, [compact patch streams](GUIDE.md#compact-patch-streams)
can combine the updates and cursor in one event. Enable this per page
after rebuilding the client. The default event format remains unchanged.

### Example: live clock

In the [counter](examples/counter.lisp), the ticker writes the current time
to one shared cell. Each mounted clock subscribes once:

```lisp
(defmethod fx:component-mounted ((clock server-clock) session)
  (fx:make-effect (list *time-source*)
                  (lambda (now)
                    (setf (fx:cell-value (clock-cell clock)) now)
                    (fx:push-component-patch session clock))
                  :owner clock))
```

The browser receives the SSE event and morphs the clock element. No polling, no WebSocket setup, no client code.

### Connection Recovery

The client reconnects automatically. To also repair missed changes, opt
in to a fresh render of a public session component:

```lisp
(fx:register-component-factory app "counter"
  (lambda () (make-instance 'counter)) :recover t)
```

For private components use an authorization predicate instead. Only
register roots whose full HTML the session may receive. Reconciliation
restores state, not a history of events. A lost POST response never causes
an automatic resubmission. See [recovery and drafts](GUIDE.md#recovery-and-drafts).

The client uses exponential backoff with jitter:

- **First retry** at ~1 second
- **Doubles each attempt** up to a 30 second cap
- **Jitter** prevents multiple tabs from reconnecting in sync
- **Visual banner** shows connection status (amber while reconnecting, green flash on success)
- **Manual reconnect** button appears after 50 failed attempts
- **Backoff resets** when the browser processes the synchronization frame

Rebuild `fluxion.js` with the server. Behind a reverse proxy (Caddy, nginx),
make sure SSE responses are not buffered and query strings reach the app.

## DOM Morphing

When the server sends a patch, the client does not replace the entire element with `innerHTML`. Instead it walks the old and new DOM trees node-by-node:

- Matching elements get their attributes synced (only the ones that differ).
- Text nodes are updated in place.
- Children are added or removed as needed.
- The focused input is left alone so the user's cursor position and selection are preserved.

This is what makes `data-on-input` viable for live-as-you-type updates. Each keystroke triggers a server round-trip, the server re-renders, and the morph applies the diff without disrupting the user.

## Lattice: Reactive Engine

Fluxion's reactive layer is called Lattice (package `fluxion.cells`, aliased as `fluxion.lattice`).

To explain an edit, use `fx:with-reactive-trace` around it on the calling
thread. `fx:trace-events` returns event records and `fx:trace-dot` produces
a Graphviz diagram. The [worked example](LATTICE.org#reactive-traces)
follows unequal paths to one join without recording application values.

### Cells

Hold a value and notify watchers when it changes.

```lisp
(let ((count (fluxion.cells:make-cell 0 :name "count")))
  (fluxion.cells:watch count
    (lambda (new old)
      (format t "changed: ~A -> ~A~%" old new)))
  (setf (fluxion.cells:cell-value count) 1))
;; prints: changed: 0 -> 1
```

### Computed Cells

Derive their value from other cells. Dependencies are tracked automatically. Just read cells inside the thunk and Lattice figures out the graph.

```lisp
(let* ((count (fluxion.cells:make-cell 5))
       (label (fluxion.cells:make-computed
               (lambda ()
                 (format nil "Count is ~D" (fluxion.cells:cell-value count))))))
  (fluxion.cells:cell-value label))
;; => "Count is 5"
;; Changing count automatically recomputes label.
```

### Propagators

Propagators connect inputs to outputs automatically. Exact rational arithmetic
avoids rounding in reversible conversions but does not guarantee convergence.
For conflicting edits or iterative cycles, use an explicit
[constraint network](LATTICE.org#explicit-constraint-networks) instead.

```lisp
(let ((celsius    (fluxion.cells:make-cell 0))
      (fahrenheit (fluxion.cells:make-cell 32)))
  (fluxion.cells:make-propagator
   :inputs (list celsius)
   :fn (lambda (c) (+ (* c 9/5) 32))
   :outputs (list fahrenheit))
  (fluxion.cells:make-propagator
   :inputs (list fahrenheit)
   :fn (lambda (f) (* (- f 32) 5/9))
   :outputs (list celsius))
  (setf (fluxion.cells:cell-value celsius) 100)
  (fluxion.cells:cell-value fahrenheit))
;; => 212
```

### Transactions (glitch-free propagation)

In a dependency diamond (A feeds B and C, both feed D), plain immediate
delivery can cause D to see one new input and one stale input. Single cell
writes now settle the graph automatically before returning.

Use `with-transaction` around related source writes. The outermost transaction
marks affected paths before running computed cells. It visits them in discovery
order and settles pending inputs on demand, including after a branch switch.
An unchanged intermediate value does not force its descendants to run.

For the deeper diamond in [issue #1](https://github.com/parenworks/Fluxion/issues/1),
`A -> B -> D -> F` and `A -> C -> E -> F`, the join F runs once with both new
inputs. This also holds if the left path is shorter, even `A -> F`. Sorting
only the cells already queued at the start of a round would miss that case.

```lisp
(let* ((a (fluxion.cells:make-cell 1))
       (b (fluxion.cells:make-computed
           (lambda () (* 10 (fluxion.cells:cell-value a)))))
       (c (fluxion.cells:make-computed
           (lambda () (+ 100 (fluxion.cells:cell-value a)))))
       (d (fluxion.cells:make-computed
           (lambda () (list (fluxion.cells:cell-value b)
                            (fluxion.cells:cell-value c))))))
  ;; Implicit transaction: D sees (20 102) once.
  (setf (fluxion.cells:cell-value a) 2)
  (fluxion.cells:with-transaction
    (setf (fluxion.cells:cell-value a) 99)
    (setf (fluxion.cells:cell-value a) 3))
  (fluxion.cells:cell-value d)) ; (30 103), no intermediate patch
```

Transactions nest. Source writes are visible inside the body, but derived
values may still be old until the outermost body returns. This is batching,
not rollback. Validate inputs before writing and keep computed thunks and
render methods free of side effects.

Ordinary watchers receive `(final-value original-value)` once per settled
round, or no call for a net-zero change. Multi-input propagators are queued
once per round. Feedback writes may require additional rounds, bounded by
`fluxion.cells:*max-propagation-rounds*`. Acyclic computed graphs do not
spend one round per level. Connected slots sharing a component and patch mode
produce a single patch after feedback settles. Code that needs the old
intermediate notifications can dynamically bind
`fluxion.cells:*implicit-transactions*` to `nil` during migration.

### Effects

Use `watch` to participate in feedback. Use `make-effect` for work that
needs the final values after feedback and rendering, outside the graph lock.

```lisp
(let* ((price (fx:make-cell 5))
       (quantity (fx:make-cell 2))
       (owner (fx:make-resource-scope)))
  (unwind-protect
       (progn
         (fx:make-effect (list price quantity)
                         (lambda (p q) (format t "Total: ~D~%" (* p q)))
                         :owner owner)
         (fx:with-transaction
           (setf (fx:cell-value price) 8
                 (fx:cell-value quantity) 3))) ; prints Total: 24 once
    (fx:dispose owner)))
```

The [live clock](examples/counter.lisp) uses a shared source to push time
to independent session graphs. Each component owns one subscription across
reconnects. `tools/test-browser` checks both backends and verifies that no
clock subscriptions remain after stop.

### Thread Safety

Each graph has its own lock. Existing code uses one shared graph. For
independent users, start with `(fluxion:make-fluxion-app :reactive-scope :session)`
and create cells in component factories. See the [counter](examples/counter.lisp).
Reads and writes follow a cell's owner. Explicit transactions and
`with-cell-lock` use the selected graph, so a background worker must select it:

```lisp
;; This is safe from any thread:
(setf (fluxion.cells:cell-value my-cell) new-value)

;; Transactions hold the lock for their entire scope:
(fluxion:with-graph ((fluxion:graph-of a))
  (fluxion:with-transaction
    (setf (fluxion:cell-value a) 1)
    (setf (fluxion:cell-value b) 2)))

;; For read-modify-write patterns, use with-cell-lock:
(fluxion:with-graph ((fluxion:graph-of counter))
  (fluxion:with-cell-lock
    (incf (fluxion:cell-value counter))))
```

Cells in one batch must belong to the same graph. Entering another graph
while holding a lock signals `fluxion:graph-mismatch`. To share information,
read an immutable snapshot first, then publish it in the other graph.
See the [thread safety guide](GUIDE.md#thread-safety).

### Connecting cells to components

```lisp
(fluxion.cells:connect my-cell my-component)
```

When the cell's value changes, the connected component is automatically re-rendered and patched. With `defcomponent`, cell slots are connected for you.

## SSE Protocol

Events are sent as standard SSE with JSON payloads:

```text
event: fluxion-patch
data: {"selector":"#my-widget","mode":"morph","fragment":"<div id='my-widget'>...</div>"}

event: fluxion-remove
data: {"selector":"#old-element"}

event: fluxion-append
data: {"selector":"#list","fragment":"<li>New entry</li>"}

event: fluxion-prepend
data: {"selector":"#list","fragment":"<li>First entry</li>"}

event: fluxion-signals
data: {"signals":{"count":42,"status":"ready"}}

event: fluxion-script
data: {"script":"fluxionShowError('Something went wrong')"}

event: fluxion-redirect
data: {"url":"/other-page"}
```

Action responses (POST to `/action/...`) return these events in the response body. Server-push events come over the persistent `/sse` connection.

## Supported `data-*` Attributes

| Attribute | Description |
| --- | --- |
| `data-on-click="/path"` | POST to path on click |
| `data-on-submit="/path"` | POST form data on submit |
| `data-on-change="/path"` | POST on blur/change (input, select, checkbox). Sends `value` or `checked` |
| `data-on-input="/path"` | POST on every keystroke. Sends `value`. Works well with DOM morphing |
| `data-on-keydown="/path"` | POST on keydown. Sends `value`. Combine with `data-key` to filter |
| `data-key="Enter"` | Only fire `data-on-keydown` for this key |
| `data-param-foo="bar"` | Include `foo: "bar"` in the POST body. Works with any `data-on-*` |
| `data-confirm="Sure?"` | Show a confirmation dialog before executing a click action |
| `data-disable-during-request` | Disable the element while the POST is in flight. Re-enables on response |
| `data-debounce="50"` | Throttle `data-on-input` events to fire at most once per N milliseconds |
| `data-bind="signal-name"` | Two-way bind input value to a client-side signal |
| `data-text="$signal-name"` | Display signal value as text content |

## Form Validation

Fluxion includes server-side form validation with automatic error feedback via SSE.

```lisp
(fluxion.components:defaction signup-form :submit (c params)
  (let ((result (fluxion.validation:validate params
                  (list (list "username" (fluxion.validation:required)
                                         (fluxion.validation:min-length 3))
                        (list "email"    (fluxion.validation:required)
                                         (fluxion.validation:email))
                        (list "password" (fluxion.validation:required)
                                         (fluxion.validation:min-length 8))))))
    (if (fluxion.validation:valid-p result)
        (progn
          ;; Process the valid form...
          nil)
        ;; Send error patches to the DOM
        (fluxion.validation:validation-error-events result))))
```

In your HTML, place empty error spans next to each field:

```html
<input name="username" data-on-change="/action/signup/submit" />
<span id="error-username"></span>
```

The default selector pattern is `#error-{field-name}`. Pass `:selector-fn` to `validation-error-events` to customise it.

Built-in validators: `required`, `min-length`, `max-length`, `matches-pattern`, `email`, `integer-string`, `number-string`, `one-of`, `predicate`, `confirmed`. All accept an optional custom error message as their last argument.

## Error Handling

Server-side action errors are caught and sent back as `fluxion-script` events that display an error toast in the browser. The toast auto-dismisses after 8 seconds. You can trigger one manually from server code:

```lisp
(fluxion.server:push-event session
  (fluxion.events:make-script-event "fluxionShowError('Something broke')"))
```

## Dirty Tracking

Components track whether they need re-rendering. `defaction` marks the component dirty before the body runs. `patch-component` compares new HTML against the cached version and skips the event if nothing changed.

```lisp
(fluxion.components:patch-component my-component)           ; skips if unchanged
(fluxion.components:patch-component my-component :force t)   ; always sends
(fluxion.components:mark-dirty my-component)                 ; manual dirty flag
```

## API Reference

See [API.md](API.md) for the complete API reference covering all exported symbols.

## Deployment

See [DEPLOYMENT.md](DEPLOYMENT.md) for production deployment with Caddy, nginx, systemd, and SSE configuration.

## Implementation Compatibility

| Implementation | Status | Notes |
| --- | --- | --- |
| **SBCL** | Full support (primary) | Woo and Hunchentoot backends both work. Used for development and production. |
| **CCL** (Clozure CL) | Supported | All unit tests pass (365 checks). See CCL limitations below. |
| **ECL** | Not supported | Serapeum (transitive dependency) fails to compile on ECL due to type system incompatibility. |

### CCL limitations

**Woo backend**: Works correctly for normal production use (single long-lived server). However, starting and stopping multiple Woo servers within the same process (e.g. in test harnesses) triggers a libev assertion failure:

```text
ev_signal_start: "a signal must not be attached to two different loops"
```

This occurs because libev's signal watchers are process-global. When Woo stops one event loop and starts another, the signal registration from the previous loop conflicts with the new one. Woo does not fully clean up its libev signal state on shutdown.

**Workaround**: Use `:hunchentoot` backend on CCL if you need to start/stop servers repeatedly (e.g. integration tests, hot reload). For production deployment with a single server instance, Woo on CCL works fine.

**Hunchentoot backend**: Works perfectly on CCL with no known issues.

**Binary images**: Use `ccl:save-application` instead of `sb-ext:save-lisp-and-die`:

```lisp
(ccl:save-application "my-app"
  :toplevel-function (lambda ()
                       (my-app:start :port 5000)
                       (loop (sleep 3600)))
  :prepend-kernel t)
```

### ECL status

ECL 26.3.27 cannot compile serapeum (a transitive dependency via hunchentoot and clack). The failure is in serapeum's `hash-tables.lisp` where the `ASSURE` type-checking macro calls `SI::EXPAND-DEFTYPE` with the wrong number of arguments. This is an ECL/serapeum incompatibility that would need to be resolved upstream. Since all web server backends depend on serapeum transitively, Fluxion cannot currently run on ECL.

## Dependencies

Core framework:

- [Spinneret](https://github.com/ruricolist/spinneret) - HTML generation
- [Alexandria](https://gitlab.common-lisp.net/alexandria/alexandria) - utilities
- [Clack](https://github.com/fukamachi/clack) / [Woo](https://github.com/fukamachi/woo) / [Hunchentoot](https://edicl.github.io/hunchentoot/) - web server (Woo default)
- [cl-json](https://cl-json.common-lisp.dev/) - JSON encoding/decoding
- [Parenscript](https://common-lisp.net/project/parenscript/) - Lisp-to-JavaScript compiler
- [Babel](https://github.com/cl-babel/babel) - charset encoding
- [Bordeaux Threads](https://sionescu.github.io/bordeaux-threads/) - threading
- [Ironclad](https://github.com/sharplispers/ironclad) - `ironclad/core` for session IDs and CSRF tokens; the account system loads full Ironclad for password hashing
- [CL-PPCRE](https://edicl.github.io/cl-ppcre/) - regular expressions (for validation)

Database backends (optional):

- [cl-sqlite](https://github.com/dmitryvk/cl-sqlite) - SQLite3 FFI bindings (for fluxion/db-sqlite)
- [Postmodern](https://marijnhaverbeke.nl/postmodern/) - PostgreSQL client (for fluxion/db-pg)

## Roadmap

- **v0.1** - manual actions and HTML patches
- **v0.2** - dirty tracking, sessions, defaction, data-* attributes
- **v0.3** - reactive cells with watchers
- **v0.4** - computed cells with automatic dependency tracking
- **v0.5** - Lattice: propagator-inspired reactive engine
- **v0.6** - DOM morphing, defcomponent, persistent SSE server-push
- **v0.7** - CSRF protection, test suite, authentication, routing, form validation
- **v0.8** - glitch-free transactions, height-based topological scheduling
- **v0.9** - thread-safe cell graph, concurrent writer support
- **v1.0** - Woo backend, health endpoint, request logging, SSE stress testing, GUIDE.md
- **v1.1** - non-blocking SSE (threaded writer), DOM morph fixes (clone-node, value property sync), umbrella package
- **v1.2** - middleware system, convergence safety (iteration cap, rational guard), CCL support
- **v1.3** - database abstraction layer (SQLite + PostgreSQL), query DSL, data model, relational joins, raw SQL
- **v1.4** - session persistence, user/account system, authentication interface, ban system, granular rate limiting (current)

## Licence

MIT - see [LICENSE](LICENSE).
