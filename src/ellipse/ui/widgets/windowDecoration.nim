## Generic window-decoration bar: draggable title area plus
## minimize / fullscreen / close glyph buttons (all opt-out-able),
## with optional trailing host buttons (dock undock/redock, ...).
## The host owns what the buttons mean via WindowActions callbacks:
## in-app hosts toggle fills/collapses, external hosts forward native
## window requests to the overlay helper (sway scratchpad etc).

import ./[context, icon, icons, tooltip]

type
  WindowActions* = object
    onClose*, onMinimize*, onFullscreen*: proc() {.closure.}
    showClose*: bool = true
    showMinimize*: bool = true
    showFullscreen*: bool = true
    fullscreenOn*: bool

const WindowBarHeight* = 30'f32

proc windowButton(ui: var WidgetUi; id: WidgetId; glyph: IconGlyph;
                  tip: string): WidgetNode =
  ui.tooltip(id, tip)
  IconButton(id, glyph, width = px(WindowBarHeight), height = px(WindowBarHeight),
    padding = 8, flat = true)

proc windowDragStep*(ui: var WidgetUi; place: var DialogPlacement; handle: WidgetId) =
  ## press-drag on handle moves place.dx/dy (grab-relative);
  ## release ends the drag. Call unconditionally every frame.
  if place.dragging:
    if not ui.input.held:
      place.dragging = false
    else:
      place.dx = place.grabDx + ui.input.pointer.x - place.grabX
      place.dy = place.grabDy + ui.input.pointer.y - place.grabY
    return
  let press = ui.pressIn(handle)
  if press.isSome and not ui.pointerUsed:
    ui.pointerUsed = true
    ui.capture(handle, CursorKind.Move)
    place = DialogPlacement(dx: place.dx, dy: place.dy, dragging: true,
      grabX: press.get.x, grabY: press.get.y, grabDx: place.dx, grabDy: place.dy,
      full: place.full, minimized: place.minimized)

proc WindowDecoration*(ui: var WidgetUi; key: string; title: string;
                        actions: WindowActions; trailing: openArray[WidgetNode] = @[];
                        draggable = false): WidgetNode =
  ## Plain proc, not a widget: no auto region id, so hosts that call it
  ## in loops over changing sets (floated dock panes) keep stable box
  ## ownership. All boxes inside carry explicit childIds of `key`.
  ## title bar with trailing host buttons first, then the standard
  ## minimize/fullscreen/close glyphs at the right edge. The title box
  ## id is childId(key, "header") - hosts pass it to windowDragStep.
  let handleId = childId(key, "header")
  if draggable:
    ui.noteCursor(handleId, CursorKind.Move)
    ui.tooltip(handleId, "Drag to move the window")
  let titleNode = ui.build:
    box(handleId, id = handleId, height = px(WindowBarHeight), grow = 1):
      ui.textPaint(title, ControlTextSize, ui.theme.text, insetArea(8, 0, 8, 0))
  var bar: seq[WidgetNode] = @[titleNode]
  for node in trailing:
    bar.add node
  if actions.showMinimize:
    let minId = childId(key, "minimize")
    if ui.clicked(minId) and actions.onMinimize != nil: actions.onMinimize()
    bar.add ui.windowButton(minId, IconMinus, "Minimize")
  if actions.showFullscreen:
    let fsId = childId(key, "fullscreen")
    if ui.clicked(fsId) and actions.onFullscreen != nil: actions.onFullscreen()
    bar.add (if actions.fullscreenOn: ui.windowButton(fsId, IconCopy, "Restore window size")
             else: ui.windowButton(fsId, IconSquare, "Expand to full window"))
  if actions.showClose:
    let closeId = childId(key, "close")
    if ui.clicked(closeId) and actions.onClose != nil: actions.onClose()
    bar.add ui.windowButton(closeId, IconX, "Close")
  row(bar, gap = 2'px)

# ambient forward
proc windowDragStep*(place: var DialogPlacement; handle: WidgetId) =
  currentUi().windowDragStep(place, handle)
