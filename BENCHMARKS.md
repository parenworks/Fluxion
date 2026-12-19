# HTTP and streaming benchmarks

These are measurements of a small Fluxion application, not a framework
ranking or a production capacity guarantee. [Lattice](LATTICE.org) measures
reactive computation without sockets. This suite measures HTTP responses and
SSE frames read and validated by a separate process. [Chromium checks](tools/browser.cjs)
cover DOM behavior, not throughput.

## P3.2: shared task board

How long does it take for **every viewer** to see the correct board after
one person toggles a task? The [four implementations and protocol](tools/compare/README.md)
use the same twelve rows, single SQLite writer and browser assertions.
This is a local comparison of the specific stacks, not a framework ranking.

Four rounds per stack and viewer count, 15 warm-up edits then 100 timed
edits per trial. All 32 trials completed without a reported error: 3,200
measured edits and 12,800 checked viewer states. In each trial the clients
also converged after concurrent edits, a new viewer saw the two changes
made in its absence, and the final SQLite counters matched the driver.

Milliseconds are nearest-rank p50 / p95 / p99 over 400 edits per row.
For each edit, take the slowest viewer first. DOM measures the mutation
that exposed the correct revision. Frame measures the first animation
frame callback after that mutation, not painted pixels. Every viewer's
open count and twelve task labels must also match. Resource columns are
means across the four trials. Bytes include both directions on loopback.

| Viewers | Stack | Last DOM ms | Last frame ms | Bytes/edit | Server CPU ms/edit | Server RSS MiB |
| ---: | --- | --- | --- | ---: | ---: | ---: |
| 2 | Fluxion / Woo | 1.6 / 1.8 / 2.0 | 5.3 / 13.7 / 16.4 | 2,256 | 0.45 | 169.8 |
| 2 | htmx / Node | 1.8 / 2.3 / 2.6 | 9.9 / 17.2 / 18.0 | 1,894 | 0.50 | 65.0 |
| 2 | Datastar / Node | 1.7 / 2.0 / 2.2 | 5.0 / 13.6 / 14.3 | 1,909 | 0.53 | 64.7 |
| 2 | LiveView / Bandit | 1.1 / 1.4 / 1.6 | 5.1 / 13.4 / 13.8 | 657 | 1.17 | 115.8 |
| 6 | Fluxion / Woo | 1.6 / 2.0 / 2.1 | 5.2 / 14.5 / 17.2 | 4,617 | 0.57 | 172.0 |
| 6 | htmx / Node | 2.0 / 2.5 / 2.6 | 10.5 / 17.7 / 18.3 | 3,750 | 0.53 | 66.1 |
| 6 | Datastar / Node | 1.8 / 2.2 / 2.3 | 4.6 / 13.2 / 13.8 | 3,866 | 0.57 | 66.2 |
| 6 | LiveView / Bandit | 1.3 / 1.8 / 2.4 | 4.6 / 13.1 / 13.9 | 1,375 | 1.30 | 115.9 |

At six viewers the four DOM p95s span only 0.7 ms. In individual rounds
Fluxion's p95 ranged from 2.0 to 2.1 ms and LiveView's from 1.7 to 2.1 ms.
The difference is too small to infer a perceptible advantage. LiveView
sent the fewest bytes. Fluxion used about 3.4 times its traffic and had
the largest resident process, while LiveView used more server CPU per edit.
The Node fixtures had the smallest resident processes. RSS includes the
loaded runtimes, compiler state and dependencies, not just session data.
The Fluxion fixture sends a whole board fragment for one task change.
The next experiment compares smaller patch boundaries on the same transport.

Reference environment: Intel Core i7-13620H, Linux 7.3.6, Chromium
159.0.8154.58, Playwright 1.66.0, SBCL 2.6.11, Woo 20261129 snapshot,
Fluxion `7d24be4`, Node 26.15.0, Elixir 1.18.4 and OTP 27. SQLite used
the system library for Lisp and Elixir and Node's bundled library for
the hypermedia pair. Private tmpfs, local HTTP, one Chromium process
with isolated contexts, paced edits, no WAN or disk latency. The rejoin
check is a fresh page, not a test of automatic offline recovery. These
are neither saturation results nor production service targets.

[Raw trials](tools/compare/baseline.jsonl) include per-viewer times,
startup metadata, thread counts, resource deltas and rejoin timings.
Run `node tools/compare/report.cjs` to regenerate the extended table
without launching servers.

## P3.2a: targeted board updates

This paired experiment reruns the original full-board fixture and a
[targeted variant](tools/compare/board.lisp) on the same Fluxion revision.
Both use the same queue implementation, SQLite workload and loopback
environment. The targeted variant computes the public labels once per
commit and sends two `inner` patches per viewer: the changed task and
then the summary. Full snapshots still cover initial load and recovery.
No client or wire format change is required.

Four alternating rounds per viewer count, 15 warm-up and 100 timed edits
per trial. All 16 trials passed, covering 1,600 edits and 6,400 viewer
observations. Each targeted trial also closed a viewer's EventSource,
missed two edits, recovered the same page via a gap snapshot, and checked
the next two SSE selectors in order. These probes were not timed.

| Viewers | Patch | Last DOM ms (p50 / p95 / p99) | Last frame p95 ms | Bytes/edit | CPU ms/edit | RSS MiB |
| ---: | --- | --- | ---: | ---: | ---: | ---: |
| 2 | Full | 1.5 / 1.8 / 1.9 | 13.7 | 2,255 | 0.45 | 177.3 |
| 2 | Targeted | 1.4 / 1.7 / 1.8 | 13.4 | 1,786 | 0.40 | 177.3 |
| 6 | Full | 1.7 / 2.0 / 2.3 | 16.4 | 4,617 | 0.65 | 177.3 |
| 6 | Targeted | 1.5 / 1.8 / 2.3 | 13.7 | 3,212 | 0.58 | 177.3 |

Loopback traffic fell in every pair: 20.8% overall for two viewers and
30.4% for six. The six-viewer result remains above the exploratory 3,000
bytes/edit goal. Median and p95 DOM latency improved slightly in the
pooled samples, but one six-viewer round had a higher targeted p95.
There was no measurable RSS saving. Compare within this run, not against
the earlier four-stack baseline. The cost of a larger initial render with
stable IDs is outside this window, as are insertion, deletion and reorder.

[Reproduce the comparison](tools/compare/README.md#targeted-rendering-experiment)
or run `node tools/compare/report.cjs tools/compare/regions.jsonl` against
the [raw trials](tools/compare/regions.jsonl).

## P3.2b: keyed collection payloads

The [encoded event probe](tools/keyed-payloads.lisp) edits the first
label from `open` to `done`, then moves the first item to the end.
Compare the UTF-8 length of one `fluxion-keyed` SSE event with one
`fluxion-patch` morph of the same resulting collection. SBCL 2.6.11:

| Rows | Edit bytes | Rotation bytes | Full morph bytes |
| ---: | ---: | ---: | ---: |
| 12 | 127 | 137 | 721 |
| 100 | 127 | 578 | 5,211 |
| 1,000 | 127 | 5,979 | 52,913 |

The edit rendered one row; rotation rendered none. In the default format
structural changes send all keys. These are single event sizes, **not** loopback
traffic or timings. They exclude stream cursors, HTTP and TCP overhead.
The constant edit size here depends on using the same key and label in
each run. To reproduce from the project root with ASDF configured:

```lisp
(asdf:load-system "fluxion/web")
(load "tools/keyed-payloads.lisp")
```

## P3.2c: compact patch streams

The [five-configuration run](tools/compare/README.md#compact-stream-comparison)
uses the same twelve-row board, machine, runtimes, isolated loopback and
SQLite tmpfs as P3.2. The two Fluxion variants differ only in the page's
[compact stream opt-in](GUIDE.md#compact-patch-streams). Both send the
changed row and summary. Competitors use the original implementations.

Five rounds at each viewer count, rotating the starting configuration,
15 warm-up edits and 100 measured edits per trial. All 50 trials passed:
5,000 timed edits and 20,000 checked viewer states. Each row pools 500
edits, taking the slowest viewer per edit before computing percentiles.
Frame timing ends at a callback, not display scanout. Bytes are total
loopback traffic per edit, including requests and acknowledgements.

| Viewers | Stack | Last DOM ms (p50 / p95 / p99) | Last frame p95 ms | Bytes/edit | CPU ms/edit | RSS MiB |
| ---: | --- | --- | ---: | ---: | ---: | ---: |
| 2 | Fluxion targeted | 1.4 / 1.7 / 1.8 | 13.8 | 1,789 | 0.42 | 175.9 |
| 2 | htmx | 1.8 / 2.3 / 2.4 | 17.4 | 1,894 | 0.46 | 65.2 |
| 2 | Fluxion compact | 1.3 / 1.6 / 1.8 | 16.0 | 1,561 | 0.34 | 175.0 |
| 2 | Datastar | 1.7 / 2.1 / 2.2 | 13.4 | 1,908 | 0.54 | 64.7 |
| 2 | LiveView | 1.2 / 1.4 / 1.6 | 13.3 | 657 | 1.06 | 115.3 |
| 6 | Fluxion targeted | 1.5 / 1.8 / 2.7 | 14.6 | 3,212 | 0.62 | 176.1 |
| 6 | htmx | 2.0 / 2.5 / 2.7 | 17.8 | 3,738 | 0.46 | 66.3 |
| 6 | Fluxion compact | 1.5 / 1.8 / 2.1 | 13.0 | 2,504 | 0.44 | 176.0 |
| 6 | Datastar | 1.8 / 2.2 / 2.4 | 13.6 | 3,898 | 0.56 | 66.4 |
| 6 | LiveView | 1.4 / 1.7 / 2.3 | 13.5 | 1,375 | 1.36 | 116.8 |

Traffic fell in every Fluxion pair: 12.8% at two viewers and 22.0% at
six. The latter saves 708 bytes per edit and meets the exploratory
3,000-byte target. Six-viewer DOM p95 was unchanged. The frame p95 went
up for two viewers and down for six, so this is not evidence of uniformly
faster rendering. CPU tick resolution is coarse. LiveView still used the
least traffic and Fluxion had the highest RSS. This is a paced local
workload, not a capacity result or a production memory comparison.

Keyed reorders are **not** part of the timed board. The separate
[event probe](tools/keyed-payloads.lisp) produced compact edits of 103
bytes at all three sizes and rotations of 61, 61 and 62 bytes for 12,
100 and 1,000 rows. The 1,000-row rotation sends the moved key and index
instead of a 5,979-byte default keyed event. The compact size includes
its cursor, while the default event excludes the separate cursor.
Complex permutations can still require the complete key order.

Regenerate the extended table from [raw trials](tools/compare/compact.jsonl)
with `node tools/compare/report.cjs tools/compare/compact.jsonl`.

## P3.2d: memory and allocation

The [six-viewer compact board rerun](tools/compare/memory.jsonl) averaged
161.7 MiB server RSS, versus 176.0 MiB in the [earlier five trials](tools/compare/compact.jsonl).
Traffic remained 2,504 bytes/edit and last-viewer DOM p95 was 1.8 ms.
These are sequential runs, not interleaved pairs. The board uses fixed
targets, **not** keyed collections. It samples the running process without
forcing GC. Do not attribute the RSS difference to smaller keyed views or
treat it as a guaranteed saving.

### Startup

Linux x86-64, SBCL 2.6.11, same host as P3.2c. Medians of three fresh
processes per case, with compiled dependencies cached. The staged process
loads systems cumulatively in the order shown, collecting after each.
Rows include transitive dependencies not already loaded. The separate
application process loads Fluxion, the client and SQLite and builds the JS
without intermediate forced collections. No listener, database connection
or user session is present in either profile.

| Stage | Heap before change MiB | Heap after change MiB | New RSS pre/post GC MiB |
| --- | ---: | ---: | ---: |
| Bare SBCL, separate process | 27.12 | 27.12 | 44.62 / 120.79 |
| ASDF | 29.56 | 29.56 | 81.99 / 125.93 |
| Lattice | 32.43 | 32.43 | 126.61 / 126.63 |
| Spinneret | 41.32 | 41.30 | 127.13 / 128.39 |
| Core | 42.55 | 42.52 | 128.39 / 128.39 |
| Clack | 49.99 | 49.96 | 128.74 / 128.79 |
| Ironclad core | 50.00 | 49.97 | 128.79 / 128.81 |
| Web | 56.82 | 51.87 | 128.81 / 128.84 |
| Woo | 64.49 | 59.52 | 152.84 / 133.77 |
| SQLite adapter | 65.22 | 60.25 | 134.00 / 133.99 |
| Client | 66.79 | 61.81 | 134.01 / 134.04 |
| Application, separate process | 66.63 | 62.53 | 149.85 / 135.29 |

Heap is SBCL dynamic usage immediately after a full collection, not total
process memory. Even bare SBCL went from 30.60 to 27.12 MiB dynamic usage
while RSS **rose** about 76 MiB. A full GC can touch previously nonresident
core pages. RSS also includes native code and shared mappings. Application
post-GC RSS fell from 143.00 to 135.29 MiB, private pages from 108.71 to
101.13 MiB, and proportional set size from 115.08 to 107.49 MiB.

The web layer now depends on `ironclad/core`, which supplies the same
OS random source and hex encoding. No token generation code changed.
Optional systems such as user accounts still load full Ironclad. Expect
less benefit when those features or other dependencies load it anyway.

### Session and collection costs

The [workloads](tools/memory-workloads.lisp) use session graphs, warm each
registry to its measured size, reap it and run three mount/update/reap
cycles per process. Medians over nine cycles, against the preceding empty
post-GC baseline. Retained bytes are for the **whole mounted session**,
not just the changed row. Update allocation is `get-bytes-consed` per
viewer per change over 20 changes, excluding the explicit profiling GCs.
No sockets, database, SSE formatting or client DOM in these measurements.

| Scenario | Sessions | Retained B/session old / new | Allocated B/update old / new |
| --- | ---: | ---: | ---: |
| Empty, just mounted | 512 | 625 / 628 | - |
| One input, 32 computed cells and an effect, after edits | 256 | 18,016 / 18,013 | 5,625 / 5,695 |
| 12 rows, edit one label | 256 | 7,824 / 5,637 | 3,459 / 1,834 |
| 1,000 rows, just mounted | 64 | 535,868 / 220,962 | - |
| 1,000 rows, edit one label | 64 | 439,678 / 221,252 | 183,693 / 11,711 |
| 1,000 rows, fresh item lists per edit | 64 | 440,356 / 222,144 | 184,384 / 12,490 |
| 1,000 rows, rotate one position | 64 | 439,552 / 221,492 | 193,977 / 116,837 |

The public source is shared; each session retains its own view. The
fresh-input case copies the list tree once per source change, not once
per viewer. A stable-order edit now allocates 93.6% less at 1,000 rows.
CPU per viewer per edit fell from 194 to 25 microseconds, but initial
mount CPU rose from 1,170 to 1,241 microseconds. The vector still costs
O(n) to scan and copy. Reordering builds a temporary index. The fixture
uses short ASCII labels: rows requiring wide characters keep their full
representation. Different HTML, keys and dependency graphs change costs.

Each reaping pass checked session count and source subscriptions. The
largest absolute post-reap difference from the warmed baseline in the
new in-process cohorts was 3,712 bytes **across the whole cohort**.

### Real streams

The [socket run](tools/memory-streams.jsonl) uses the existing HTTP fixture
with per-session graphs, eight warm-up users then three cohorts of 64,
two reconnect waves each. Median post-GC heap difference from mounted
sessions to open streams: 4.73 KiB/stream on Woo and 39.52 KiB/stream on
Hunchentoot. This excludes kernel socket buffers and is not a native memory
budget. Each cohort drained to zero live streams and sessions. Post-reap
thread/descriptor counts were stable at 9/22 and 8/20 respectively.
Post-reap heap varied by 384 bytes on Woo and 7,808 bytes on Hunchentoot
across the three 64-user cohorts. This short run cannot exclude slow leaks.

### Reproduce

Run from the root with Linux `/proc`, bubblewrap, SBCL, Node and offline
ASDF sources. The board also needs the [browser setup](tools/compare/README.md).
Pass a local Lisp launcher to the wrappers if necessary. The bare case
always starts `$SBCL` (default `sbcl`) without init files or ASDF.

```bash
tools/benchmark-memory > /tmp/memory.jsonl
SCOPES=session LEVELS=8,64,64,64 WINDOW=1 WAVES=2 tools/benchmark-http > /tmp/streams.jsonl
node tools/report-memory.cjs tools/memory-before.jsonl /tmp/memory.jsonl /tmp/streams.jsonl
STACKS=fluxion-compact VIEWERS=6 ROUNDS=5 tools/benchmark-compare > /tmp/board.jsonl
node tools/compare/report.cjs /tmp/board.jsonl
```

`node tools/report-memory.cjs` checks the committed [before](tools/memory-before.jsonl)
and [after](tools/memory-after.jsonl) profiles plus the stream samples.
To regenerate the control, run the same three profiler files (`benchmark-memory`,
`memory-profile.lisp`, `memory-workloads.lisp`) in a separate checkout of
`0576bb4`. `before` and `after` arrays within **each** JSON record mean
before/after the explicit GC: dynamic bytes, RSS KiB, PSS KiB and private
clean + dirty KiB. `allocated` is bytes, `cpuUs` and `gcUs` are microseconds
for the operation, not including sampling or the explicit collection.

## P3.2e: production images

**Use the uncompressed executable as the default for this board.** It
needs no source checkout or separate SBCL installation. The compressed
executable is much smaller on disk but starts more slowly and uses more
resident memory. Clearing ASDF state saves little here and can break
applications that do runtime system discovery.

The [image comparison](tools/compare/README.md#production-image-comparison)
uses the compact task board on SBCL 2.6.11, Linux x86-64, the same host
and Chromium as P3.2d. Each of six variants ran in all six positions,
with an isolated server, browser, database and loopback per trial.
Six viewers, 15 warm-up edits and 100 measured edits per trial: 3,600
edits and 21,600 verified viewer observations. **All 36 trials passed**,
including concurrent writes, fresh rejoin, recovery from a missed pair of
edits, the next compact patch, SQLite counters and clean pipe-driven exit.

### File size and startup

Medians in milliseconds from [raw trials](tools/compare/images.jsonl).
Ready is the server's message; health includes sampling its memory and
issuing a checked HTTP request. First HTML is the network portion of
the first Chromium page navigation after that probe, not time from spawn.
Image sizes exclude the common 34,881-byte JS file and native libraries.
The separate core also needs the matching 1,999,128-byte SBCL runtime.

| Variant | Image MiB | Ready ms | Health ms | First HTML ms |
| --- | ---: | ---: | ---: | ---: |
| Development | - | 997.2 | 1,017.5 | 9.7 |
| Prebuilt JS, minimal ASDF | - | 922.2 | 942.4 | 11.6 |
| Saved core | 126.73 | 50.8 | 73.3 | 12.0 |
| Executable | 128.66 | 50.5 | 72.3 | 12.1 |
| Compressed executable | 19.20 | 125.9 | 146.8 | 9.9 |
| Executable, ASDF state cleared | 128.54 | 51.1 | 73.7 | 12.7 |

This measures process startup from warm files, not building the images
or reading them from cold disk. The controls share a primed compiler
cache. The four packaged variants include starting a second bubblewrap
sandbox without the source tree, compiler cache or Quicklisp. They load
prebuilt JavaScript and open a new SQLite database only at runtime.
`prebuilt` also omits loading the Parenscript system, so its difference
from `development` is not just JS generation time.

### Memory and update costs

Median server memory in MiB: immediately after ready, after measured
edits with all six streams open, then after a forced full GC with those
same streams open. The last column pools last-viewer DOM latencies from
600 timed edits per variant. Every trial used 2,504 bytes/edit rounded.

| Variant | RSS initial / active / GC | PSS initial / active / GC | Heap after GC | DOM p95 ms |
| --- | ---: | ---: | ---: | ---: |
| Development | 140.2 / 146.4 / 140.1 | 110.1 / 117.0 / 110.8 | 62.2 | 1.8 |
| Prebuilt JS, minimal ASDF | 154.8 / 140.1 / 140.0 | 125.4 / 110.7 / 110.6 | 61.6 | 1.8 |
| Saved core | 90.1 / 119.4 / 133.0 | 84.8 / 114.0 / 127.6 | 51.1 | 1.8 |
| Executable | 90.1 / 119.7 / 133.0 | 85.1 / 114.7 / 128.0 | 51.1 | 1.7 |
| Compressed executable | 147.3 / 147.8 / 148.6 | 142.2 / 142.7 / 143.6 | 51.1 | 1.7 |
| Executable, ASDF state cleared | 89.5 / 119.0 / 133.6 | 84.5 / 114.0 / 128.5 | 50.3 | 1.8 |

Compare against **this run's** control rather than the earlier 161.7 MiB
figure: the compiler cache, fixture startup and health probe differ.
Active RSS dropped 26.7 MiB for the executable, but PSS dropped just
2.3 MiB and private pages rose from 110.4 to 114.2 MiB. After GC the
executable had lower RSS but higher PSS than development. The saved
artifacts have their own mappings; proportional accounting depends on
what other processes share. Do not turn an RSS difference into an
estimate of physical RAM saved across deployments.

### Does 120 MiB hold up?

**No.** All six uncompressed executable trials ended the 100-edit window
below 120 MiB RSS, but one was within 0.03 MiB of the threshold. A
[separate 1,000-edit check](tools/compare/images-long.jsonl) ran all six
variants once, without any explicit GC until after the timed window.
The executable reached 123.6 MiB compared with 154.9 MiB for development.
Even the ASDF-cleared executable reached 122.9 MiB. After forced GC the
ordinary executable measured 132.9 MiB. These are samples, not peaks.

All six longer trials passed (6,000 edits, 36,000 viewer observations).
The executable and development control both measured 1.8 ms last-viewer
DOM p95, 0.39 ms server CPU/edit and 2,517 bytes/edit. This follow-up
checks sensitivity to edit count; one run is neither a repeatable timing
comparison nor a long-duration soak. Do not set a 120 MiB service limit
from the shorter result.

## P3.2g: bounded updates

These are **Fluxion-only** experiments. They do not rerun the four
framework comparison or measure production capacity.

### Large fragments

```bash
SERVERS=woo SCOPES=session LEVELS=16 WINDOW=1 WAVES=1 \
  FX_FRAGMENT_PROBE=1 FX_SLOW_READER=1 tools/benchmark-http
```

Compare the [original runtime](tools/fragments-before.jsonl) at `b2728d5`
with the [chunked runtime](tools/fragments-after.jsonl) using the same
probe. For the baseline, use the new `tools/http-fixture.lisp` and
`tools/benchmark-http.cjs` with the older runtime. Only the later samples
include PSS and private memory. Three rounds, full GC before each sample,
one actual SSE reader among 16 streams. Verify all 8,388,608 characters
and the following cursor; mixed text includes quotes, line breaks and
Greek lambda. Allocation includes constructing the Lisp fragment. Elapsed
time includes Node reading, parsing and comparing the result.

| Median | Plain before | Plain after | Mixed before | Mixed after |
| --- | ---: | ---: | ---: | ---: |
| Allocated B | 320,780,752 | 100,877,472 | 320,114,416 | 101,439,648 |
| Elapsed ms | 443.77 | 381.10 | 435.84 | 388.57 |
| GC ms | 22.19 | 1.50 | 6.42 | 1.63 |

Woo now streams common JSON objects into UTF-8 chunks rather than
building intermediate JSON, SSE and batch strings. Writes of at most
16,384 characters keep Woo from repeatedly copying a multi-megabyte
tail on partial writes. A formatter prepares a complete batch before
delivery. There is **no total byte cap** on a batch or an application
fragment. RSS sampled after the separate slow-reader exercise, before
reaping, went from 514.6 to 263.4 MiB; these samples are not peaks.
One early combined run did not provoke a partial write on the already
warmed probe socket. Use different readers for content and backpressure.

### Restoring filtered rows

The browser adopts detached template nodes instead of cloning each
new row and scans bulk incoming controls together. No hidden-row cache.
[Full list](tools/compare/restoration.jsonl) and [50-row page](tools/compare/paging.jsonl),
1,000 records, ten observations per action. Median time in ms until
the last browser's post-reconciliation listener, not a paint timestamp:

| Action | Changed rows | JSON B/viewer | 2 viewers | 6 viewers | 24 viewers |
| --- | ---: | ---: | ---: | ---: | ---: |
| Clear filter, full | 500 | 29,308 | 30.75 | 25.95 | 28.05 |
| Clear filter, page | 25 | 1,381 | 1.75 | 2.05 | 5.25 |
| Next page | 50 | 2,528 | 1.75 | 2.20 | 7.20 |
| Previous page | 50 | 2,551 | 1.70 | 2.00 | 6.75 |

Full restoration previously measured 30.15, 24.05 and 51.70 ms.
Only the 24-viewer run improved; these small samples do not establish
a general latency gain. Paging **changes the work**: a smaller visible
set, ascending order rather than descending, and only 25 replacements.
All 390 operations and 4,160 viewer observations passed, plus contested
edits and gap recovery. When row 2 remains mounted its draft, focus and
selection survive. Navigating away deliberately unmounts it. Returning
creates a fresh input. See [commands](tools/compare/README.md#keyed-collection-exercise).

### Ten-minute endurance

```bash
SERVERS=woo SCOPES=session LEVELS=256 FX_MAX_STREAMS=256 WINDOW=4 \
  WAVES=3 SOAK=600 FX_SLOW_READER=1 tools/benchmark-http
```

[Raw run](tools/endurance-http.jsonl): 60 windows, 600.198 seconds,
20,314,531 verified in-memory actions and 1,564,672 verified deliveries.
Eight active request clients; 256 SSE streams, nine threads and 286
descriptors in every window. Delivery p95 ranged from 2.363 to 4.188 ms.
Sampled RSS 145.1-153.3 MiB, PSS 114.9-124.6 MiB and private pages
110.3-118.4 MiB. GC used 15.45 seconds. After full GC the dynamic heap
went from 68,152,432 to 68,188,912 bytes (+36,480). This is a finite
retention check, not proof of leak freedom.

Three reconnect waves passed. An extra stream received 503. A stalled
reader recovered via overflow sync and a second stall timed out in
18.86 s with 510 verified deliveries to 255 peers. Streams drained
in 104.88 ms. RSS was 222.0 MiB before reap and 138.3 MiB after reap
and full GC. Zero sessions, streams and active writers; nine threads
and 22 descriptors, matching the pre-stream baseline.

## P3.2f: expanded benchmarks

### Production board sweep

The [matched sweep](tools/compare/README.md#scaling-sweep) ran the
uncompressed Fluxion executable against the original htmx, Datastar and
LiveView fixtures. Same host and toolchain as P3.2e. Each size/viewer
combination ran twice per application in opposite orders: six warm-ups
and 48 timed edits per trial. All [96 trials](tools/compare/scale.jsonl)
passed, with 4,608 measured edits and 50,688 verified viewer observations.
Every context authored at least two timed edits. The independent model
checked every label and summary on every edit and every SQLite counter
after contention and rejoin.

Each cell below is **last-viewer DOM p95 in ms / mean loopback bytes per
edit**. The percentile uses 96 edits, taking the slowest viewer on each.
It is not a paint timestamp. Bytes include all viewers and both directions.

| Tasks | Viewers | Fluxion | htmx | Datastar | LiveView |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 12 | 2 | 1.7 / 1,550 | 2.3 / 1,894 | 2.2 / 1,908 | 1.6 / 657 |
| 12 | 6 | 1.8 / 2,499 | 3.1 / 3,770 | 2.4 / 3,897 | 1.9 / 1,374 |
| 12 | 12 | 3.2 / 3,878 | 4.5 / 6,567 | 3.8 / 6,884 | 4.4 / 2,462 |
| 12 | 24 | 4.8 / 6,635 | 7.4 / 12,113 | 5.3 / 12,768 | 6.7 / 4,734 |
| 100 | 2 | 1.9 / 1,566 | 3.0 / 5,770 | 2.4 / 5,787 | 2.7 / 663 |
| 100 | 6 | 1.8 / 2,513 | 3.6 / 15,409 | 2.7 / 15,538 | 3.2 / 1,390 |
| 100 | 12 | 2.6 / 3,905 | 6.0 / 29,821 | 5.5 / 30,138 | 6.9 / 2,505 |
| 100 | 24 | 6.0 / 6,689 | 17.3 / 58,620 | 7.5 / 59,268 | 12.4 / 5,018 |
| 1,000 | 2 | 2.1 / 1,555 | 11.4 / 47,229 | 5.3 / 47,258 | 13.3 / 673 |
| 1,000 | 6 | 2.2 / 2,532 | 14.7 / 139,641 | 6.1 / 139,796 | 19.9 / 1,502 |
| 1,000 | 12 | 3.3 / 3,955 | 30.1 / 278,258 | 9.8 / 278,584 | 32.9 / 2,849 |
| 1,000 | 24 | 9.1 / 6,784 | 78.1 / 555,493 | 27.8 / 556,160 | 87.9 / 5,428 |

At 24 viewers, going from 12 to 1,000 rows increased Fluxion traffic by
2.2%, but last-viewer p95 nearly doubled. LiveView used the fewest bytes
in all 12 cells. The Node fixtures used the least server RSS: at the
largest size htmx measured 73.3 MiB and Datastar 73.7 MiB, against 164.8
MiB for Fluxion and 224.2 MiB for LiveView. Server CPU/edit in that cell
was 1.25, 1.15, 0.83 and 26.04 ms respectively (coarse process ticks).

These numbers compare **specific update strategies**. Fluxion shares two
public targeted patches across sessions, LiveView renders a comprehension
per viewer, and both Node fixtures broadcast full HTML. Neither full-board
transmission nor these latency results are inherent to those libraries.
The compact path is for fixed labels, not the dynamic keyed workload.
The browser, driver and server compete on one machine. Two trials per
configuration, paced edits and a temporary SQLite filesystem do not
establish a ranking, WAN latency or deployment capacity. Regenerate the
extended table with `node tools/compare/report.cjs tools/compare/scale.jsonl`.

### Dynamic collections (Fluxion only)

The [keyed exercise](tools/compare/README.md#keyed-collection-exercise)
instead uses a computed in-memory projection and one keyed view per
session. It is **not** a second comparative board. At 12, 100 and 1,000
rows with 2, 6 and 24 viewers, discard one cycle then run ten eight-step
cycles per trial. The [nine trials](tools/compare/collections.jsonl)
checked 720 timed operations and 7,680 viewer states. Every step verified
row order, text, revision, input identity, focus, backwards selection and
a distinct unsent draft in each browser.

At 1,000 initial rows, median last-viewer time in ms from browser fetch
to the listener after reconciliation, **not** frame time. Sizes here
are median UTF-8 JSON bytes per viewer at 24 viewers, excluding SSE
framing, HTTP and TCP. Do not compare these sizes with loopback totals.

| Action | Row fragments | JSON B | 2 viewers | 6 viewers | 24 viewers |
| --- | ---: | ---: | ---: | ---: | ---: |
| Append | 1 | 86 | 2.30 | 3.45 | 12.35 |
| Move last to first | 0 | 35 | 2.10 | 4.05 | 12.15 |
| Edit one label | 1 | 118 | 1.40 | 1.85 | 5.40 |
| Delete first | 0 | 36 | 2.25 | 3.65 | 13.25 |
| Keep even IDs | 0 | 2,974 | 2.90 | 4.85 | 17.10 |
| Sort remaining IDs descending | 0 | 2,974 | 2.35 | 3.20 | 9.70 |
| Restore odd IDs | 500 | 29,308 | 30.15 | 24.05 | 51.70 |
| Restore natural order | 0 | 5,919 | 3.70 | 4.90 | 23.10 |

A short message does not imply a cheap browser operation. Reordering
still scans the collection. Clearing the filter recreates the removed
rows; at 24 viewers its median rose from 4.90 ms for 12 initial rows to
8.50 ms for 100 and 51.70 ms for 1,000. For large views consider paging
the source before rendering. Ten observations per action do not support
tail estimates or a reliable ordering of nearby timings.

Outside timing, one stream closed while every other viewer incremented
the same row. In the largest cohort the disconnected page missed 23
writes, filtering and sorting. Its gap snapshot restored the current
view without losing the draft and the next live edit succeeded. Each
trial also verified that stopping released the projection subscriptions.
Run `node tools/compare/report-collections.cjs` for all nine cohorts.

### Paced action load (Fluxion only)

This [transport probe](tools/scale-http.jsonl) uses the in-memory
session meter, **not** the SQLite board or Chromium. Default Woo request
loop, two stream formatters, 256 connected sessions, four Node driver
threads. Each rate has one four-second window on the same warmed server.
Each slot targets one session in rotation. Skip a busy session instead
of queuing another request. Count a slot as late if the driver misses
the next turn for that session or the end of the window. Never count a
skipped slot as a success or an HTTP rejection. Check the response and
counter of every sent action, then verify a broadcast on every stream
between windows.

```bash
SERVERS=woo SCOPES=session LEVELS=256 FX_MAX_STREAMS=256 WINDOW=4 WAVES=3 \
  FX_RATES=1000,5000,10000,20000,30000,40000,60000 SOAK=120 \
  FX_SLOW_READER=1 tools/benchmark-http
```

`FX_RATES` is optional, runs at the largest level and requires that
level to divide evenly across `DRIVERS` (default four). Both p95 columns
are in ms for completed requests only. Scheduled latency includes driver
delay. Busy and late are counts for the entire window, not per second.

| Scheduled/s | Completed/s | Busy | Late | Sent p95 | Scheduled p95 |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 1,000 | 0 | 0 | 0.441 | 1.401 |
| 5,000 | 4,998 | 0 | 2 | 0.559 | 1.581 |
| 10,000 | 9,996 | 0 | 10 | 1.439 | 2.359 |
| 20,000 | 19,843 | 519 | 13 | 6.083 | 6.779 |
| 30,000 | 29,139 | 3,339 | 5 | 7.274 | 7.963 |
| 40,000 | 30,863 | 36,464 | 13 | 8.278 | 9.044 |
| 60,000 | 29,853 | 120,485 | 14 | 9.388 | 10.199 |

The 256-client workload levelled off near 30,000 completed actions/s.
At 60,000 scheduled/s the driver skipped over half its slots, almost all
because a previous request was still outstanding. Server CPU reached
about one core. This is a limit of this client/server configuration, not
a service capacity estimate. The client, scheduling jitter and one
in-flight request per session all affect it.

### Sustained traffic and slow readers

In the same run, eight active sessions made **3,885,023** checked actions
over 120.04 seconds while all 256 streams received **313,088** checked
patch/cursor pairs. This phase has fewer active HTTP clients than the
rate sweep and uses closed-loop requests. The twelve ten-second windows
had recipient p95s of 3.031 to 4.477 ms. Full-GC heap rose by 6,912
bytes across the cohort from the start to end of this phase, with nine
threads and 534 file descriptors at both samples. This is a short check
for accumulating state, not evidence of leak freedom.

The 257th stream received the expected 503 while existing clients could
still act. An intentionally paused reader recovered from queue overflow
with a snapshot. On a second stall it surrendered its slot after 15.6 s.
Both peer broadcasts reached all 255 other clients. The test uses two
artificial 8 MiB fragments; do not size buffers from the quiet samples
alone. RSS sampled after disconnect and before reap was **402.6 MiB**
versus **144.1 MiB** after reap and full GC. These are samples, not a
peak or attribution of every page to an individual connection. After
108.85 ms of drain and the subsequent reap, sessions, streams and writers
were zero, with nine threads and 22 descriptors as before stream startup.

## Transport scalability

The original [P1.4 measurements](tools/http-baseline.jsonl) below predate
shared Woo formatters. The [transport windows](tools/transport-baseline.jsonl)
include `pool-before` (before the encoding change), `pool-single`,
`pool-multi`, `scale-256` (Hunchentoot admission), slow-reader, endurance
and proxy runs. Older records without `transport` used direct loopback.
Use the new transport settings rather than the historical Hunchentoot
overrides. All figures are individual local trials
with the same host and dependency versions as P1.4, not production limits.

### Reproduce the transport probes

Use the [same prerequisites](#reproduce) as the baseline. These options
apply to the isolated fixture, not the machine's server settings.

```bash
# Compare default and parallel request loops, two SSE workers in both cases.
SERVERS=woo SCOPES=session LEVELS=64,256 WINDOW=4 FX_MAX_STREAMS=256 tools/benchmark-http
SERVERS=woo SCOPES=session LEVELS=64,256 WINDOW=4 FX_MAX_STREAMS=256 FX_HTTP_WORKERS=4 tools/benchmark-http

# No global Hunchentoot overrides. Leave headroom for simultaneous replacements.
SERVERS=hunchentoot SCOPES=session LEVELS=256 WINDOW=4 SOAK=20 \
  FX_MAX_STREAMS=256 FX_BACKLOG=512 FX_THREADS=576 FX_ACCEPTS=640 tools/benchmark-http

# Deliberately stall a reader, resume, then let a second stall time out.
SERVERS=woo SCOPES=session LEVELS=4 WINDOW=1 WAVES=1 FX_MAX_STREAMS=4 \
  FX_STREAM_WORKERS=1 FX_SLOW_READER=1 tools/benchmark-http

# Five-minute mixed traffic: eight active action clients, 1,024 live streams.
SERVERS=woo SCOPES=session LEVELS=1024 WINDOW=3 WAVES=3 SOAK=300 \
  FX_MAX_STREAMS=1024 FX_HTTP_WORKERS=4 tools/benchmark-http

# Optional Caddy + OpenSSL: verified TLS to a private loopback reverse proxy.
FX_CADDY=/path/to/caddy SCOPES=session LEVELS=16 WINDOW=2 WAVES=3 \
  FX_MAX_STREAMS=16 SOAK=20 tools/benchmark-http
```

When the level equals `FX_MAX_STREAMS`, the driver adds one more session
after timed phases. It must see a deliberate 503 and `Retry-After` for the
extra stream, then make verified actions and read health while full. This
expected refusal is distinct from an unexpected 503 in a measured phase.
Counters are checked after reconnect and drain. `streamWorkers` counts
shared formatters, `writers` counts legacy per-stream threads (now zero).

### Woo results

Session graphs, four-second windows. The parallel configuration uses four
HTTP loops in addition to the acceptor. Both configurations use two shared
formatting workers. CPU costs, latency distributions and counts are in the
recorded windows.

| HTTP loops | Clients | GET/s | Actions/s | Action p99 ms | Deliveries/s | Delivery p99 ms | Server threads with streams |
|---|---:|---:|---:|---:|---:|---:|---:|
| Default | 64 | 108,664 | 37,241 | 4.276 | 112,247 | 1.107 | 9 |
| Four | 64 | 161,728 | 81,059 | 2.681 | 95,174 | 1.162 | 13 |
| Default | 256 | 96,099 | 34,136 | 11.444 | 120,427 | 3.889 | 9 |
| Four | 256 | 155,451 | 82,500 | 10.068 | 90,876 | 4.391 | 13 |

At 256 clients the default Woo path previously needed 263 threads. The
pool removes that linear cost. Four request loops increased action
throughput but consumed more CPU and delivered fewer broadcast recipients
per second. The HTTP driver was itself close to four CPUs for some GET
windows. Parallel HTTP is opt-in; benchmark the actual request mix.

At 64 clients on default Woo, writing events into one output stream and
avoiding JSON line copies reduced measured allocation per delivery from
8,509 to 6,285 bytes in the pooled fixture. Allocation per action changed
from 21,171 to 20,671 bytes. These are process-wide deltas divided by
verified counts, not isolated encoder measurements.

### Five minutes at 1,024 streams

With four Woo HTTP loops, two formatters and eight active action clients,
all 30 mixed windows held 1,024 streams, 13 total server threads and 1,062
file descriptors. The driver verified 13,986,130 actions (46,576/s) and
3,126,272 recipient deliveries (10,411/s) with no unexpected failures.
Window p99 ranged from 0.459 to 0.531 ms for actions and 15.516 to
23.462 ms for delivery. Sampled RSS ranged from 175.7 to 185.0 MiB.
Action rate was lower in the last window than the first (44,743 vs
49,528/s); this trial does not demonstrate indefinite stability.

The three reconnect waves took 39.3, 48.2 and 46.1 ms. The initial join
burst took 1.09 seconds. Stream 1,025 was refused as expected, and 4,555
more actions completed during the admission check. Drain took 121 ms,
returning to 30 FDs and zero admitted queues. All sessions were then
reaped. This is neither 1,024 concurrent writers nor a capacity ceiling.

### Isolated Woo adapter at 2,048 streams

After separating the adapters, a [40-second probe](tools/woo-2048.jsonl)
used stock Woo, not the experimental upstream branch. Run with an FD limit
high enough for the client and server processes:

```bash
SERVERS=woo SCOPES=session LEVELS=2048 WINDOW=3 WAVES=3 SOAK=40 \
  FX_MAX_STREAMS=2048 FX_HTTP_WORKERS=4 tools/benchmark-http
```

All four mixed windows held 2,048 streams, 13 server threads and 2,086 FDs.
Eight active action clients completed 2,000,836 verified actions (49,948/s);
the cohort received 833,536 verified deliveries (20,808/s). Joining took
2.14 s. Reconnect waves took 95, 91 and **1,084 ms**. Stream 2,049 got
the expected 503 while 4,450 more actions completed. The server drained
in 134 ms to 30 FDs, then reaped all sessions. No unexpected errors were
observed. This short probe tests capacity, not long-term stability or
the cause of the slow reconnect wave.

### Admission and slow clients

The per-app Hunchentoot configuration completed the 256-client probe
without modifying backend defaults. Its three reconnect waves took 46.6,
20.2 and 29.6 ms. It refused stream 257 and continued serving actions.
Hunchentoot still holds one thread per connection and took about ten
seconds to drain after the final disconnect.

The Woo slow-reader probe uses one formatter and an 8 MiB patch, then
queues 1,025 events behind the partial write. It requires delivery to
peers, a complete first patch and an overflow snapshot instead of stale
deltas when the reader resumes. It then stops reading again and requires
the server to release the slot. Use direct loopback, not a proxy that may
absorb the whole payload. A host with very large socket buffers may not
produce a partial write. The queue bounds event counts, not payload bytes.

### TLS and reverse proxy

Both backends passed with Caddy 2.11.7 and 16 live clients. The driver
verified the temporary loopback certificate, three recovery waves,
overload behavior and resource cleanup. In 20 seconds of mixed traffic
Woo completed 278,993 actions and 3,264 recipient deliveries; Hunchentoot
completed 306,551 actions and 3,248 deliveries. No failed actions or
missing updates were observed. This is a transport check, not a tuned
proxy comparison: the proxy shares the host, uses HTTP/1.1 upstream with
a 100 ms keep-alive timeout and is excluded from server CPU measurements.

## Historical P1.4 baseline, 2026-12-18

Linux 7.3.6, i7-13620H (16 logical CPUs), SBCL 2.6.11, Clack and Woo
20261129 checkouts, Hunchentoot 1.3.1, usocket 0.9.0, Node 26.15.0.
Client and server share this machine. Four HTTP driver workers at most,
one stream reader event loop. Each table entry is one run, not a median
of repeated runs. See [all recorded windows](tools/http-baseline.jsonl)
including the failed capacity probe. `trial` labels distinguish configurations.

### HTTP and broadcast

Four-second windows. GET and action columns count validated responses/s;
the last column counts validated recipient deliveries/s in a separate
broadcast-only window. All columns except shared actions use session graphs.

| Server | Clients | GET/s | Actions/s shared | Actions/s session | Action p50 / p95 / p99 ms | Deliveries/s |
|---|---:|---:|---:|---:|---:|---:|
| Woo | 1 | 27,786 | 14,836 | 13,608 | 0.051 / 0.183 / 0.258 | 20,124 |
| Woo | 8 | 103,297 | 37,038 | 35,876 | 0.204 / 0.328 / 0.596 | 62,655 |
| Woo | 32 | 112,989 | 38,857 | 36,813 | 0.833 / 1.093 / 1.853 | 63,439 |
| Woo | 64 | 108,989 | 36,372 | 35,908 | 1.731 / 2.116 / 3.039 | 64,460 |
| Hunchentoot | 1 | 15,575 | 8,351 | 9,350 | 0.076 / 0.287 / 0.400 | 30,531 |
| Hunchentoot | 8 | 66,733 | 37,394 | 39,876 | 0.176 / 0.325 / 0.486 | 81,603 |
| Hunchentoot | 32 | 81,377 | 42,166 | 52,986 | 0.429 / 1.585 / 3.486 | 101,328 |
| Hunchentoot | 64 | 83,018 | 42,716 | 48,150 | 0.903 / 4.039 / 7.606 | 98,803 |

At 64 clients, Woo used about 0.97 CPU and allocated 21,507 bytes/action;
Hunchentoot used 7.67 CPUs and 49,790 bytes/action. Hunchentoot completed
more actions but had a longer tail. Woo saturated roughly one CPU on the
action path and did not see the in-process graph benchmark's parallel
speedup. Keep the shared default. Profile dispatch, encoding and allocations
before changing graph policy. A busy driver can also limit measured rates.

### Mixed traffic

Session graphs, 64 streams, eight active action clients, 120 seconds per
server. Counts exclude warmup and the separate throughput tests. The p99
range is across twelve windows, **not** an average of percentiles.

| Metric | Woo | Hunchentoot |
|---|---:|---:|
| Actions verified | 4,165,252 | 4,684,991 |
| Actions/s, total count / elapsed time | 34,704 | 39,030 |
| Action p99 range, ms | 0.572-0.675 | 0.486-0.589 |
| Recipient deliveries verified | 78,080 | 78,208 |
| Delivery p99 range, ms | 4.473-13.083 | 3.609-13.140 |
| Mean server CPU, logical CPUs | 1.04 | 4.61 |
| Allocation, GiB / GC CPU seconds | 91.5 / 4.26 | 198.5 / 12.83 |
| Sampled RSS range, MiB | 158.6-164.5 | 151.7-170.7 |
| Threads / FDs during mixed load | 71 / 94 | 80 / 92 |
| Threads / FDs after disconnect | 7 / 22 | 8 / 20 |
| Observed drain, seconds | 0.103 | 10.065 |

No failed requests or missing deliveries in the matched sweeps. All sessions
were reaped. Each open stream added one thread on either backend. Retained
heap grew about 12.5 KiB per mounted fixture session at 64 clients, plus
about 9 KiB (Woo) or 40 KiB (Hunchentoot) per stream after full GC. These
are deltas, not memory budgets: recycled pages made the corresponding
Hunchentoot RSS delta slightly negative. Allow for native stacks and buffers.
The two-minute run does not establish long-term memory stability.

### Two transport limits

1. **Small responses on reused connections.** Before the Linux/SBCL socket
   change, Hunchentoot took 41.091 ms median per action at eight clients
   (195/s). Setting `TCP_NODELAY` on Fluxion's accepted Hunchentoot sockets
   reduced that to 0.162 ms (43,643/s). GET median fell from 41.124 to
   0.090 ms. The pattern is consistent with separate header/body writes
   interacting with delayed ACKs. `stock` and `nodelay` were five-second
   calibration trials before the final instrumentation pass, not the sweep.
   The option relies on the adapter binding its client socket; recheck on
   upgrades. No global listener or TCP setting changes.
2. **Burst admission.** With `LEVELS=256 WINDOW=4 SCOPES=session`, Woo
   completed 34,374 actions/s (p99 11.133 ms), held 256 streams and delivered
   64,753 recipient updates/s. Its reconnect waves took 40, 1,055 and 28 ms.
   Hunchentoot returned HTTP 503 during `/join` and logged thread exhaustion.
   This configuration defaults to 100 request threads, 120 accepted
   connections and a listen backlog of 50. There is **no** 256-client
   Hunchentoot default throughput result.

In a disposable Hunchentoot process, raising thread/accept limits to
576/640 (`sized`) allowed the same 256 clients to finish: 25,853 actions/s,
p99 45.744 ms, 89,172 deliveries/s. Reconnect waves still took 1,443,
1,878 and 1,843 ms. With those same limits and a listen backlog of 512
(`backlog`) the waves took 20, 23 and 27 ms. This comparison suggests
accept queue pressure; it does not establish an optimal backlog. These
experiments changed no framework capacity defaults. For reproducibility,
the additional SBCL arguments below apply only to the isolated fixture
and the specific dependency versions above:

```bash
# For "sized", omit the last --eval. Do not install this method in an app.
SERVERS=hunchentoot SCOPES=session LEVELS=256 WINDOW=4 tools/benchmark-http \
  sbcl --non-interactive --eval '(require :asdf)' \
  --eval '(push (truename "./") asdf:*central-registry*)' \
  --eval '(asdf:load-system "fluxion")' \
  --eval '(setf hunchentoot::*default-max-thread-count* 576 hunchentoot::*default-max-accept-count* 640)' \
  --eval '(defmethod hunchentoot::acceptor-listen-backlog :around ((a clack.handler.hunchentoot::clack-acceptor)) 512)'
```

The scalability probes above address admission, idle Woo threads and
slow readers. Repeat on separate hosts with persistence, realistic pages
and longer runs before setting deployment targets.

## Reproduce

Run from the repository root outside `/tmp` on Linux. Use SBCL, the normal
`fluxion` ASDF dependencies, Bash, bubblewrap, readable `/proc` and Node 22+
(built-in modules only). Prepare dependencies locally before entering the
sandbox. As with `tools/test-browser`, arguments replace the default
`sbcl --noinform --non-interactive` command. A wrapper must `exec` SBCL and
preserve stdin and stdout for fixture control. Leave the host otherwise idle.

```bash
# Quick functional check of both transports
LEVELS=4 WINDOW=1 WAVES=1 SCOPES=session SOAK=2 tools/benchmark-http

# Baseline sweeps, followed by mixed load on the largest isolated cohort
LEVELS=1,8,32,64 WINDOW=4 SCOPES=shared tools/benchmark-http > shared.jsonl
LEVELS=1,8,32,64 WINDOW=4 SCOPES=session SOAK=120 tools/benchmark-http > session.jsonl
```

`SERVERS` defaults to `woo hunchentoot`, `SCOPES` to `shared session`.
Each pair gets a fresh process and private loopback namespace. Levels run
in order in that process. Defaults: `LEVELS=1,8,32,64`, `WINDOW=5` seconds
per measured phase, `WAVES=3` reconnects per level, `DRIVERS=4` HTTP worker
threads, `SOAK=0` seconds of mixed traffic. Budget one server thread per
open stream on both backends, plus HTTP capacity. Start small.

## What counts

| Phase | Work and checks |
|---|---|
| `ready` | Spawn through `/health` and initial full GC. Includes compiler/cache setup; exclude from serving rates. |
| `join` | One new cookie and CSRF token per client. Verify distinct mounted meter IDs. |
| `get` | Session lookup, render a small HTML fragment from 32 derived values, verify identity, count and checksum. |
| `action` | JSON POST with CSRF, CLOS action, one transaction, 32 computed leaves, render, encode and parse one patch. Verify every increment and checksum. |
| `mounted` | Release the HTTP sockets. Estimate retained heap per session against the pre-level full GC; includes any unrelated runtime growth. |
| `open`, `idle` | One persistent stream per session, through initial snapshot. Compare RSS before and after full GC on each side of opening. Hold the largest cohort for 5.5 seconds across a keepalive. |
| `broadcast` | Issue a publication over stdin, update and render the board for every session, push over SSE. Each reader checks its own ID, exact next board value and advancing cursor. Wait for all readers before publishing again. |
| `reconnect` | Disconnect the entire cohort, change every board, reconnect together with prior cursors. Require gap snapshots with the new values and check a subsequent live broadcast. |
| `sustained` | Up to eight concurrent action clients on the same sessions as the streams. Also target ten broadcasts/s, never overlapping waves. Record windows of up to ten seconds without forcing GC between windows. |
| `drained` | Close all clients, poll every 100 ms for zero streams and a return to baseline thread/FD counts. Shared workers live until app stop. Backdate fixture sessions, run the reaper, require zero sessions, then full GC. |

HTTP clients reuse a socket with one outstanding request per session.
Warm each HTTP phase for 500 ms and fan-out for one verified wave.
Latencies are milliseconds (`p50`, `p95`, `p99`, `max`) from a monotonic
driver clock. HTTP includes parsing and validation. Connection waves use
one start time for the whole cohort; broadcast latency runs from issuing
the command through the individual reader's cursor. `deliveries.perSec`
counts recipients, not publications. Reported rates include finishing
in-flight work. Each phase is closed-loop: a slow response delays the next
request. This can hide queuing under fixed-rate arrivals.

`cpuPct` and `driverPct` use process CPU time, with 100% equal to one logical
CPU. `allocated` is the SBCL bytes-consed delta, `gcMs` is GC CPU time,
`heap` is dynamic space in bytes, and `rssKiB`, `threads` and `fds` are
server process samples from Linux `/proc`, not peaks. Full GC does not
guarantee returning pages to the OS. Use larger cohorts to estimate per-user
costs; a first request or one small cohort can be dominated by lazy startup.

Keep stdout as JSON Lines and stderr for compiler and server diagnostics.
The driver fails fast on a bad response, missed sequence, broken stream or
cleanup timeout. Require a zero exit status and `complete` for each pair;
an incomplete run is not a zero-error measurement. A failure count of one
means the first observed failure, not a loss-rate estimate.
