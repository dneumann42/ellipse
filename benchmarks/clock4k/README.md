# Bench: 4K headless clock over the stream socket

New benchmark? See `../README.md`. Current bench state: see below.

Two processes, one unix socket, no window anywhere:

- `benchClockServer.nim` - normal Ellipse app (`ellipse/streaming/serverPlugin`),
  run headless via `ELLIPSE_STREAM=<sock>`. UI is a big clock
  (`HH:mm:ss.mmm`) on an island with `every(1ms)`, so the server tries
  to produce a frame every millisecond.
- `benchCapture.nim` - headless protocol client. Connects to the socket,
  sends a 3840x2160@1 viewport, waits for the first full frame (warmup,
  discarded), then captures for `--duration` seconds (default 5):
  wire bytes, rects, raw/RLE codec split, server sequence gaps
  (frames the server produced but coalesced away before sending),
  receipt-to-receipt intervals and `decodePixels` time per frame.
  Sends `mkAck` per frame and `mkQuit` at the end, like the real client.
  Every stateful (non-frame) event in both directions is also captured:
  per-kind counts land in the CSV row (`events_*` = received during the
  measured window, `sent_*` = whole-session sends), and a detailed log
  (`t_ms,direction,kind,detail`, ms since connect) is written to
  `events/<timestamp>-<pid>.events.csv` (gitignored). Acks are counted
  but not logged per frame, and frames themselves are never logged -
  both would dwarf the handful of control events. `measure_start` /
  `measure_end` markers delimit the timed window in the log. At window
  start the capture also sends one `mkFocus` with `pointerInside=true`
  (the handshake sends `false`), so the server answers with a visible
  `mkCursor` inside the window - a small stateful round trip per run.
- `run.sh` - builds both, spawns the server, waits for the socket,
  runs the capture, appends one row to `results.csv` here, stops
  the server. Each benchmark keeps its own `results.csv`.

## Run

```sh
nimble benchClock4k            # 3840x2160@1, 5 s, appends benchmarks/clock4k/results.csv
sh benchmarks/clock4k/run.sh

# overrides (handy for a quick smoke test):
BENCH_DURATION=1 BENCH_WIDTH=640 BENCH_HEIGHT=480 sh benchmarks/clock4k/run.sh
SKIP_BUILD=1 sh benchmarks/clock4k/run.sh   # reuse existing binaries in bin/
```

## Results table (`benchmarks/clock4k/results.csv`)

Trailing schema columns shared with the resize bench: `perf`
(1 = perf profile captured this run), `resizes` and
`resize_configure_*`/`resize_first_frame_*` (0 here).

One row per run, header written on first append. Chart `fps`,
`interval_p95_ms`, `decode_mean_ms`, `wire_megabytes_per_sec` or
`seq_gaps` against `timestamp_utc` / `git_sha` to track progress.
Rows with `git_dirty=1` were measured on an uncommitted tree.

| column | meaning |
| --- | --- |
| `timestamp_utc`, `git_sha`, `git_dirty`, `host` | when / what tree / what machine |
| `width`, `height`, `scale`, `canvas_w/h` | requested logical size vs actual device canvas |
| `duration_s`, `frames`, `fps` | measured window (after warmup) |
| `interval_mean/p50/p95/p99/max_ms` | receipt-to-receipt frame interval at the client |
| `decode_mean/p95/max_ms` | Chunk decode and application, summed over each completed frame |
| `wire_bytes`, `wire_megabytes_per_sec` | framed bytes received (20 B header + payload per message) |
| `pixels_received`, `rects_received` | sum of damaged-rect area / rect count |
| `raw_frames`, `rle_frames` | raw and RLE pixel chunks, under the original CSV column names |
| `seq_first`, `seq_last`, `seq_gaps` | Server frame sequences seen. Gaps include captures with no changed pixels, which the server suppresses. |
| `config_count` | Viewport revisions first seen in the measured window |
| `events_hello/configure/cursor/bye/editor_state` | received stateful events in the measured window, by kind |
| `sent_hello/viewport/focus/ack/quit` | sent stateful events, whole session (acks ~= frames) |

Note: the capture client measures the wire + pixel decode. It does not
upload a GPU texture like the windowed `dumbClient` does - that cost is
deliberately excluded so the server/stream numbers stay comparable.

## Perf

`run.sh` wraps both server and capture in `perf record` (dwarf
call graphs where the kernel allows, flat profiles otherwise;
`BENCH_PERF=0` disables). Profiles land in
`bin/perf/<timestamp>/{server,capture}.perf.data` with flat
`*.functions.txt` reports beside them:

```sh
perf report -i benchmarks/clock4k/bin/perf/<ts>/server.perf.data
```

Sampling adds a little overhead; use `BENCH_PERF=0` for the
cleanest timing numbers.

## Chart it

```python
import csv, matplotlib.pyplot as plt
rows = list(csv.DictReader(open('benchmarks/clock4k/results.csv'))
plt.plot([r['timestamp_utc'] for r in rows], [float(r['fps']) for r in rows], 'o-')
plt.ylabel('fps'); plt.xticks(rotation=30); plt.tight_layout(); plt.show()
```
