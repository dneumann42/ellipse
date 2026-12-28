# Scroll views

Ellipse has three scrolling mechanisms plus one ready-made list
widget. They differ in who measures the content and where they are
safe to use — picking the right one is most of the job:

| Mechanism | You give it | Content height | Safe in modals/popovers? | Use for |
|---|---|---|---|---|
| `column(grow = 1, overflowY = OverflowMode.Auto)` | nothing (fills its parent) | measured by layout | yes (it is ordinary layout) | app pages, panes, sidebars — the default |
| `scrollArea(key, position, width, height)` | a body block | auto-measured | **no** (layer 0 only, see below) | fixed-size panels at the top level |
| `ScrollView(id, width, height, contentHeight, position, content)` | a content proc + height | caller-measured, or `-1` to auto-measure | yes | dialogs, popovers, hosted panes, split views |
| `ScrollPanel(key, items, position, visible, horizontal)` | a string list | fixed pitch (30px rows) | yes (built on `ScrollView`'s mechanism) | simple uniform lists |

Whichever you pick, the vocabulary is the same:

- **content** — total height of the scrollable content, in pixels.
- **page** — the visible height of the viewport.
- **offset** — how far the content is scrolled, in pixels.
  The maximum useful offset is `max(0, content - page)`; when
  `content <= page` there is nothing to scroll and no bar is drawn
  in `Auto` mode.
- **`ScrollPosition`** — the caller-owned scroll state:
  `offset` is the logical destination, `shownOffset` is what is
  actually painted right now (the spring animates between them;
  wheel and drags glide, programmatic writes snap). One position
  per scroller, stored in your app state like any other value —
  a fresh local `var` in a widget proc resets every frame.
- **keys/ids** — every scroller takes a stable unique key
  (`"scroll/page"`). Viewport and track ids are derived from it
  (`childId(key, "viewport")`, `childId(key, "track")`), which is
  also how you address the scroller for readouts and resets.

## 1. The filling scroller (`overflowY`) — start here

If the scroller should fill the space its parent gives it (a page,
a sidebar, a pane), do not hand it a height at all. Put
`overflowY = OverflowMode.Auto` on a growing container and the
runtime owns everything: measuring, wheel routing, the scrollbar,
and resize behaviour.

```nim
widget PageView(state: var AppState) -> WidgetNode {.Region.}:
  currentUi().gui.build:
    column(grow = 1, overflowY = OverflowMode.Auto):
      PageBody(state)

proc buildUi(ui: var WidgetUi, root: var WidgetNode,
             state: var AppState) =
  root = ui.build:
    PageView(state)
```

The scroller must live **inside a Region** — a `{.Region.}` widget
proc like the gallery's page widget, or an explicit `region(id)`
wrapper (the `testRuntime` shape). A bare root column in `buildUi`
resolves its full content height beyond the viewport but never gets
a scroll axis or a bar: measured headlessly, the wrapped shapes
wheel-scroll (~525px in the probe) while the root shape does not
move at all. This is the most common filling-scroller mistake.

Inside a tight pane (dock/split-view), the container's automatic
minimum size can refuse to shrink below its content. Add the
explicit zero minimum — the standard escape hatch (uisnap's panes
all do this):

```nim
widget PaneView(state: var AppState) -> WidgetNode {.Region.}:
  Column(gap = 2'px, padding = 6'px, overflowY = OverflowMode.Auto, grow = 1,
    limits = SizeLimits(min: px(0))):
    Label("Pane line one", size = 13, height = 22)
    Label("Pane line two", size = 13, height = 22)
```

The modes (`OverflowMode` in `ellipse/ui/layouts`):

| Mode | Bar | Wheel scrolls? | Use |
|---|---|---|---|
| `Visible` (default) | no | no — content spills | normal containers |
| `Auto` | only when content overflows | yes | pages and panes (default choice) |
| `Scroll` | always | yes | fixed chrome that must keep its track |
| `Hidden` | never | yes | wheel-only scrollers (no visible bar) |
| `Clip` | no | no — clipped | inner viewports you shift yourself (e.g. table bodies) |
| `Inherit` | — | — | "take the `overflow` param / parent" (the default for `overflowX`/`overflowY`) |

Setting a scrollable mode on one axis promotes the other axis from
`Visible`/`Clip` to `Auto`, so `overflowY = Auto` alone gives you a
vertically scrolling, horizontally clipping column — usually what
you want.

There is no `ScrollPosition` to store here; the region *is* the
scroller. Control and read it through the runtime with the
region's id (for a `buildUi` root page, `rt.currentRegion()`):

```nim
if pageChanged:
  rt.scrollTo(rt.currentRegion(), 0'f32)   # snap back to top on tab switch

let m = rt.scrollMetrics(widgetId("page")) # (offset, content, page)
```

`scrollTo` snaps (no spring travel) and clamps to the limit; the
gallery uses it exactly this way to reset its page scroller when
the tab changes, so pages don't glide across documents.

## 2. `scrollArea` — a fixed-size region with auto-measured content

`scrollArea` is a template: you give it a key, a `ScrollPosition`,
and a size, and build the body inside it. Content height is
measured from layout — no manual arithmetic, even for variable
heights:

```nim
widget NestedList(state: var AppState) -> WidgetNode {.Region.}:
  scrollArea("scroll/inner", state.nestedScroll, 480, 180):
    var lines: seq[WidgetNode]
    for i in 0 ..< 30:
      lines.add Label(&"Nested line {i + 1}", size = 14, height = 26)
    column(lines, gap = 0'px, padding = 6'px)
```

Two rules make it work:

- **Build the body inside the block** — or delegate to a widget
  proc called inside the block. A node built *outside* and handed
  in does not paint at all (verified by pixel probe in the
  gallery's colour page: bounds resolve, but no commands reach the
  canvas). The gallery's page scroller delegates to a
  `ScrollContent` widget for exactly this reason:

```nim
widget ScrollPage(state: var AppState) -> WidgetNode {.Region.}:
  let area = scrollArea("scroll/page", state.pageScroll, 480, 320):
    ScrollBody(state)
  column([area], gap = 8'px, align = AlignStart)
```

- **Leave it at layer 0.** `scrollArea` replays its content as a
  free-standing region; inside a modal or popover (layer ≥ 1) that
  replayed segment vanishes. Overlays are what `ScrollView` is for
  (§3). Nested `scrollArea`s inside a `scrollArea` are fine — the
  wheel goes to the innermost scroller under the pointer, and a
  consumed wheel does not wake the enclosing scroller's readers.

`scrollArea` also paints a `theme.panel` background behind the
content. If you hand-roll the same shape, paint the background
*before* entering the region — commands replay in enqueue order,
so a background painted after would cover the content (this is
commented in `scrollArea` itself).

## 3. `ScrollView` — measured height, modal-safe

`ScrollView` is a widget, not a template:

```nim
widget ScrollView(id: WidgetId, width: float32, height: float32,
                  contentHeight: float32, position: var ScrollPosition,
                  content: ScrollContent) -> WidgetNode
```

`content` is a closure returning the content node; it is invoked
inside the viewport region, so it replays at the current
shift — which is why it is safe inside modals, popovers, and
hosted panes (`SceneCanvas`, dock panes) where `scrollArea` is not.

A complete minimal app (the same shape as pazuzu's label app, but
scrolling):

```nim
import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

type AppState = object
  listScroll: ScrollPosition

widget LogView(state: var AppState) -> WidgetNode {.Region.}:
  let rowH = 26'f32
  let content = proc(): WidgetNode =
    var rows: seq[WidgetNode]
    for i in 0 ..< 100:
      rows.add Label("Line " & $i, size = 14, height = rowH)
    column(rows, gap = 0'px, width = px(320), align = AlignStart)
  ScrollView(widgetId("log"), 320, 200, 100 * rowH, state.listScroll, content)

plugin App:
  var appState = AppState()

  proc load(app: var Application) =
    discard app.setWindowTitle("pazuzu")

  proc buildUi(ui: var WidgetUi, root: var WidgetNode,
               appState: var AppState) =
    root = ui.build:
      column(gap = 12'px, padding = 20'px):
        Label("pazuzu", size = 26, height = 40)
        LogView(appState)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "pazuzu",
    title: "pazuzu", size: vec2(640, 420)))
```

Parameter notes:

- `width` is the *content* width. The rendered widget is wider by
  the scrollbar: `width + ScrollbarWidth (9) + ScrollbarGap (4)`.
  Budget for it, or subtract it yourself as `ComboBox`/`Menu` do
  (`rowsWidth = listWidth - ScrollbarWidth - ScrollbarGap`).
- `contentHeight` is measured by you, in the same pixels the
  content will occupy — with fixed row pitches that is exact
  (`items.len * pitch`, plus padding/gaps). Under-measure and the
  last rows are unreachable; over-measure and the bar thumb lies.
  For markdown there is a helper (§3.1).
- Pass `-1` for `contentHeight` to auto-measure from the previous
  frame's layout. Convenient for variable content; expect the
  first frame to measure 0 and settle on frame two.
- Pass `-1` for `height` and the viewport height follows whatever
  the parent layout imposed last frame — the split-view pane case.
- Height `<= 0` or content `<=` page: no bar, offset clamps to 0.
  `ScrollView` is vertical only; for horizontal scrolling use
  `ScrollPanel`/`Table` (§4, §5) or `overflowX` on a container.

### 3.1 Markdown articles

`markdownHeight(text, width, font)` computes the exact rendered
height, so a `Markdown` widget and its `ScrollView` agree:

```nim
widget ArticleView(text: string, width: float32,
                   state: var AppState) -> WidgetNode {.Region.}:
  let contentH = markdownHeight(text, width, currentUi().font)
  ScrollView(widgetId("article"), width, 300, contentH, state.articleScroll,
    proc(): WidgetNode = Markdown(text, width))
```

### 3.2 Inside a modal

Because the viewport region replays its content at the shift, a
`ScrollView` works as modal body where a `scrollArea` would vanish.
Call `Modal` every frame and discard the result (its body is a node
seq, so build the scroller first):

```nim
widget DialogDemo(state: var AppState) -> WidgetNode {.Region.}:
  let rowCount = 20
  let content = proc(): WidgetNode =
    var lines: seq[WidgetNode]
    for i in 0 ..< rowCount:
      lines.add Label("Option " & $i, size = 14, height = 26)
    column(lines, gap = 0'px, width = px(260), align = AlignStart)
  let scroller = ScrollView(widgetId("dialog/list"), 260, 156,
    rowCount.float32 * 26, state.dialogScroll, content)
  discard Modal("dialogdemo", "Pick one", @[scroller], [], width = 320)
  currentUi().gui.build:
    Label("behind the dialog", size = 14, height = 22)
```

This is the mechanism `ComboBox` and `Menu` use for their popup
lists (they switch to a `ScrollView` only when the list exceeds the
viewport, and cap height at the viewport height minus a margin).

## 4. `ScrollPanel` — a ready-made uniform list

`ScrollPanel` is the batteries-included string list: fixed row
pitch (30px vertical; 142×86px cells horizontal), automatic
viewport slicing, scrollbar included. Reach for it before hand-rolling §5:

```nim
widget ScrollListDemo(state: var AppState) -> WidgetNode {.Region.}:
  ScrollPanel("controls/scrolllist",
    ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta"],
    state.panelScroll, visible = 4)

widget StripDemo(state: var AppState) -> WidgetNode {.Region.}:
  ScrollPanel("panel/strip", ["Alpha", "Beta", "Gamma"]
    , state.stripScroll, visible = 4, horizontal = true)
```

`visible` is the number of fully-shown items (the page size);
width is fixed at 280px vertical. The moment rows are not uniform
strings — buttons, mixed heights, selection — move to §5 (or to
`Table`/`Tree`, which already implement viewport slicing with their own
internal scroll positions).

## 5. Large lists: slice rows to the viewport yourself

Building 10,000 row widgets per frame is the classic scroller
footgun. The pattern `ScrollPanel` and `Table` use: compute the
visible slice from the offset, build *only those rows*, and shift
the viewport by the partial-row remainder:

```nim
widget ViewportList(items: seq[string],
                    position: var ScrollPosition) -> WidgetNode {.Region.}:
  const RowH = 30'f32
  let page = 150'f32
  let content = items.len.float32 * RowH
  let viewId = widgetId("big/viewport")
  let trackId = widgetId("big/track")
  let shown = scrollWindowOffset(viewId, trackId, content, page, position)
  let slice = visibleItems(shown, page, RowH, items.len)
  let win = scrollWindow(viewId, 280, page,
      vec2(0, slice.a.float32 * RowH - shown)):
    var rows: seq[WidgetNode]
    for i in slice:
      rows.add Label(items[i], size = 15, height = RowH)
    column(rows, gap = 0'px, width = px(280), align = AlignStart)
  let track = scrollBarNode(trackId, content, page, position)
  Row([win, track], id = widgetId("big"), gap = px(ScrollbarGap),
    align = AlignStart)
```

The pieces (`ellipse/ui/widgets/scrollbar.nim`):

- `scrollWindowOffset(hitId, trackId, content, page, position)` —
  registers the axis with the runtime (wheel/hover hit area =
  `hitId`, usually the viewport id) and returns the *shown* offset,
  clamped so you never build rows past either end.
- `visibleItems(offset, page, pitch, count)` — the inclusive slice
  of rows intersecting `[offset, offset + page)`, clamped to
  `0 ..< count`. One extra row at the edges is included on purpose,
  so partial rows paint correctly during the glide.
- `scrollWindow(viewId, width, height, shift)` — the template that
  enters the viewport region and applies `shift`; the shift is
  `firstRow * pitch - shown`, the negative remainder that slides
  the slice smoothly instead of in whole-row jumps.
- `scrollBarNode(trackId, content, page, position)` — the track
  widget (with hover tooltip). `horizontal = true` for an X axis.

Fixed pitch is what makes this exact. Variable-height rows need
prefix-sum heights instead of `count * pitch` — keep the pitch
fixed if you can; almost every list that scrolls well in Ellipse
(`ScrollPanel` 30px, `Table` `RowHeight + 1`, `Tree` rows) does.

## 6. Programmatic control

You own `position`, so scrolling from code is writing `offset`.
The next build syncs it into the spring (snapping the display);
always clamp to `0 .. max(0, content - page)`:

```nim
proc resetToTop(position: var ScrollPosition) =
  position.offset = 0

proc clearScroll(position: var ScrollPosition) =
  position = ScrollPosition()   # forget a stale offset entirely

proc followTail(position: var ScrollPosition; content, page: float32) =
  ## keep a log/output view pinned to the newest line
  position.offset = max(0'f32, content - page)
```

Canonical uses, all from the codebase:

- **Reset on filter/sort/page change.** The gallery's table sort
  header sets `scroll.offset = 0` when a sort toggles; its page
  switcher snaps the filling scroller to 0 (§1). A scroller that
  keeps its offset into a different document is a bug users feel
  instantly.
- **Follow-tail for logs.** The streaming client's build-output
  view sets `errorScroll.offset = bodyH` every frame while
  auto-scroll is on (the runtime clamps it to the limit).
- **Ensure-visible on selection change** (keyboard navigation,
  tree/menu cursor movement). The tree's version, generalised:

```nim
proc ensureVisible(position: var ScrollPosition; index: int;
                   rowH, page, content: float32) =
  let top = index.float32 * rowH
  if top < position.offset:
    position.offset = top
  elif top + rowH > position.offset + page:
    position.offset = top + rowH - page
  position.offset = clamp(position.offset, 0'f32, max(0'f32, content - page))
```

- **Reset when a popup (re)opens.** `ComboBox` zeroes its scroll
  offset each time the popup opens, so a long list starts at the
  top instead of wherever you left it last time.

Read-back: `position.offset` is the logical target (what you set,
or where the wheel is heading); `position.shownOffset` is the
spring's current displayed value and lags during a glide. For
readouts ("scrolled 320 of 900px") either works if you are
consistent; tests usually assert after settling (§8).

For `scrollArea` scrollers there is also a live readout through
the runtime — but a region only reruns when something it read
changes, so subscribe explicitly with a `ScrollRead` note (this is
the gallery's `ScrollReadout`):

```nim
widget ScrollReadout(key: string) -> WidgetNode {.Region.}:
  rt.note(ScrollRead, widgetId(key))
  let m = rt.scrollMetrics(widgetId(key))
  Label(&"Offset {int(m.offset)} of {int(max(0'f32, m.content - m.page))} px",
    size = 13, height = 22)
```

Without the `note`, the label builds once and goes stale while you
scroll — the single most common scroll bug after the modal one.

## 7. Nesting

Scrollers nest fine (the gallery has a scroll area inside its page
scroller, with its own readout). Rules of thumb:

- The innermost scroller under the pointer wins the wheel; a
  consumed wheel does not wake outer regions ("a consumed wheel
  does not wake an enclosing wheel reader" is a tested guarantee).
  Once the inner scroller hits its limit, the wheel chains outward
  (spring "tug" at the ends springs back).
- Every level needs its own key and its own `ScrollPosition`
  (or `overflowY` region) — never share one position between two
  viewports.
- Build the inner scroller *inside* the outer one's body
  (delegation rule from §2 applies at every level).
- A filling scroller (§1) inside a `scrollArea` body works; a
  `scrollArea` inside a filling scroller works. `ScrollView` works
  anywhere.

## 8. Testing scroll headlessly

`ellipse/ui/testing`'s `UiSim` drives frames with scripted wheel
input. The spring glides over real time, so wheel a few frames,
then `idle()` until it settles before asserting (pattern from
`tests/testMarkdownScroll.nim`):

```nim
var position: ScrollPosition
let viewId = childId("test/scroll", "viewport")
let sim = newUiSim(proc(): WidgetNode =
  let content = proc(): WidgetNode =
    var cells: seq[WidgetNode]
    for i in 0 ..< 20:
      let cellId = widgetId("test/scroll/m" & $i)
      cells.add box(cellId, id = cellId, width = px(180), height = px(20))
    Column(cells, gap = 0'px, width = px(200), align = AlignStart)
  ScrollView(widgetId("test/scroll"), 200, 100, 400, position, content))
discard sim.idle()
discard sim.idle()
let viewport = sim.bounds(viewId)
let centre = viewport.xy + viewport.wh * 0.5'f32
for i in 0 ..< 3:
  discard sim.frame(WidgetInput(pointer: centre, wheel: vec2(0, -4)))
for i in 0 ..< 12:
  sleep(16)
  discard sim.idle()
check position.offset > 0
```

`tests/testRuntime.nim` covers the filling-scroller side the same
way (advance a fake clock until `scrollMetrics("page").offset`
lands exactly on the target). Assert on `offset`/`scrollMetrics`,
not on pixels — the layout bounds follow from them.

## 9. Good-practice checklist

- Default to a filling scroller (§1) for anything that should take
  the available space; reach for `scrollArea`/`ScrollView` when a
  fixed viewport is the design.
- One `ScrollPosition` per scroller, in long-lived app state,
  keyed by a stable `"section/name"` id. Never a widget-local.
- Fixed row pitch wherever possible — it makes `contentHeight`
  exact arithmetic instead of measurement. Variable content:
  auto-measure (`scrollArea`, or `contentHeight = -1`) and accept
  the one-frame settle.
- Build scroll content inside the region (or the `content` proc);
  hand in delegated widget calls, never prebuilt nodes.
- Modal/popover/hosted pane? `ScrollView`, never `scrollArea`.
- Viewport-slice lists beyond a few hundred rows (§5); never build the
  whole model as widgets.
- Reset the offset on page/filter/sort changes; ensure-visible on
  selection changes; follow-tail only behind an explicit toggle.
- Subtract the scrollbar (`ScrollbarWidth + ScrollbarGap`) when a
  fixed total width matters.
- Subscribe readouts with `rt.note(ScrollRead, key)` or they freeze.
- Test with scripted wheel frames and a settle loop (§8).

## 10. Troubleshooting

- **Content vanishes in a dialog/popover.** `scrollArea` at
  layer ≥ 1 (§2). Switch that scroller to `ScrollView`.
- **No scrollbar appears.** Either `content <= page` (nothing to
  scroll — correct), the mode is `Visible`/`Clip`, a filling
  scroller's parent never actually constrained it (missing
  `grow = 1`, or the `px(0)` minimum in a pane), or the scroller is
  a bare `buildUi` root column with no Region ancestor (§1 — it
  lays out overflowing content but cannot scroll).
- **Nested `overflowY` container doesn't scroll.** Putting
  `overflowY = Auto` on a plain inner container inside an outer
  Region widget does nothing: containers are not regions, so no
  scroll axis is ever created for them (measured: 0px wheel
  movement). The inner scroller must be its own region — a
  `{.Region.}` widget proc, or wrap the inner column in
  `region(widgetId("exec/scroll")):` inside the builder (both
  measured scrolling ~520px for the same wheel input). The builder
  `column` has no `id` param; regions come from widget procs or
  `region(id)`.
- **Last rows unreachable / bar thumb too big.** `contentHeight`
  under-measured: you forgot gaps, padding, or the scrollbar
  allowance. Recompute from the same pitch the rows are laid out
  with, or auto-measure.
- **Page height wrong in a split view.** Pass `height = -1` to
  `ScrollView` so it follows the imposed height instead of your
  literal.
- **First frame flashes un-scrolled, then settles.** Auto-measure
  (`-1`) reads last frame's layout — 0 on frame one. Pass an exact
  measured height when you can (§3.1 for markdown).
- **Readout frozen while scrolling.** Missing
  `rt.note(ScrollRead, …)` (§6).
- **Wheel scrolls the outer page, not my list.** The inner widget
  is not a real scroller region (plain clipped column), or the
  pointer is over the scrollbar track rather than the content.
  Confirm the inner widget is `ScrollView`/`scrollArea`/`overflowY:
  Auto` with its own key.
- **Scroll position lost on rebuild.** The `ScrollPosition` is a
  local, or the key changes between frames (ids built from loop
  counters that reorder). Hoist the position into app state and
  key scrollers by stable names (§9).