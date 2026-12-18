# Fieldnotes

Start with the **tally** for a minimal session-local component. Switch to
the **board** for a working two-person SQLite application. Both use the
same page shell and build commands. This is a local teaching application:
there is no login, every visitor can change every task, and the listener
binds to loopback. Do not put it on the public internet.

## Install and run

Use Linux, Bash, SBCL, a current Quicklisp installation and SQLite 3
with its shared library for the board. On Debian the native packages
include `sbcl`, `libsqlite3-dev`, `libssl-dev` and `build-essential`.
The starter selects Hunchentoot and does not require Woo or libev.
No Node, JavaScript compiler installation or system configuration edits
are needed. Run from this directory inside the Fluxion checkout:

```bash
./app dev
```

Open `http://127.0.0.1:5000/`. Click **Add one**. Another private window
has an independent count. Stop with Ctrl-C. To make an independent copy
instead, from the Fluxion root:

```bash
export FLUXION_ROOT="$PWD"
cp -R starter ../my-app
cd ../my-app
./app dev board
```

`FLUXION_ROOT` points at the directory containing `fluxion.asd`. Inside
the checkout the script finds it automatically. For a nonstandard
Quicklisp installation set `QUICKLISP_SETUP` to the absolute setup file.
The script skips user init files and loads `~/quicklisp/setup.lisp` if
present. Without a setup file, make all dependencies available to ASDF
via `CL_SOURCE_REGISTRY` (the offline test uses `/path/to/deps//:`).
The first Quicklisp load may download and compile dependencies.

## Try the collaboration workflow

Open the board in two separate browser profiles. Enter a task in one and
start a different draft in the other. Finish or reopen tasks: the list
orders unfinished tasks first and the open count follows both browsers.
Only submitted titles are stored. The form deliberately leaves your input
alone, even on success; replace the text before submitting the next task.
An old toggle reports a conflict instead of reversing a newer change.
The server does not retry a lost submission. Reload to check the result
if in doubt. A full page reload discards local drafts.

`main.lisp` is the complete tally. `board.lisp` adds ordinary command
functions, a commit-driven query and two recoverable session components.
In a REPL with `fieldnotes/board` loaded and the example database connected,
`(fieldnotes.board:add-task "Review changes")` invokes the same command
as HTTP. A blank title returns NIL. Inspect the schema and parameterised
SQL before extending it. The shared query follows commits made through
this backend in this process, not other processes writing the file.

## Build and deploy

```bash
./app build                         # dist/tally/server and static/
./app package board                 # build, archive and SHA-256 checksum
(cd dist && sha256sum -c board.tar.gz.sha256)
mkdir -p /tmp/fieldnotes-demo
tar -xzf dist/board.tar.gz -C /tmp/fieldnotes-demo
TASK_DB="$PWD/tasks.db" PORT=5050 /tmp/fieldnotes-demo/board/server
```

Use a **new** install directory for every upgrade. Keep `static/` beside
the server. The archive compresses an uncompressed SBCL executable, not
its in-memory image. The app opens the database and creates sessions
after image restore. It needs matching OS, CPU and native shared libraries,
not Lisp sources or the FASL cache. The archive includes Fluxion's license;
review third-party notices and target-library requirements before redistribution.

| Setting | Default | Meaning |
| --- | --- | --- |
| `PORT` | `5000` | Loopback HTTP port, 1 to 65535 |
| `SESSION_TTL` | `3600` | Idle seconds, positive integer. Connected streams refresh activity |
| `TASK_DB` | `tasks.db` | SQLite filename, relative to process working directory unless absolute |

Use an absolute database path in a writable data directory outside the
release. Allow SQLite's WAL and shared-memory side files. Only tasks are
durable: sessions, CSRF tokens and components are in memory. Refresh tabs
after a restart. For persistent session metadata see Fluxion's GUIDE.md
section on session persistence; this does not persist the reactive graph.
The starter limits streams to 32, leaving Hunchentoot request headroom.

For an upgrade, back up SQLite with the SQLite backup API or its `.backup`
command, check the archive checksum, stop the old process with SIGTERM,
start the new build against the same file and verify `/health`, the JS
asset and a live edit. Roll back the executable **and** its assets together
only if both schema versions are compatible. Never replace the working
database merely to switch binaries. This example only creates a missing
table; it has no automatic schema migration or restore procedure.
