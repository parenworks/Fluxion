# Deploying Fluxion

This guide covers deploying a Fluxion application behind a reverse proxy. Fluxion uses Server-Sent Events (SSE) for persistent push connections, which requires specific proxy configuration to work correctly.

## Architecture

```text
Browser <---> Reverse Proxy (nginx/Caddy) <---> Fluxion (Woo on port 5000)
                  |
             TLS termination
             Static caching
             SSE passthrough
```

The reverse proxy handles TLS, serves cached static files, and forwards requests to Woo (or Hunchentoot). The critical thing is that SSE connections on `/sse` must be passed through without buffering.

Woo uses a fixed pool to prepare SSE updates, and each socket stays on its
own event loop. Hunchentoot holds a request thread for each stream until
it ends. Budget additional capacity for ordinary HTTP actions.

On Woo the worker formats events and hands each chunk back to the socket's
libev loop with `ev_async_send`. Only the loop calls the Clack writer.
Test a sequence of patches, not just the first one: an initial write can
reach the browser even if the writer then fails. `tools/test-browser`
exercises both backends, reloads two independent sessions and checks cleanup.

On Linux/SBCL, when Clack's Hunchentoot adapter binds its accepted client
socket, Fluxion sets `TCP_NODELAY` on that connection. Separate short writes
for headers and body can otherwise stall behind delayed acknowledgements on
HTTP/1.1 keep-alive. Other acceptors in the Lisp image are unaffected.
Check small actions on **reused** connections when changing handlers or
upgrading Clack. See the [loopback baseline](BENCHMARKS.md); repeat behind
your proxy before choosing a backend or sizing the service.

## Connection Capacity

Set limits per app at construction. This Hunchentoot example allows 64
streams with 32 request threads left for actions, health checks, keep-alive
connections and overlapping reconnects. These numbers illustrate the
relationships, not a production recommendation.

```lisp
(fx:make-fluxion-app :server :hunchentoot
                     :max-streams 64 :max-thread-count 96
                     :max-accept-count 128 :listen-backlog 256)
```

- `:max-streams` defaults to `nil` (no Fluxion limit); zero disables live
  streams. Excess streams receive HTTP 503 with `Retry-After: 1`. The browser
  runtime uses its own reconnect backoff. A session replacing its own
  stream can reconnect at capacity. Allow room for old sockets to drain.
- Hunchentoot needs both worker settings or neither. `:max-accept-count`
  must exceed `:max-thread-count`; the stream limit must be below the
  worker count. Defaults on the tested version are 120 accepted and 100
  processing. Admission runs **after** the backend accepts a request.
  It cannot guarantee availability if ordinary clients occupy all workers.
- `:listen-backlog` requests a positive TCP listen queue length (Woo accepts
  at most 128). The kernel can cap it. With an explicit Hunchentoot backlog
  Fluxion builds the Clack acceptor directly and starts it synchronously.
  Retest the adapter on Clack upgrades. Omit this setting for backend defaults.
- Woo shares `:woo-stream-workers` (default 2) across the app. This is
  independent of `:woo-http-workers`, which opts into multiple Woo request
  loops. Do not enable concurrent request execution without checking
  application thread safety. A stream still needs a socket, watchers,
  buffers and a bounded queue; check both server and proxy FD limits.

Woo allows one batch per stream in preparation or awaiting write completion.
While a socket is backlogged, updates stay in its 1,024-event queue.
Recovery-aware clients get a fresh snapshot of opted-in roots after
overflow, not replay. A batch still undrained after 15 seconds is disconnected
at the next timer check (normally within five more seconds). The shared
dispatcher holds at most 4,096 pending jobs; saturation ends the affected
stream rather than blocking the publisher. Neither limit is a byte quota:
cap application payload sizes separately. Never use SSE as durable storage.

## Building for Production

```lisp
;; Load and start your app (Woo is the default backend)
(ql:quickload :my-fluxion-app)
(my-app:start :port 5000)

;; Or explicitly choose a backend
(my-app:start :port 5000 :server :woo)        ; production (default)
(my-app:start :port 5000 :server :hunchentoot) ; debugging
```

For a standalone binary:

Verify the image with the build tree and compilation cache unavailable.
Check the resolved configuration and data paths under the service user.
Exercise login, static assets, repeated SSE delivery and SIGTERM with
clients attached. Woo installs process signal watchers; if the enclosing
application must own SIGTERM, test Hunchentoot as an alternative. Merely
saving an image with a sleep loop does not implement graceful shutdown.

### SBCL

Build the browser asset in a separate Lisp process with
`(fluxion.client:build-client :output-path #p"dist/static/fluxion.js")`.
In a fresh build process, load the application and the chosen transport,
not `fluxion/client` or the examples. Save **before** opening a database,
creating sessions or starting worker threads. At restart, read service
configuration, connect to the database, create the app with an explicit
`:static-dir` and start the listener. Avoid ASDF-relative paths at runtime
if the deployment won't contain the checkout.

```lisp
(sb-ext:save-lisp-and-die "my-app"
  :toplevel (lambda ()
              (my-app:start :port 5000)
              (loop (sleep 3600)))
  :executable t)
```

An executable includes the SBCL runtime, not all native dependencies or
static files. A separate core instead needs a matching SBCL runtime.
Check the dynamic libraries on the target host, including those loaded
at runtime through CFFI. Compression (`:compression t` on a supporting
SBCL) optimises file size, not necessarily startup or RAM. Compare the
[board measurements](BENCHMARKS.md#p32e-production-images) before choosing.
The [image fixture](tools/compare/save-board.lisp) also tries clearing
ASDF registrations; avoid this in applications that need runtime system
discovery. It is not required to run without the source tree.

### CCL

```lisp
(ccl:save-application "my-app"
  :toplevel-function (lambda ()
                       (my-app:start :port 5000)
                       (loop (sleep 3600)))
  :prepend-kernel t)
```

Note: On CCL with the Woo backend, avoid starting and stopping multiple servers in the same process (see README for details). For production deployment with a single server instance, Woo on CCL works fine. Alternatively, use `:server :hunchentoot`.

Build with `fluxion` or `fluxion/woo` for Woo. A Hunchentoot-only image
should depend on `fluxion/hunchentoot` instead, not on the umbrella or
examples. It needs no libev. `fluxion/client`, `fluxion/auth`,
`fluxion/api` and `fluxion/session-db` select neither listener. Applications
that formerly relied on the umbrella to bundle Hunchentoot must now
declare it explicitly before saving an image. Verify startup and `/health`
without the source tree or compiler cache.

For Woo on Debian and Ubuntu:

```bash
# Debian/Ubuntu
sudo apt install libev-dev
```

Run it as a systemd service (see below).

## Caddy

Caddy is the simplest option. It handles TLS automatically via Let's Encrypt and has sane defaults for proxying.

### Caddyfile

```caddy
myapp.example.com {
    reverse_proxy localhost:5000

    # Static files - let Caddy cache them
    @static path /static/*
    handle @static {
        reverse_proxy localhost:5000
        header Cache-Control "public, max-age=31536000, immutable"
    }
}
```

Caddy proxies SSE correctly out of the box with no extra configuration. It does not buffer streaming responses by default, so `/sse` connections work immediately.

### With explicit flush control

If you want to be explicit about SSE handling:

```caddy
myapp.example.com {
    reverse_proxy localhost:5000 {
        flush_interval -1
    }

    @static path /static/*
    handle @static {
        reverse_proxy localhost:5000
        header Cache-Control "public, max-age=31536000, immutable"
    }
}
```

`flush_interval -1` tells Caddy to flush response bytes immediately (streaming mode). This is already the default for responses with `Content-Type: text/event-stream`, but setting it explicitly covers all cases.

### Caddy as a systemd service

Caddy installs its own systemd unit if you use the package manager. Otherwise:

```ini
[Unit]
Description=Caddy
After=network.target

[Service]
ExecStart=/usr/bin/caddy run --config /etc/caddy/Caddyfile
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

## nginx

nginx requires explicit SSE configuration because it buffers proxy responses by default.

### Site config

```nginx
upstream fluxion {
    server 127.0.0.1:5000;
    keepalive 64;
}

server {
    listen 443 ssl http2;
    server_name myapp.example.com;

    ssl_certificate     /etc/letsencrypt/live/myapp.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/myapp.example.com/privkey.pem;

    # Static files
    location /static/ {
        proxy_pass http://fluxion;
        expires max;
        add_header Cache-Control "public, immutable";
    }

    # SSE endpoint - must disable buffering
    location /sse {
        proxy_pass http://fluxion;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        # Critical for SSE
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 86400s;
        proxy_send_timeout 86400s;

        # Do not gzip SSE
        gzip off;
    }

    # Everything else
    location / {
        proxy_pass http://fluxion;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}

server {
    listen 80;
    server_name myapp.example.com;
    return 301 https://$host$request_uri;
}
```

### Key SSE settings explained

- **`proxy_buffering off`** - nginx buffers proxy responses by default. SSE events will be held until the buffer fills, which means the browser sees nothing for long periods. This must be off for `/sse`.
- **`proxy_cache off`** - SSE responses must not be cached.
- **`proxy_read_timeout 86400s`** - the SSE connection is long-lived. Without this, nginx closes it after 60 seconds. Set to 24 hours.
- **`proxy_http_version 1.1` + `Connection ""`** - use HTTP/1.1 with persistent upstream connections. Required for keepalive to the Hunchentoot backend.
- **`gzip off`** - gzip buffering breaks SSE streaming. The events are small so compression gains are negligible.

## systemd Service

Run your Fluxion app as a managed service:

```ini
[Unit]
Description=Fluxion App
After=network.target

[Service]
Type=simple
User=www-data
WorkingDirectory=/opt/myapp
ExecStart=/opt/myapp/my-app
Restart=always
RestartSec=5
Environment=HOME=/opt/myapp

[Install]
WantedBy=multi-user.target
```

```bash
sudo cp myapp.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable myapp
sudo systemctl start myapp
```

## Session Configuration

For production, tune session settings:

```lisp
(fluxion.server:make-fluxion-app
 :port 5000
 :server :woo             ; default, libev event loop
 :session-ttl 3600        ; 1 hour idle timeout
 :reaper-interval 60      ; check every minute
 :request-log t           ; structured request logging (default)
 :static-dir "/opt/myapp/static/")
```

The session reaper runs in a background thread and removes expired sessions automatically.
Use `:reactive-scope :session` for independent per-session components.
This removes graph lock contention between those sessions, not contention
in the web server or database. It does not distribute state across processes.

## Database Setup

If your application uses `fluxion/db`, configure the database at startup.

### SQLite (file-backed)

```lisp
(ql:quickload :fluxion/db-sqlite)
(fluxion.db:connect
  (fluxion.db.sqlite:make-sqlite-backend :database "/var/data/app.db"))
```

For production, ensure the database directory is writable and backed up regularly. SQLite supports concurrent readers but serializes writes, so it works well for moderate traffic.

### PostgreSQL

```lisp
(ql:quickload :fluxion/db-pg)
(fluxion.db:connect
  (fluxion.db.pg:make-pg-backend
    :database "myapp"
    :host "localhost"
    :user "myuser"
    :password "secret"))
```

For production, use environment variables for credentials:

```lisp
(fluxion.db:connect
  (fluxion.db.pg:make-pg-backend
    :database (uiop:getenv "DB_NAME")
    :host (uiop:getenv "DB_HOST")
    :user (uiop:getenv "DB_USER")
    :password (uiop:getenv "DB_PASSWORD")))
```

### Table setup

If your application uses `fluxion/user` or `fluxion/ban`, call their setup functions at startup. These are idempotent:

```lisp
(fluxion.user:setup)  ; creates users, fields, permissions tables
(fluxion.ban:setup)   ; creates bans table
```

## Session Persistence

By default, sessions live in memory. Use `fluxion/session-db` for production deployments where sessions must survive restarts:

```lisp
(ql:quickload :fluxion/session-db)

(let* ((backend (fluxion.db.sqlite:make-sqlite-backend :database "/var/data/app.db"))
       (store (fluxion.session.db:make-db-session-store backend)))
  (fluxion.db:connect backend)
  (fluxion.server:store-setup store)  ; creates sessions table
  (let ((app (fluxion.server:make-fluxion-app
               :port 5000 :session-store store)))
    ;; Restore sessions from the previous run
    (fluxion.session.db:restore-sessions app store)
    (fluxion.server:start app handler)))
```

Periodic garbage collection removes expired sessions from the database. Run this on a timer or at startup:

```lisp
(fluxion.server:gc-sessions store 3600)  ; expire sessions older than 1 hour
```

With session persistence, the CSRF mismatch problem described in Troubleshooting is eliminated - sessions survive restarts and clients keep working.

## Health Endpoint

Every Fluxion app exposes `GET /health` automatically. No session or authentication required.

```bash
curl http://localhost:5000/health
```

```json
{
  "status": "ok",
  "uptime_seconds": 3661,
  "uptime_human": "0d 1h 1m 1s",
  "sessions": 42,
  "sse_connections": 38,
  "sse_admitted": 38,
  "sse_limit": 64,
  "sse_available": 26,
  "sse_peak": 41,
  "sse_rejected": 2,
  "sse_overflows": 0,
  "woo_stream_workers": 2,
  "sse_write_stalls": 1,
  "sse_write_timeouts": 0,
  "sse_dispatch_full": 0,
  "server": "woo",
  "port": 5000
}
```

`fluxion.server:app-capacity` returns the same capacity fields in Lisp.
Optional limits are absent when unset. `sse_connections` counts published
session queues; `sse_admitted` includes reservations during setup. Counters
and peak values last for the app object's lifetime. A full stream budget
does not make the liveness check fail. Alert on low `sse_available` and
increases in `sse_rejected` or `sse_overflows` (overflowed batches, not
individual dropped events). Woo reports partial writes, stalled writes
closed by timeout and dispatch queue saturation separately. Protect this
endpoint at the proxy if operational data should not be public.

Use this for:

- **Load balancer health checks** (nginx `proxy_pass` with health check, Caddy `lb_policy`, etc.)
- **Container orchestration** (Docker `HEALTHCHECK`, Kubernetes liveness/readiness probes)
- **Monitoring dashboards** (poll `/health` and alert on non-200 or high session counts)

## Request Logging

Every request is logged to `*standard-output*` by default:

```text
[2026-04-22 19:32:10] GET / 200 2.3ms
[2026-04-22 19:32:10] POST /action/counter/increment 200 0.8ms
[2026-04-22 19:32:10] GET /health 200 0.1ms
```

SSE streaming connections are not logged (they return a callback, not a status code). Pipe stdout to a log file or log aggregator in production.

Disable with `:request-log nil` if you handle logging elsewhere.

## Checklist

- [ ] Include the selected adapter at build time; make libev available for Woo
- [ ] Build the client runtime: `(fluxion.client:build-client)`
- [ ] Set appropriate `:session-ttl` for your use case
- [ ] Pass `:csrf-token` to `render-page` in all page handlers
- [ ] Reverse proxy disables buffering for `/sse`
- [ ] Reverse proxy sets a long read timeout for `/sse`
- [ ] Static files served with cache headers
- [ ] TLS configured (Let's Encrypt or your own certs)
- [ ] Application runs as a systemd service with `Restart=always`
- [ ] Health check configured: `curl http://localhost:5000/health`
- [ ] Request logs piped to a file or log aggregator
- [ ] Deploy the matching generated `fluxion.js` and invalidate cached old copies.
- [ ] Preserve `/sse` query strings, session cookies and `X-Fluxion-Revision` through the proxy.
- [ ] Verify repeated patches, then disconnect, change server state and confirm opted-in roots catch up without a reload.
- [ ] Database configured (if using fluxion/db) with appropriate credentials
- [ ] Database file/directory writable and backed up (SQLite) or connection pool configured (PostgreSQL)
- [ ] `fluxion.user:setup` and `fluxion.ban:setup` called at startup (if using those systems)
- [ ] Session persistence configured (if sessions must survive restarts)
- [ ] Session garbage collection scheduled

## Troubleshooting

### SSE events not arriving

1. Check that `proxy_buffering off` is set for `/sse` in nginx. Caddy does not have this problem.
2. Check that `proxy_read_timeout` is long enough. A 60s timeout will kill the SSE connection silently.
3. Look at the browser's Network tab. The `/sse` request should show as "pending" with `Content-Type: text/event-stream`.

### Session cookie not set

The session cookie is `HttpOnly` and `SameSite=Lax`. If your proxy rewrites the origin, make sure the `Host` header is forwarded correctly.

### CSRF token mismatch after deploy

If you restart the server, all in-memory sessions are lost. Clients with stale session cookies will get new sessions with new CSRF tokens, but their page still has the old token in the meta tag. The next POST will fail with 403. The client should detect this and reload the page. For a smoother experience, consider a full page reload on 403 in your error handler.

### High memory with many SSE connections

Each SSE connection holds an event queue. A healthy stream refreshes the
session even when idle, so a shorter `:session-ttl` alone does not bound
active streams. Monitor thread count, queue pressure and disconnected
session expiry separately.
