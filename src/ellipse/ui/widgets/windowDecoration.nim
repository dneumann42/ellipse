## Generic window-decoration bar: draggable title area plus
## minimize / fullscreen / close glyph buttons (all opt-out-able),
## with optional trailing host buttons (dock undock/redock, ...).
## The host owns what the buttons mean via WindowActions callbacks:
## in-app hosts toggle fills/collapses, external hosts forward native
## window requests to the overlay helper (sway scratchpad etc).

import ./[context, tooltip]

type
  WindowActions* = object
    onClose*, onMinimize*, onFullscreen*: proc() {.closure.}
    showClose*: bool = true
    showMinimize*: bool = true
    showFullscreen*: bool = true
    fullscreenOn*: bool

const windowBarHeight* = 42'f32

proc windowButton(ui: var WidgetUi; id: WidgetId; glyph: int): WidgetNode =
  ## glyph: 0 close, 1 expand, 2 restore, 3 minimize
  ui.noteCursor(id, ckPointer)
  let vst = ui.visualState(id)
  let theme = ui.theme
  let over = ui.hovered(id)
  let ink = if vst == wsDisabled: withAlpha(theme.muted, 0.45'f32)
            elif over or vst == wsDepressed: theme.text else: theme.muted
  ui.tooltip(id, if glyph == 0: "Close"
                 elif glyph == 1: "Expand to full window"
                 elif glyph == 2: "Restore window size"
                 else: "Minimize")
  ui.build:
    box(id, id = id, width = 32'px, height = px(windowBarHeight), shrink = 0):
      fill(theme.field, 0)
      if vst == wsDepressed:
        fill(shade(theme.accent, 0.8'f32), 6, insetArea(2, 7, 2, 7))
      elif over:
        fill(theme.border, 6, insetArea(2, 7, 2, 7))
      if glyph == 0:
        ui.textPaint("×", 20, ink, insetArea(9, 0, 0, 0))
      elif glyph == 1:
        OutlineRect(stroke: ink, thickness: 2, area: localArea(rect(10, 15, 12, 12)))
      elif glyph == 2:
        OutlineRect(stroke: ink, thickness: 1, area: localArea(rect(13, 13, 9, 9)))
        PaintRect(fill: theme.field, area: localArea(rect(9, 17, 9, 9)))
        OutlineRect(stroke: ink, thickness: 2, area: localArea(rect(9, 17, 9, 9)))
      else:
        PaintRect(fill: ink, area: localArea(rect(9, 20, 14, 2)))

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
  let press = ui.pressedAt()
  if press.isSome and ui.over(handle, press.get):
    ui.pointerUsed = true
    ui.capture(handle, ckMove)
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
    ui.noteCursor(handleId, ckMove)
  let titleNode = ui.build:
    box(handleId, id = handleId, height = px(windowBarHeight), grow = 1):
      fill(ui.theme.field, 0)
      ui.textPaint(title, 17, ui.theme.text, insetArea(16, 0, 8, 0))
  var bar: seq[WidgetNode] = @[titleNode]
  for node in trailing:
    bar.add node
  if actions.showMinimize:
    let minId = childId(key, "minimize")
    if ui.clicked(minId) and actions.onMinimize != nil: actions.onMinimize()
    bar.add ui.windowButton(minId, 3)
  if actions.showFullscreen:
    let fsId = childId(key, "fullscreen")
    if ui.clicked(fsId) and actions.onFullscreen != nil: actions.onFullscreen()
    bar.add ui.windowButton(fsId, if actions.fullscreenOn: 2 else: 1)
  if actions.showClose:
    let closeId = childId(key, "close")
    if ui.clicked(closeId) and actions.onClose != nil: actions.onClose()
    bar.add ui.windowButton(closeId, 0)
  row(bar, gap = 2'px)

# ambient forward
proc windowDragStep*(place: var DialogPlacement; handle: WidgetId) =
  currentUi().windowDragStep(place, handle)
