## SplitView: a standalone two-pane container with a draggable
## divider. Not part of the dock: the application owns the split
## state (`splitSize` px along the split axis, plus the drag
## bookkeeping) and this widget only lays the panes out and drags
## the divider between them.
##
## `vertical = true` stacks the panes (first above second, divider
## dragged along Y); false puts them side by side (divider along X).
## The first pane is pinned to `splitSize` px on the split axis, the
## second takes the rest. A `splitSize` of 0 or less seeds
## `defaultSize` on first use, and the size always clamps to
## [`minFirst`, total - divider - `minSecond`]. The total is the
## last layout's measured container length (a 1px measure strip at
## the trailing edge: regions have no bounds of their own, boxes
## do); the window viewport stands in until the first layout lands.

import std/math
import ./[context, tooltip]

type
  SplitViewState* = object
    ## split + drag bookkeeping, owned by the caller so it survives
    ## region replays between frames
    active*: bool
    startPos*: float32 ## pointer coordinate along the split axis at press
    startSize*: float32 ## split size at press
    lastSize*: float32 ## split size applied by the last layout
    total*: float32 ## container axis length measured last layout (0 = unknown)

widget SplitView(key: string, first: WidgetNode, second: WidgetNode,
                 splitSize: var float32, state: var SplitViewState,
                 vertical = true, defaultSize = 280'f32,
                 minFirst = 64'f32, minSecond = 64'f32,
                 dividerSize = 6'f32) -> WidgetNode {.category = "layout", Region.}:
  let dividerId = childId(key, "divider")
  let endId = childId(key, "end")
  let cursor = if vertical: CursorKind.NsResize else: CursorKind.EwResize
  if splitSize <= 0:
    splitSize = defaultSize
  ## measure the container from last layout's boxes: the pinned
  ## first pane puts the container start at divider start minus the
  ## size that layout applied (`lastSize`), and the trailing strip
  ## sits at the container end
  let divB = widgetBounds(dividerId)
  let endB = widgetBounds(endId)
  if divB.isSome and endB.isSome and state.lastSize > 0:
    let containerStart =
      (if vertical: divB.get.y else: divB.get.x) - state.lastSize
    let containerEnd =
      if vertical: endB.get.y + endB.get.h else: endB.get.x + endB.get.w
    state.total = containerEnd - containerStart
  ## pressIn/capturing run unconditionally, even before the first
  ## layout bounds exist: noting the interest is what wakes this
  ## region on the press frame (same pattern as the dock splitters)
  noteCursor(dividerId, cursor)
  tooltip(dividerId, "Drag to resize the panes")
  let press = pressIn(dividerId)
  if press.isSome and not pointerUsed:
    pointerUsed = true
    capture(dividerId, cursor)
    state.active = true
    state.startPos = if vertical: press.get.y else: press.get.x
    state.startSize = splitSize
  elif state.active:
    let cap = capturing(dividerId)
    if cap.isSome:
      let pos = if vertical: cap.get.y else: cap.get.x
      splitSize = state.startSize + (pos - state.startPos)
    else:
      state.active = false
  ## clamp against the measured total (window viewport until the
  ## first layout lands); the second pane keeps `minSecond`
  let vp = viewport()
  let total = if state.total > 0: state.total
              elif vertical: vp.h
              else: vp.w
  if total > 0:
    ## -1: the trailing measure strip takes 1px of second-pane space
    let maxFirst = max(minFirst, total - dividerSize - 1 - minSecond)
    splitSize = clamp(splitSize, minFirst, maxFirst)
  state.lastSize = splitSize
  let hot = state.active or hovered(dividerId)
  let ink = if hot: theme.accent else: theme.border
  let divider = currentUi().gui.build:
    box(dividerId, id = dividerId,
        width = if vertical: px(0) else: px(dividerSize),
        height = if vertical: px(dividerSize) else: px(0), shrink = 0):
      fill(ink, 1, if vertical: insetArea(0, 2, 0, 2)
                   else: insetArea(2, 0, 2, 0))
  let endStrip = currentUi().gui.build:
    box(endId, id = endId,
        width = if vertical: px(0) else: px(1),
        height = if vertical: px(1) else: px(0), shrink = 0):
      discard
  var firstNode = first
  var secondNode = second
  if vertical:
    firstNode.setNodeSize(px(0), px(splitSize))
  else:
    firstNode.setNodeSize(px(splitSize), px(0))
  firstNode = firstNode.withSizing(grow = 0, shrink = 0,
    limits = SizeLimits(min: px(0)))
  secondNode = secondNode.withSizing(grow = 1, shrink = 1,
    limits = SizeLimits(min: px(0)))
  if vertical:
    column([firstNode, divider, secondNode, endStrip], gap = 0'px)
      .withSizing(grow = 1, limits = SizeLimits(min: px(0)))
  else:
    row([firstNode, divider, secondNode, endStrip], gap = 0'px)
      .withSizing(grow = 1, limits = SizeLimits(min: px(0)))
