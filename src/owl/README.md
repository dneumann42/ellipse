# Ellipse applications in Owl — API tour

Write full Ellipse applications in [Owl](https://github.com/dneumann42/owl-lang):
every Ellipse widget, custom widgets drawn from Owl, dialogs, trees,
the tree editor — driven from Owl code, in both `owl -r` (JIT,
hotpatchable) and compiled binaries (`owl --build --no-eval`,
clang/LLD-linked, no LLVM/JIT at runtime).

This is distinct from Owl's own `owl.Ui` framework: widgets here are
Ellipse's Nim widgets rendered through Ellipse's Artist2D.

## Build + run

```sh
# in ellipse/: build the ABI library and install the Owl modules
# (src/owl/ellipse.owl, src/owl/ellipseRaw.owl -> ~/.local/owl/ellipse/)
nimble owlLib                      # bin/libellipse_owl.so
nimble owlInstall

# counter example, JIT mode (owl binary from the sibling owl/ checkout)
LIBRARY_PATH=$PWD/bin LD_LIBRARY_PATH=$PWD/bin \
  ../owl/bin/owl -r src/owl/examples/ellipse-counter.owl

# compiled mode (the --no-eval binary links -lellipse_owl via clang/LLD)
LIBRARY_PATH=$PWD/bin \
  ../owl/bin/owl --build --no-eval src/owl/examples/ellipse-counter.owl -o counter
LD_LIBRARY_PATH=$PWD/bin ./counter
```

`LIBRARY_PATH` is needed at Owl build time so LLD finds
`-lellipse_owl` (declared by `native-library "ellipse_owl"` in
`ellipse.EllipseRaw`); `LD_LIBRARY_PATH` at run time. Installing
`libellipse_owl.so` into a system library directory (plus `ldconfig`)
makes both unnecessary. The Owl modules (`ellipse.Ellipse`,
`ellipse.EllipseRaw` in `src/owl/`) ship with Ellipse; apps load them
with `require ellipse` after `nimble owlInstall` (or a symlink of
`src/owl/` to `~/.local/owl/ellipse/`).

## The frame loop

Owl owns `main()` and the loop; Ellipse exposes a steppable host:

```owl
require ellipse
use ellipse.Ellipse import [ellipse-run button column label px row activated]

count := &+ 0

fun screen {
    (column {
        gap : (px 8)
        padding : (px 12)
        (label "Ellipse + Owl counter" (size : 24))
        (row {
            (button "dec" "-")
            (label "count: \(@ count)")
            (button "inc" "+")
        })
        when (activated "inc") { count = (+ (@ count) 1) }
        when (activated "dec") { count = (- (@ count) 1) }
    })
}

(ellipse-run "Counter" 640 420 screen)
```

`ellipse-run title width height build` opens the window and loops
`poll → build → present` (16 ms poll timeout default; pass
`(timeout : -1)` to block indefinitely when idle). For manual
control use `open-app`, `poll-frame`, `present-frame`, `abort-frame`,
`close-app`. An Owl error raised during `build` aborts the
half-built frame and re-raises after cleanup.

Build rules that matter:

- Widget calls are only valid between `poll-frame` and
  `present-frame`, on the main thread. Node handles returned by
  widget calls are valid until `present-frame`.
- Query events (`activated`, `picked`, …) in the same frame, right
  after the widget call.
- The root column flex-shrinks to the window height: tall pages
  belong in a `scroll-area` (see the gallery).

## Containers + layout

Commands with blocks, like Owl's own UI DSL. Inside the block,
`name : value` forms set layout properties; everything else is a
child form executed in order:

```owl
(column {
    gap : (px 8)
    padding : (px 12)          ; or (inset …) via as-padding values
    justify : justify-center   ; justify-start/center/end/space-*
    align : align-start        ; align-stretch/start/center/end
    width : (px 400) height : (px 200)
    ...
})
```

Commands: `row`, `column`, `box`, `section`, `toolbar`, `card-row`,
`card` (+ nested `actions { … }`), `dialog` (+ nested `footer`),
`modal` (+ `footer`), `tabbed`, `scroll-area`, `canvas`, `tip`.
Every container also has explicit `row-begin`/`row-end`-style
functions for programmatic construction. Lengths: `px`, `pt`, `vw`,
`vh`, `cw`, `ch`, `fraction n d`; plain numbers mean px. Post-hoc
layout on any node handle: `with-size`, `with-grow`, `with-limits`,
`with-gap`, `with-padding`, `with-justify`, `with-align`.

## Widgets

All Ellipse widgets are exposed. Three binding patterns:

- **Stateless/value** (`label`, `button`, `icon`, `badge`, …): call
  the function, query events by key:
  `(button "inc" "+")`, `(activated "inc")`, `(hovered "inc")`.
- **Two-way** (`checkbox`, `switch`, `text-field`, `number-field`,
  `slider`, `combo-box`, `multi-select`, `color-picker`, `tab-strip`):
  pass an `&+` cell; the wrapper syncs it from Ellipse after the
  call. Change detection: `text-changed`, `bool-changed`,
  `float-changed`, `color-changed`, `picked`/`picked-index`.
- **Lists/complex** (`tree`, `data-table`, `menu-tree`, `scroll-panel`):
  pass ordinary Owl lists (built with `tree-node`, `table-column`,
  `menu-item` helpers). State lives in the ABI keyed by widget key;
  accessors: `tree-selected`, `tree-state-expand/collapse`,
  `table-selected`, `table-set-sort`, `scroll-offset/set`, ….

Dialogs and popups: `dialog`/`modal` commands, `popover`,
`tooltip`/`tooltip-rows`/`tip`, immediate `toast`, and queued
`message-box` (poll with `message-poll`, answer via
`message-answer`/`message-text`). File dialogs are async:
`open-file`/`save-file`/`open-folder`, collect with
`file-dialog-poll` (record with `outcome`/`paths`/`filter`/`message`).

The tree editor: `tree-editor-new "a.nim" source` creates a state
(vendored nifkit/niftree drivers), `tree-editor` draws it,
`tree-editor-text` reads and `tree-editor-set-text` replaces the
document, `tree-editor-rejected` reports the last rejected edit.

Palettes and textures: `palette-pico8`, `palette-new/add/get/parse/
format/save/load`, `color-picker` takes a palette handle;
`texture-load` + `draw-texture`.

## Custom widgets in Owl

A custom widget is an Owl function: open a `box`, draw relative
commands against its key, query input. Draw coordinates are
fractions of the resolved draw area (plus pixel offsets in
`DrawArea`), so shapes survive resizing:

```owl
fun gauge key String value &+Number {
    (box key (px 230) (px 96) {
        (draw-fill key (theme-panel) (radius : 10))
        (draw-arc key (theme-field) 0.75 4.71239 (thickness : 10))
        (draw-arc key (theme-accent) 0.75 (* 4.71239 (/ (@ value) 100)) (thickness : 10))
        (draw-text key "gauge \(@ value)" 14 (theme-text)
            (area : (area-inset 10 30 10 0)))
    })
    when (press-in key) {
        when (widget-has-bounds key) {
            value = (* 100 (/ (press-x) (widget-w key)))
        }
    }
}
```

Draw API: `draw-fill`, `draw-rect`, `draw-outline`, `draw-ellipse`,
`draw-arc`, `draw-line`, `draw-triangle`, `draw-polygon`,
`draw-shadow`, `draw-text`, `draw-texture`, `draw-icon`, with
`full-area`/`area-inset` areas and packed colors (`pack-color`,
`parse-color`, `theme-*` getters). Input: `hovered`, `press-in`
(+ `press-x/y`), `capture`/`capturing`, `wheel-over` (+ `wheel-x/y`),
`pointer-x/y`, `key-pressed`, `take-key`, `focus-key`, and
previous-frame `widget-x/y/w/h` bounds. Call `press-in` every frame
for the widget (first-frame presses need the interest noted before
bounds exist, as in Nim).

## ABI shape

`libellipse_owl.so` exports 260 `ellipse_*` C functions
(`third_party/ellipse_owl.h`): scalars, C strings, and opaque handles
only — no structs by value, no callbacks into Owl. That is what
lets one ABI serve both the JIT (dlopen) and `--no-eval` binaries
(direct link). `ellipse_owl_abi_version()` reports `(major<<16)|minor`;
`ellipse.Ellipse` checks it at `open-app`. Failures return 0/nil with a
message from `ellipse_last_error`, raised as Owl errors by wrappers.

Regenerate after changing the ABI (`src/ellipse/owl/abi/*.nim`):
`nimble owlGen` (rewrites the header + `src/owl/ellipseRaw.owl`),
then `nimble owlInstall` so `~/.local/owl/ellipse` picks the binds up.

Tests: `nimble owlAbiTest` (headless interaction), `nimble
owlContract` (C consumer), `nimble owlTest` (`tests/owl/owl_cli_test.sh`:
JIT + compiled counter end-to-end against `../owl`).

## Layout

The dependency runs one way: Ellipse knows Owl (builds against the
sibling `../owl` checkout for `owlGen`/`owlTest` and the examples);
Owl the language knows nothing about Ellipse. Everything
Ellipse-side lives in this repo:

- `src/ellipse/owl/host.nim` — steppable Nim host (`OwlHost`),
  no C ABI surface.
- `src/ellipse/owl/abi.nim` + `abi/{state,app,containers,builders,events,widgets,dialogs,draw}.nim`
  — the C ABI implementation, split by concern.
- `third_party/ellipse_owl.h` — generated public C header (Ellipse-owned;
  not part of, or written into, the owl-lang repo).
- `src/owl/ellipse.owl` — hand-written high-level Owl API;
  `src/owl/ellipseRaw.owl` — generated raw binds; `src/owl/examples/` — apps.
- `tools/gen_owl_abi.py` — generates the header + raw binds.
- `tests/owl/` — ABI, C-contract and CLI end-to-end tests.

## Limitations

- No C→Owl callbacks in v1: tree row dragging predicates are off,
  rich tooltips are built by `tip` capture blocks (register while
  hovered), and widget event *handlers* are queries, not callbacks.
- `scroll-area` inside a `modal` inherits Ellipse's layer bug —
  use `scroll-panel` there.
- Layer-shell windows: the `flags` bit is reserved in v1 (plain
  window always).
- Linux only, matching both projects.