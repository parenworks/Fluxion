# A shared task board in four stacks

This is a latency comparison, not a capacity test. Each implementation
shows the same twelve tasks, twelve toggle buttons, revision and open
count. Each click increments one task's edit count in SQLite, reads the
ordered rows once and updates every viewer. Odd counts mean done. The sum
of all counts is the revision. The database, not the browser, determines
the result.

| Fixture | Update path |
| --- | --- |
| [Fluxion](board.lisp) | Woo, per-session components, shared Lattice cell, owned effects and SSE patches |
| [htmx](hypermedia.cjs) | Node HTTP, htmx 2.0.11 and SSE extension 2.2.4, HTML swap |
| [Datastar](hypermedia.cjs) | The same Node HTTP server, Datastar 1.0.5, SSE element patch |
| [Phoenix LiveView](live.exs) | Bandit, a SQLite GenServer, Phoenix PubSub, HEEx and WebSocket diffs |

htmx and Datastar are client libraries, not standalone servers. Results
include their chosen Node backend. All four fixtures serialize writes,
use independent browser contexts with session cookies and CSRF checks,
and use the same [schema](board.sql), WAL mode and FULL synchronous setting.
SQLite files live in private tmpfs. This exercises commit and readback but
**not** persistent disk latency or survival of a power failure. The same
visible payload does not imply identical wire bytes. In particular,
LiveView can send changed values instead of a full HTML fragment.

## Reproduce

Use Linux with bubblewrap, Chromium, SBCL, Node 26, Bash and offline ASDF
dependencies for `fluxion`, `fluxion/client` and `fluxion/db-sqlite`.
Use an ASDF registry pointing at this checkout. The default command can
be replaced with a local SBCL launcher as arguments to `tools/benchmark-compare`.
LiveView needs Elixir, Erlang, Mix, Hex, rebar3, make, a C compiler and
SQLite development headers. The reference run used Elixir 1.18.4, OTP
27.3.4.4, Phoenix 1.8.19, LiveView 1.2.18 and Bandit 1.16.0. See
[mix.lock](mix.lock) for the full dependency set.

Prepare dependencies once from the repository root, outside `/tmp`.
JavaScript assets are pinned and verified before running. The live trials
do not contact a CDN or a package registry.

```bash
tools/compare/fetch-assets
(
  cd tools/compare
  npm install --no-save --no-package-lock --ignore-scripts playwright-core@1.66.0
  export MIX_ENV=prod
  mix deps.get --check-locked
  EXQLITE_USE_SYSTEM=1 EXQLITE_USE_CFLAGS=-I/usr/include \
    EXQLITE_USE_LDFLAGS=-lsqlite3 mix compile
)
tools/benchmark-compare > /tmp/board-results.jsonl
node tools/compare/report.cjs /tmp/board-results.jsonl
```

Set `CHROMIUM` if the binary is not `/usr/bin/chromium`. Playwright can
also be provided via `NODE_PATH`. The Elixir fixture uses two BEAM schedulers
by default. To check just the two Lisp and Node paths without Elixir, for
example:

```bash
STACKS="fluxion htmx" VIEWERS=2 ROUNDS=1 WARMUP=3 SAMPLES=5 \
  tools/benchmark-compare > /tmp/board-smoke.jsonl
node tools/compare/report.cjs /tmp/board-smoke.jsonl
```

Run the wrapper, not the fixtures directly. Every trial uses fresh server
and Chromium processes, a private network namespace and a new database.
Only the temporary filesystem is writable. The fixtures are intentionally
small, loopback-only programs, not deployable services. For instance the
Node session map has no expiry and its streams assume fast local readers.

## Targeted rendering experiment

Compare the original Fluxion board with `fluxion-targeted` on the same
runtime. No Elixir installation or third-party browser assets are needed
for this pair. Use the same SBCL and Playwright setup as above.

```bash
STACKS="fluxion fluxion-targeted" tools/benchmark-compare > /tmp/regions.jsonl
node tools/compare/report.cjs /tmp/regions.jsonl
```

The control still morphs the entire board. The alternative compares the
previous and committed snapshots under the writer lock and constructs
one shared list of patches for the changed task labels and the summary,
in that order. All viewers see identical public labels. It does not cache
private HTML across sessions. Both paths read the same twelve SQLite
rows after every write. The comparison measures the combined change in
rendering, fan-out and payload, not the cost of a single queue wakeup.

After the normal checks, the targeted trial closes one viewer's EventSource
without closing its page. Two edits must leave that page stale. Reconnecting
must deliver a gap snapshot, then the next edit must send just the changed
row and summary selectors, in order. This additional probe is outside
the timing and resource windows. Initial and recovery snapshots include
the stable target IDs, so the extra markup is not free on reconnect.

## Compact stream comparison

`fluxion-compact` uses the same targeted board, client build and server
as `fluxion-targeted`. Only the page's stream opt-in differs. Both must
pass the same missed-edit probe. The last edit after recovery also checks
the selector order, patch modes and presence or absence of a compact
envelope. When compact, its cursor must match the one applied by the client.

Run all five configurations with each occupying each position once at
each viewer count. Use the same dependencies as the four-stack baseline.

```bash
STACKS="fluxion-targeted htmx fluxion-compact datastar liveview" ROUNDS=5 \
  tools/benchmark-compare > /tmp/compact.jsonl
node tools/compare/report.cjs /tmp/compact.jsonl
```

For only the two Fluxion paths, use `STACKS="fluxion-targeted fluxion-compact"`
and an even number of rounds. The timed board toggles fixed labels; it
does not measure keyed reordering. Use the separate
[keyed event probe](../keyed-payloads.lisp) for that encoding.

## Production image comparison

Run `tools/benchmark-images` from the project root, **not** the Lisp
fixture directly. This is a disposable SQLite board, not a release build.
Use the Linux setup above, SBCL with `:sb-core-compression`, and bubblewrap
support for nested user and PID namespaces. No Elixir or Node web server
assets are required. The runtime mounts assume the host's merged `/usr`
x86-64 library layout and matching native libraries. Set `FX_LIBEV` to an
absolute path to `libev.so.4` if it isn't in the system loader's paths.
Make it available to the Lisp build launcher too. Set `SBCL` to the
absolute path of the matching runtime if it isn't the `sbcl` on `PATH`.

```bash
tools/benchmark-images > /tmp/images.jsonl
node tools/compare/report.cjs /tmp/images.jsonl
ROUNDS=1 SAMPLES=1000 tools/benchmark-images > /tmp/images-long.jsonl
node tools/compare/report.cjs /tmp/images-long.jsonl
```

`VIEWERS` is one number (default 6). `ROUNDS=1 WARMUP=2 SAMPLES=4`
does a smoke run. The six-round default rotates the starting configuration
so every variant occupies each position once. All use the compact board.

| Variant | Startup path |
| --- | --- |
| `development` | Load Fluxion, client and SQLite through ASDF, load board source, generate JS |
| `prebuilt` | Load Woo adapter and SQLite through ASDF, load board source, use prebuilt JS |
| `core` | Matching SBCL runtime plus uncompressed application core |
| `executable` | Same application including the runtime |
| `compressed` | Executable with SBCL default compression |
| `clean` | Uncompressed executable after clearing ASDF configuration and registered systems |

The outer sandbox warms one FASL cache and builds all four images on
temporary storage. It uses a separate process to build `fluxion.js` so
Parenscript isn't loaded into the saved applications. Each trial has a
fresh network namespace, server, browser and database. The four image
variants run in a further sandbox with a fresh PID namespace, cleared
environment, system libraries, `/proc`, `/dev`, the selected artifact,
the JS asset and writable temporary storage. Only `core` gets a separate
SBCL runtime. No checkout, user home, Quicklisp or compiler cache is
mounted there. Image builds, prebuilt asset staging and browser launch
are outside the server startup timer. The images disappear on exit.

`profile.readyMs` runs from process spawn through the board's ready
message, including the extra sandbox launch for images. `healthMs` ends
after the memory sample and first successful JSON `/health` request.
`firstPageMs` is Chromium's request start to response end for the first
board HTML, not JavaScript execution or first paint. All viewer contexts
must have distinct CSRF tokens. The driver measures `initial`, `active`
and `collected` memory from the actual server PID (not bubblewrap).
`active` follows timed edits. A pipe command then forces a full GC and
confirms all sessions and streams are present. The subsequent concurrent
edits, rejoin, missed-update recovery and SQLite checks must still pass,
and closing the control pipe must stop the server with exit code zero.
This does not test process signals, user login or a disk-cold deployment.

## Scaling sweep

`tools/benchmark-scale` compares the **uncompressed production executable**
from the image exercise with the original three alternatives. Use the
combined image and baseline prerequisites above. The executable has its
own source-free sandbox but no extra health/GC probes in this comparison.
Nothing changes about how each implementation sends edits: the Node
fixtures send the entire board, Fluxion targets the summary and one fixed
label, and LiveView uses its own diffs. This tests these applications,
not the minimum possible traffic of each library.

```bash
tools/benchmark-scale > /tmp/scale.jsonl
node tools/compare/report.cjs /tmp/scale.jsonl
```

Default `TASKS="12 100 1000"`, `VIEWERS="2 6 12 24"`, `ROUNDS=2`,
`WARMUP=6`, `SAMPLES=48`. Each pair runs in reverse order; rotate the
first stack between cells. Each viewer edits at least twice per measured
window. The task strides 5, 37 and 373 are coprime to the board sizes.
The driver verifies every label after every edit, including the rows
outside the viewport. The rest of the baseline protocol applies, including
concurrent writers, fresh rejoin and all SQLite counters. Fluxion also
gets the same-page gap check. The first report column separates board
sizes; report validation expects the complete sweep. To reproduce a
subset pass the same `TASKS`, `VIEWERS` and `ROUNDS` to both commands.

## Keyed collection exercise

```bash
tools/benchmark-collections > /tmp/collections.jsonl
node tools/compare/report-collections.cjs /tmp/collections.jsonl
```

This is a **Fluxion-only** Woo fixture. No SQLite, no production image
or competitor ranking. Session-owned keyed views subscribe to one shared
public computed projection. Run with the same Node/Chromium and Lisp
setup as the basic board. `TASKS` defaults to `12 100 1000`, `VIEWERS`
to `2 6 24`, `CYCLES` to 10. Supply overrides to both commands.

Each cycle appends a new identity, moves it to the front, edits task 2,
removes the new row, filters to even IDs, sorts descending, restores the
odd IDs, then restores natural order. Discard one warm-up cycle. A browser
clock stamps the CSRF-protected fetch and an SSE listener registered
after the runtime stamps receipt after reconciliation. The harness checks
the revision, entire DOM order and text, and a distinct focused draft and
backwards selection in each context. Sizes are UTF-8 bytes of the
`fluxion-batch` **data** in each browser, not SSE framing or loopback
traffic. The report uses medians, not tail estimates from ten samples.

After timing, leave one page open with its stream closed. All remaining
contexts issue overlapping requests to increment the same row. Check
that every increment survives, then filter and sort while disconnected.
The absent page must recover via a gap snapshot, retain its draft and
accept the next edit. Stop the app and verify the source has no remaining
session subscriptions. These are serialised writes under contention,
not concurrent conflict resolution.

For the 1,000-record paging follow-up, compare the original exercise
with a 50-row window. Run the cohorts sequentially, not concurrently:

```bash
TASKS=1000 tools/benchmark-collections > /tmp/full.jsonl
TASKS=1000 node tools/compare/report-collections.cjs /tmp/full.jsonl
TASKS=1000 PAGE_SIZE=50 tools/benchmark-collections > /tmp/page.jsonl
TASKS=1000 PAGE_SIZE=50 node tools/compare/report-collections.cjs /tmp/page.jsonl
```

Paged cycles filter, unfilter and edit in ascending order. A filter fills
the page with later matches. Recovery misses edits and filtering, **not**
a descending sort that would remove the focused row. Ten next/previous
pairs then check that newly mounted rows do not inherit removed drafts.
`PAGE_SIZE` must be even, at least four and at most half the dataset.
The page is deliberately shared in this benchmark so every browser sees
the same revision. See [results and scope](../../BENCHMARKS.md#p32g-bounded-updates).

## Protocol

1. Run two and six viewers separately. Rotate stack order once per round
   for four rounds. Each stack occupies each position once at each level.
2. Connect every viewer and verify the initial state. Warm up with 15
   edits. Measure the next 100. Authors rotate and task IDs follow a
   fixed permutation. Vary the pause by 0 to 16 ms between edits so
   measurement is not always synchronised with the last animation frame.
3. Arm observers in every other page first. Timestamp immediately before
   calling the button's DOM `click()` in the author page. Use each page's
   `performance.timeOrigin + performance.now()` on the same host. Record
   the mutation that exposes the expected revision, then the first
   `requestAnimationFrame` callback after it. Verify the complete rendered
   board in every context before issuing another edit. This excludes input
   device latency. The frame callback is a rendering opportunity, not a
   measurement of display scanout.
4. Outside the timed window, dispatch two edits from different writers
   concurrently, check convergence, close one context, make two changes,
   and open a fresh context. Verify the missed state and one subsequent
   live edit. Compare SQLite's twelve counters directly with the independent
   driver model. A mismatch, timeout, page exception or unexpected HTTP
   error fails the trial. No failed sample is replaced with a retry.

## Reading the data

Each JSON line is one trial. `rows` holds per-edit latencies in milliseconds,
author first and remaining viewers in context order. The report pools
all measured edits per stack and viewer count and computes nearest-rank
p50 / p95 / p99. The last viewer is the maximum **within each edit** before
taking percentiles, not the maximum of the viewer percentiles.

The remaining columns are means across trials. Bytes are the change in
private loopback receive counters divided by edits, including both directions,
transport overhead and acknowledgements. CPU uses the server process's
user and system ticks, not Chromium or the driver. Its resolution is coarse
on short windows. RSS and OS thread counts are end-of-window samples, not
peaks. Rejoin includes new-context creation, navigation and connection,
not automatic network reconnection. `elapsedMs` includes pacing and driver
work and must not be interpreted as maximum throughput.

No authentication workflow, filtering, disk contention, proxy, WAN,
long soak, overloaded clients or durable outbox delivery is measured.
Do not extrapolate these numbers to a production deployment. Use the
[transport suite](../../BENCHMARKS.md) for Fluxion-specific load tests.
