# HTTP and streaming benchmarks

These are measurements of a small Fluxion application, not a framework
ranking or a production capacity guarantee. [Lattice](LATTICE.org) measures
reactive computation without sockets. This suite measures HTTP responses and
SSE frames read and validated by a separate process. [Chromium checks](tools/browser.cjs)
cover DOM behavior, not throughput.

## Local baseline, 2026-12-18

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

Prioritize explicit admission limits and headroom for actions, faster
disconnect detection, and measuring alternatives to a writer per stream.
Repeat on separate hosts with a reverse proxy, TLS, persistence, realistic
pages, slow readers and longer runs before setting deployment targets.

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
| `drained` | Close all clients, poll every 100 ms for zero streams and Woo writers and a return to baseline thread/FD counts. Backdate fixture sessions, run the reaper, require zero sessions, then full GC. |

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
