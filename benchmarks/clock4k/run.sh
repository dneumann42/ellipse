#!/bin/sh
set -eu
# 4K headless clock-stream benchmark: spawn the headless clock server,
# capture it over the unix socket for a few seconds, append one CSV row.
# Both processes are profiled with perf (BENCH_PERF=0 disables).
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT"
W=${BENCH_WIDTH:-3840}
H=${BENCH_HEIGHT:-2160}
SCALE=${BENCH_SCALE:-1}
DUR=${BENCH_DURATION:-5}
CSV=${BENCH_CSV:-$ROOT/benchmarks/clock4k/results.csv}
SOCK=${BENCH_SOCKET:-/tmp/ellipse-bench-clock4k.sock}
BIN_DIR="$ROOT/benchmarks/clock4k/bin"
SERVER="$BIN_DIR/benchClockServer"
CAPTURE="$BIN_DIR/benchCapture"
LOG="$BIN_DIR/benchClockServer.log"
TS=$(date -u +%Y%m%dT%H%M%SZ)
EVENTS="$ROOT/benchmarks/clock4k/events/$TS-$$.events.csv"
mkdir -p "$BIN_DIR" "$(dirname "$CSV")" "$(dirname "$EVENTS")"
if [ "${SKIP_BUILD:-0}" != "1" ]; then
  nim c -d:release --debugger:native --path:src -o:"$SERVER" benchmarks/clock4k/benchClockServer.nim
  nim c -d:release --debugger:native --path:src -o:"$CAPTURE" benchmarks/clock4k/benchCapture.nim
fi
SHA=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
DIRTY=0
if ! git diff --quiet 2>/dev/null || ! git diff --cached --quiet 2>/dev/null; then DIRTY=1; fi
PERF_ENABLED=${BENCH_PERF:-1}
PERF_BIN=""
if [ "$PERF_ENABLED" = "1" ]; then
  PERF_BIN=$(command -v perf || true)
  if [ -z "$PERF_BIN" ]; then
    echo "bench: perf not found, continuing without profiling (BENCH_PERF=0 forces this)" >&2
    PERF_ENABLED=0
  elif ! "$PERF_BIN" record -m 8 -F 997 -o "$BIN_DIR/perf-probe.data" -- true >/dev/null 2>&1; then
    echo "bench: perf record probe failed (kernel.perf_event_paranoid? try: sudo sysctl kernel.perf_event_paranoid=2), continuing without profiling" >&2
    PERF_ENABLED=0
  fi
fi
PERF_FLAG=$PERF_ENABLED
PERF_ARGS="-m 8 -F 997"
PERF_ARGS_CAPTURE="-m 8 -F 997 -e cpu-clock"
if [ "$PERF_ENABLED" = "1" ]; then
  if "$PERF_BIN" record -m 8 -g --call-graph dwarf,16384 -F 997 -o "$BIN_DIR/perf-probe.data" -- true >/dev/null 2>&1; then
    PERF_ARGS="-m 8 -g --call-graph dwarf,16384 -F 997"
  else
    echo "bench: call-graph recording unavailable here (perf_event_paranoid/container policy); falling back to flat profiles" >&2
  fi
  # Capture uses the software cpu-clock event: two simultaneous PMU
  # (cpu/cycles) perf records fail to open, which would starve the capture.
  if "$PERF_BIN" record -g --call-graph dwarf,16384 -F 997 -e cpu-clock -o "$BIN_DIR/perf-probe.data" -- true >/dev/null 2>&1; then
    PERF_ARGS_CAPTURE="-m 8 -g --call-graph dwarf,16384 -F 997 -e cpu-clock"
  fi
fi
PERF_DIR="$BIN_DIR/perf/$TS"
SERVER_PERF="$PERF_DIR/server.perf.data"
CAPTURE_PERF="$PERF_DIR/capture.perf.data"
if [ "$PERF_ENABLED" = "1" ]; then mkdir -p "$PERF_DIR"; fi

rm -f "$SOCK"
if [ "$PERF_ENABLED" = "1" ]; then
  ELLIPSE_STREAM="$SOCK" ELLIPSE_STREAM_SIZE="${W}x${H}@${SCALE}" "$PERF_BIN" record $PERF_ARGS -o "$SERVER_PERF" -- "$SERVER" >"$LOG" 2>&1 &
else
  ELLIPSE_STREAM="$SOCK" ELLIPSE_STREAM_SIZE="${W}x${H}@${SCALE}" "$SERVER" >"$LOG" 2>&1 &
fi
PID=$!
cleanup() {
  for child in $(pgrep -P "$PID" 2>/dev/null); do kill "$child" 2>/dev/null || true; done
  kill "$PID" 2>/dev/null || true
  i=0
  while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 10 ]; do i=$((i + 1)); sleep 0.2; done
  for child in $(pgrep -P "$PID" 2>/dev/null); do kill -9 "$child" 2>/dev/null || true; done
  kill -9 "$PID" 2>/dev/null || true
  wait "$PID" 2>/dev/null || true
}
wait_server() {
  i=0
  while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 30 ]; do i=$((i + 1)); sleep 0.2; done
}
trap cleanup EXIT INT TERM

i=0
while [ ! -S "$SOCK" ]; do
  if ! kill -0 "$PID" 2>/dev/null; then
    echo "benchClock4k: server died during startup:" >&2
    cat "$LOG" >&2 || true
    exit 1
  fi
  i=$((i + 1))
  if [ "$i" -gt 100 ]; then
    echo "benchClock4k: timed out waiting for socket $SOCK" >&2
    cat "$LOG" >&2 || true
    exit 1
  fi
  sleep 0.1
done
HOSTNAME_VALUE=${HOSTNAME:-$(cat /etc/hostname 2>/dev/null || echo unknown)}
CAP_RC=0
if [ "$PERF_ENABLED" = "1" ]; then
  "$PERF_BIN" record $PERF_ARGS_CAPTURE -o "$CAPTURE_PERF" -- "$CAPTURE" --socket "$SOCK" --width "$W" --height "$H" --scale "$SCALE" --duration "$DUR" --csv "$CSV" --git-sha "$SHA" --git-dirty "$DIRTY" --host "$HOSTNAME_VALUE" --events "$EVENTS" --perf "$PERF_FLAG" || CAP_RC=$?
else
  "$CAPTURE" --socket "$SOCK" --width "$W" --height "$H" --scale "$SCALE" --duration "$DUR" --csv "$CSV" --git-sha "$SHA" --git-dirty "$DIRTY" --host "$HOSTNAME_VALUE" --events "$EVENTS" --perf "$PERF_FLAG" || CAP_RC=$?
fi
if [ "$CAP_RC" != "0" ]; then
  echo "benchClock4k: capture failed rc=$CAP_RC; server log:" >&2
  cat "$LOG" >&2 || true
  exit "$CAP_RC"
fi
wait_server
if [ "$PERF_ENABLED" = "1" ]; then
  if [ -f "$SERVER_PERF" ]; then
    "$PERF_BIN" report -i "$SERVER_PERF" --stdio --no-children --percent-limit 0.5 > "$PERF_DIR/server.functions.txt" 2>/dev/null || true
  fi
  if [ -f "$CAPTURE_PERF" ]; then
    "$PERF_BIN" report -i "$CAPTURE_PERF" --stdio --no-children --percent-limit 0.5 > "$PERF_DIR/capture.functions.txt" 2>/dev/null || true
  fi
  echo "bench: perf profiles in $PERF_DIR (server.perf.data, capture.perf.data, *.functions.txt)"
  echo "bench: inspect with: perf report -i $PERF_DIR/server.perf.data"
fi

echo "benchClock4k: stateful event log: $EVENTS"
echo "benchClock4k: last row in $CSV:"
tail -n 1 "$CSV"
cleanup
trap - EXIT INT TERM
exit 0
