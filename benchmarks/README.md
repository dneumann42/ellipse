# Benchmarks

Each benchmark is a self-contained directory with its own
`results.csv` (one row appended per run; chart those over time),
its own gitignored `bin/` (binaries + perf profiles), `events/`
and `steps/` logs. Two proven shapes exist - copy the closest:

| dir | shape | server | driver/capture |
| --- | --- | --- | --- |
| `clock4k/` | headless socket stream | `ELLIPSE_STREAM` + `serverPlugin` | protocol client over the unix socket |
| `resize/` | windowed, headless compositor | plain windowed app on headless sway | in-process driver plugin (`setWindowSize`) |

## Create a new benchmark

```sh
NAME=mybench                                   # benchmarks/<name>/
mkdir -p benchmarks/$NAME
cp benchmarks/clock4k/config.nims benchmarks/$NAME/config.nims   # path to ../../src
printf 'bin/\nevents/\nsteps/\n' > benchmarks/$NAME/.gitignore
```

`config.nims` (one line) makes plain `nim c benchmarks/$NAME/x.nim` work:

```nim
switch("path", "$projectDir/../../src")
```

### 1. Server

Socket-stream shape (copy `clock4k/benchClockServer.nim`):

```nim
import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

plugin MyBench:
  proc buildUi(ui: var WidgetUi, root: var WidgetNode) =
    root = ui.build:
      column([Label("…", size = 32)], gap = 8'px, padding = 12'px)

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "ellipse-bench-mybench", title: "Bench MyBench",
    size: vec2(3840, 2160)))
```

Run headless with `ELLIPSE_STREAM=<sock>` (+ optional
`ELLIPSE_STREAM_SIZE=3840x2160@1`). A 1ms-ticking UI is just
`island(widgetId("…"), every(initDuration(milliseconds = 1)))`.

Windowed shape (copy `resize/benchResizeServer.nim`): same plugin
minus `serverPlugin`, plus a driver plugin with `load`/`update`/
`draw` hooks that calls SDL APIs (`setWindowSize`, `pushEvent`)
and timestamps milestones from the draw hook.

### 2. Capture / driver

Socket shape: copy `clock4k/benchCapture.nim` (protocol pump:
`connectClient` → hello/viewport/focus → warmup first frame →
timed window → `mkAck` per frame → `mkQuit`; counts wire bytes,
rects, codecs, seq gaps, decode time; logs stateful events).

### 3. Results table

One `results.csv` **per benchmark directory** - never share a file
between benches. Reuse the shared 49-column schema by copying
`csvHeader` verbatim from `clock4k/benchCapture.nim` (so rows stay
comparable; unused trailing columns are `0`): append pattern is
header-if-empty then one row - see `main()` in either capture/
driver. Set `bench=<name>`; fill `perf` from the runner.

### 4. Runner (`run.sh`)

Copy `clock4k/run.sh` (socket) or `resize/run.sh` (sway) and adjust
paths/names/capture args. Keep these conventions:

- env knobs with defaults: `BENCH_WIDTH/HEIGHT/SCALE`, duration or
  sequence selector, `BENCH_CSV` (default: this dir's `results.csv`),
  `BENCH_SOCKET`, `SKIP_BUILD=1` to reuse binaries, `BENCH_PERF=0`.
- build: `nim c -d:release --debugger:native --path:src -o:bin/<bin> …`
  (`--debugger:native` gives perf symbols/line info).
- `-timestamp`ed `events/` + `steps/` sidecars, `mkdir -p` parents.
- record git sha/dirty (`git rev-parse --short HEAD`, `git diff --quiet`)
  and hostname (`${HOSTNAME:-$(cat /etc/hostname)}`) per row.
- trap cleanup kills the server/sway; a hung server must not leak.

### 5. Perf (all benchmarks)

Wrap server (and capture, if any) in `perf record`, generate the
flat report, and pass `--perf $PERF_FLAG` so the row records it:

```sh
# probe: flat first, then dwarf call graphs where allowed
PERF_ARGS="-F 997"
if "$PERF_BIN" record -g --call-graph dwarf,16384 -F 997 -o "$BIN_DIR/perf-probe.data" -- true >/dev/null 2>&1; then
  PERF_ARGS="-g --call-graph dwarf,16384 -F 997"   # else stay flat + warn
fi
"$PERF_BIN" record $PERF_ARGS -o "$PERF_DIR/server.perf.data" -- "$SERVER" …
"$PERF_BIN" report -i "$PERF_DIR/server.perf.data" --stdio --no-children --percent-limit 0.5 > "$PERF_DIR/server.functions.txt"
```

Inspect: `perf report -i bin/perf/<ts>/server.perf.data`. Note
sampling overhead - `BENCH_PERF=0` for cleanest numbers.

### 6. Wire it up + verify

```nim
# ellipse.nimble
task benchMybench, "… (appends benchmarks/mybench/results.csv)":
  exec "sh benchmarks/mybench/run.sh"
```

```sh
nim check --path:src benchmarks/mybench/<server>.nim
BENCH_DURATION=1 BENCH_WIDTH=640 BENCH_HEIGHT=480 sh benchmarks/mybench/run.sh   # smoke: small/short first
awk -F, '{print NF}' benchmarks/mybench/results.csv   # header and rows: same field count
sh benchmarks/mybench/run.sh                            # full run, appends one row
```

Finish with a per-benchmark `README.md` in the new directory:
what it measures, how to run (incl. smoke overrides), output
files, and any headless-vs-desktop equivalence caveats.
