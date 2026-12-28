#!/bin/sh
set -eu
# pazulist: pazuzu's long-list workload (PATH executables as Labels) driven
# headlessly through UiSim. Timing matrix + flat perf profiles + SVG chart.
# Knobs: SKIP_BUILD=1, BENCH_PERF=0.
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT"
BIN_DIR="$ROOT/benchmarks/pazulist/bin"
BIN="$BIN_DIR/benchPazulist"
CSV=${BENCH_CSV:-$ROOT/benchmarks/pazulist/results.csv}
mkdir -p "$BIN_DIR" "$BIN_DIR/perf" "$(dirname "$CSV")"
if [ "${SKIP_BUILD:-0}" != "1" ]; then
  nim c -d:release --debugger:native --path:src -o:"$BIN" benchmarks/pazulist/benchPazulist.nim
fi
SHA=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
DIRTY=0
if ! git diff --quiet 2>/dev/null || ! git diff --cached --quiet 2>/dev/null; then DIRTY=1; fi
HOST=${HOSTNAME:-$(cat /etc/hostname 2>/dev/null || echo unknown)}
TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
if [ ! -f "$CSV" ]; then
  echo "timestamp_utc,git_sha,git_dirty,host,mode,rows,iters,frames,total_ms,ms_per_frame" > "$CSV"
fi
for args in "plain 1000 20" "plain 4205 20" "plain 10000 10" "windowed 4205 30" "windowed 50000 30"; do
  # shellcheck disable=SC2086
  set -- $args
  out=$("$BIN" "$1" "$2" "$3")
  echo "$TS,$SHA,$DIRTY,$HOST,$out" >> "$CSV"
  echo "$out"
done
if [ "${BENCH_PERF:-1}" = "1" ]; then
  PERF_BIN=$(command -v perf || true)
  if [ -n "$PERF_BIN" ]; then
    PERF_ARGS="-m 8 -F 997"
    if "$PERF_BIN" record -m 8 -g --call-graph dwarf,16384 -F 997 -o "$BIN_DIR/perf/probe.data" -- true >/dev/null 2>&1; then
      PERF_ARGS="-m 8 -g --call-graph dwarf,16384 -F 997"
    else
      echo "bench: dwarf call-graph unavailable, flat profile" >&2
    fi
    timeout 180 "$PERF_BIN" record $PERF_ARGS -o "$BIN_DIR/perf/plain10000.data" -- "$BIN" plain 10000 15 >/dev/null
    timeout 180 "$PERF_BIN" record $PERF_ARGS -o "$BIN_DIR/perf/plain4205.data" -- "$BIN" plain 4205 30 >/dev/null
    "$PERF_BIN" report -i "$BIN_DIR/perf/plain10000.data" --stdio --no-children --percent-limit 0 > "$BIN_DIR/perf/server.functions.txt" 2>/dev/null
    "$PERF_BIN" report -i "$BIN_DIR/perf/plain4205.data" --stdio --no-children --percent-limit 0 > "$BIN_DIR/perf/server4205.functions.txt" 2>/dev/null
    python3 "$ROOT/benchmarks/pazulist/chart.py" \
      "$BIN_DIR/perf/server.functions.txt" \
      "$ROOT/benchmarks/pazulist/perf-chart.svg" \
      "$BIN_DIR/perf/server4205.functions.txt"
    pgrep -a benchPazulist && echo "WARNING: orphan benchPazulist" >&2 || true
  fi
fi