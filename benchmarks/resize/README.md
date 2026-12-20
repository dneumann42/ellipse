# Bench: window resize (headless sway, real SDL3 events)

New benchmark? See `../README.md`.

One windowed Ellipse app on an isolated headless sway compositor
(`WLR_BACKENDS=headless`, own `XDG_RUNTIME_DIR`, software rendering).
No physical display, no X11, no socket: the resize path under test is
the desktop one, end to end:

`SDL setWindowSize` (driver plugin, in-process) -> sway accepts and
configures the toplevel -> SDL emits `EVENT_WINDOW_RESIZED` +
`EVENT_WINDOW_PIXEL_SIZE_CHANGED` -> GUI plugin `ensureGuiCanvas`
(canvas realloc when outgrown, `damageAll`, font re-raster via full
repaint, grow-deferral and present throttling during resize) ->
layout resolve + paint -> Vulkan present to the Wayland surface.

That is the same code and event flow as a desktop run; what differs
is only the display stack underneath (headless sway + Mesa llvmpipe
software Vulkan/EGL instead of a real compositor/GPU), so CPU-side
layout/paint/canvas costs transfer directly and present/compositor
costs are software-rendered. If a step's size is not reached within
1s (tiling sway ignoring a client size request), the driver falls
back to `swaymsg output HEADLESS-1 res WxH` plus `setWindowSize`.

## UI under test

A deliberately constraint-heavy tree (~700 widgets, rebuilt per
frame): title bar with search field and a 250ms live-size island;
sidebar (22 nav buttons, scroll panel, width clamped from the
viewport); center column (toolbar with a growing slider, stat
cards, a 16-chip flex row with mixed grow/shrink/min/max and
flipping justify, 3x3 card grid, a 240-row windowed table whose
visible rows/columns derive from the viewport, 24 slider rows,
depth-5 nested row/column tree, viewport-wrapped paragraph);
inspector (8 labeled sliders, swatch grid, scroll column);
status bar. All sizing goes through grow/shrink/`SizeLimits`,
container fractions, margins, gaps, scroll regions and table
windowing, so every resize re-runs tree construction, the flex
solver, damage and full repaint at the new size.

## Run

```sh
nimble benchResize             # 3840x2160 start, 12-step sequence, appends results.csv
sh benchmarks/resize/run.sh
SKIP_BUILD=1 sh benchmarks/resize/run.sh
BENCH_SEQUENCE=smoke BENCH_HOLD_MS=300 BENCH_WIDTH=640 BENCH_HEIGHT=480 sh benchmarks/resize/run.sh
```

Needs `sway` and `perf` (optional) on PATH. The runner starts its
own sway in a temp runtime dir and tears it down; your session is
untouched. `BENCH_PERF=0` disables profiling.

## Outputs (per run, in this directory)

- `results.csv` - one aggregate row appended per run (same schema
  as the clock bench, `bench=resize`). `decode_*`/`wire_*` are 0 in
  this mode (no socket); `pixels_received` is presented pixels
  summed over the run, `config_count` is canvas-size transitions,
  `events_configure` counts settled resizes.
- `steps/<ts>-<pid>.steps.csv` - one row per resize step:
  `configure_ms` (send -> drawable size first observed at target,
  i.e. canvas regen ready; driver polls at 1ms) and
  `first_frame_ms` (send -> first present at the new size,
  timestamped in the draw hook), plus hold presents/pixels.
  Note the canvas is grow-only (`ensureGuiCanvas` keeps the max
  size), so later shrink steps skip realloc - visible in the data.
- `events/<ts>-<pid>.events.csv` - driver milestones
  (`SDL_SET_WINDOW_SIZE`, `drawable_at_target`,
  `first_present_at_target`, optional `SWAYMSG_OUTPUT_RES`).
- `bin/perf/<ts>/server.perf.data` + `server.functions.txt` -
  perf profile of the server (flat unless call graphs are allowed).

## Perf

`perf record` wraps the server. Where the kernel allows call
graphs (`perf_event_paranoid` / container policy) it records dwarf
graphs; otherwise it falls back to flat profiles automatically and
say so. Inspect either with:

```sh
perf report -i benchmarks/resize/bin/perf/<ts>/server.perf.data
perf report -i benchmarks/resize/bin/perf/<ts>/server.perf.data --children | head
```

First full run (3840x2160, 12 steps): configure mean/p95
10.4/22.3 ms, first-present mean/p95 5.0/9.0 ms. Flat profile top:
`system::rawAlloc`, layout `eqcopy_`/`eqdestroy_` (LayoutNode seq
copying in per-frame tree construction), `runtime::placeBoxes`,
`cellmaps::add` (the kiwiberry constraint solver).
