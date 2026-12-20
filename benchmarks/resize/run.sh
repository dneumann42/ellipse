#!/bin/sh
set -eu
# Window-resize benchmark (headless, real SDL3 events):
# starts an isolated headless sway compositor, runs the windowed
# complex-UI server on it, and the in-process driver resizes the
# window step by step via SDL setWindowSize. The compositor answers
# with real configure events; SDL emits EVENT_WINDOW_RESIZED /
# EVENT_WINDOW_PIXEL_SIZE_CHANGED and the GUI plugin reallocates
# its canvas, repaints and presents - the same code path as a
# desktop run, minus a physical display. Server profiles with perf
# (BENCH_PERF=0 disables).
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT"
W=${BENCH_WIDTH:-3840}
H=${BENCH_HEIGHT:-2160}
SEQ=${BENCH_SEQUENCE:-full}
HOLD=${BENCH_HOLD_MS:-400}
CSV=${BENCH_CSV:-$ROOT/benchmarks/resize/results.csv}
BIN_DIR="$ROOT/benchmarks/resize/bin"
SERVER="$BIN_DIR/benchResizeServer"
mkdir -p "$BIN_DIR" "$(dirname "$CSV")"
if ! command -v sway >/dev/null 2>&1; then
  echo "benchResize: sway not found; this benchmark needs a headless Wayland compositor (sway)" >&2
  exit 1
fi
if [ "${SKIP_BUILD:-0}" != "1" ]; then
  nim c -d:release --debugger:native --path:src -o:"$SERVER" benchmarks/resize/benchResizeServer.nim
fi
SHA=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
DIRTY=0
if ! git diff --quiet 2>/dev/null || ! git diff --cached --quiet 2>/dev/null; then DIRTY=1; fi
TS=$(date -u +%Y%m%dT%H%M%SZ)
EVENTS="$ROOT/benchmarks/resize/events/$TS-$$.events.csv"
STEPS="$ROOT/benchmarks/resize/steps/$TS-$$.steps.csv"
mkdir -p "$(dirname "$EVENTS")" "$(dirname "$STEPS")"
PERF_ENABLED=${BENCH_PERF:-1}
PERF_BIN=""
if [ "$PERF_ENABLED" = "1" ]; then
  PERF_BIN=$(command -v perf || true)
  if [ -z "$PERF_BIN" ]; then
    echo "benchResize: perf not found, continuing without profiling (BENCH_PERF=0 forces this)" >&2
    PERF_ENABLED=0
  elif ! "$PERF_BIN" record -m 8 -F 997 -o "$BIN_DIR/perf-probe.data" -- true >/dev/null 2>&1; then
    echo "benchResize: perf record probe failed (kernel.perf_event_paranoid?), continuing without profiling" >&2
    PERF_ENABLED=0
  fi
fi
PERF_FLAG=$PERF_ENABLED
PERF_ARGS="-m 8 -F 997"
if [ "$PERF_ENABLED" = "1" ]; then
  if "$PERF_BIN" record -m 8 -g --call-graph dwarf,16384 -F 997 -o "$BIN_DIR/perf-probe.data" -- true >/dev/null 2>&1; then
    PERF_ARGS="-m 8 -g --call-graph dwarf,16384 -F 997"
  else
    echo "bench: call-graph recording unavailable here (perf_event_paranoid/container policy); falling back to flat profiles" >&2
  fi
fi
PERF_DIR="$BIN_DIR/perf/$TS"
SERVER_PERF="$PERF_DIR/server.perf.data"
if [ "$PERF_ENABLED" = "1" ]; then mkdir -p "$PERF_DIR"; fi
RT=$(mktemp -d /tmp/ellipse-bench-sway.XXXXXX)
chmod 700 "$RT"
SWAYPID=""
cleanup_sway() {
  if [ -n "$SWAYPID" ]; then kill "$SWAYPID" 2>/dev/null || true; wait "$SWAYPID" 2>/dev/null || true; fi
  rm -rf "$RT"
}
trap cleanup_sway EXIT
trap 'exit 1' INT TERM
printf 'output HEADLESS-1 mode %sx%s\nxwayland disable\n' "$W" "$H" > "$RT/sway.config"
XDG_RUNTIME_DIR="$RT" WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 LIBGL_ALWAYS_SOFTWARE=1 EGL_PLATFORM=surfaceless sway -c "$RT/sway.config" >"$RT/sway.log" 2>&1 &
SWAYPID=$!
WL=""
IPC=""
i=0
while [ -z "$WL" ] || [ -z "$IPC" ]; do
  WL=$(ls "$RT" 2>/dev/null | grep -E '^wayland-[0-9]+$' | head -n 1 || true)
  IPC=$(ls "$RT"/sway-ipc.*.sock 2>/dev/null | head -n 1 || true)
  if ! kill -0 "$SWAYPID" 2>/dev/null; then
    echo "benchResize: headless sway died during startup:" >&2
    cat "$RT/sway.log" >&2 || true
    exit 1
  fi
  i=$((i + 1))
  if [ "$i" -gt 100 ]; then
    echo "benchResize: timed out waiting for sway sockets in $RT" >&2
    cat "$RT/sway.log" >&2 || true
    exit 1
  fi
  sleep 0.1
done
export WAYLAND_DISPLAY="$WL" SWAYSOCK="$IPC" XDG_RUNTIME_DIR="$RT"
unset DISPLAY || true
HOSTNAME_VALUE=${HOSTNAME:-$(cat /etc/hostname 2>/dev/null || echo unknown)}
echo "benchResize: headless sway up (display=$WL output=${W}x${H}), running sequence=$SEQ hold=${HOLD}ms perf=$PERF_FLAG"
RC=0
if [ "$PERF_ENABLED" = "1" ]; then
  timeout ${BENCH_TIMEOUT:-300} "$PERF_BIN" record $PERF_ARGS -o "$SERVER_PERF" -- "$SERVER" --width "$W" --height "$H" --sequence "$SEQ" --hold-ms "$HOLD" --steps-out "$STEPS" --events "$EVENTS" --csv "$CSV" --git-sha "$SHA" --git-dirty "$DIRTY" --host "$HOSTNAME_VALUE" --perf "$PERF_FLAG" || RC=$?
else
  timeout ${BENCH_TIMEOUT:-300} "$SERVER" --width "$W" --height "$H" --sequence "$SEQ" --hold-ms "$HOLD" --steps-out "$STEPS" --events "$EVENTS" --csv "$CSV" --git-sha "$SHA" --git-dirty "$DIRTY" --host "$HOSTNAME_VALUE" --perf "$PERF_FLAG" || RC=$?
fi
if [ "$RC" != "0" ]; then
  echo "benchResize: server failed rc=$RC; sway log tail:" >&2
  tail -n 20 "$RT/sway.log" >&2 || true
  exit "$RC"
fi
if [ "$PERF_ENABLED" = "1" ] && [ -f "$SERVER_PERF" ]; then
  "$PERF_BIN" report -i "$SERVER_PERF" --stdio --no-children --percent-limit 0.5 > "$PERF_DIR/server.functions.txt" 2>/dev/null || true
  echo "benchResize: perf profile in $PERF_DIR/server.perf.data (+ server.functions.txt)"
  echo "benchResize: inspect with: perf report -i $SERVER_PERF"
fi
echo "benchResize: stateful event log: $EVENTS"
echo "benchResize: per-step resize log: $STEPS"
echo "benchResize: last row in $CSV:"
tail -n 1 "$CSV"
cleanup_sway
trap - EXIT INT TERM
exit 0
