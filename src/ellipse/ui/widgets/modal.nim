## Escape / backdrop click dismiss (unless dismissable = false).
## focus and the pointer stay trapped inside; header can drag/fullscreen/close.

import std/tables
import chroma
import ./[context, label, popover, tooltip]

type
  DialogHeader* = object
    ## off: the title is just a heading
    enabled*: bool
    draggable*: bool = true
    fullscreen*: bool
    closeButton*: bool = true

## DialogDismissed.reason: "escape" | "backdrop" | "close"
defineEvent DialogDismissed(id: WidgetId, reason: string)
## emitted once when a closing=true fade reaches 0; stop calling then
defineEvent DialogClosed(id: WidgetId)

const
  headerHeight = 42'f32
  windowMargin = 24'f32

proc headerButton(ui: var WidgetUi; id: WidgetId; glyph: int): WidgetNode =
  ## glyph: 0 close, 1 expand, 2 restore
  ui.noteCursor(id, ckPointer)
  let vst = ui.visualState(id)
  let theme = ui.theme
  let over = ui.hovered(id)
  let ink = if vst == wsDisabled: withAlpha(theme.muted, 0.45'f32)
            elif over or vst == wsDepressed: theme.text else: theme.muted
  ui.tooltip(id, if glyph == 0: "Close"
                 elif glyph == 1: "Expand to a full-window dialog"
                 else: "Restore the dialog size")
  ui.gui.build:
    box(id, id = id, width = 32'px, height = px(headerHeight), shrink = 0):
      fill(theme.field, 0)
      if vst == wsDepressed:
        fill(shade(theme.accent, 0.8'f32), 6, insetArea(2, 7, 2, 7))
      elif over:
        fill(theme.border, 6, insetArea(2, 7, 2, 7))
      if glyph == 0:
        ui.textPaint("×", 20, ink, insetArea(9, 0, 0, 0))
      elif glyph == 1:
        OutlineRect(stroke: ink, thickness: 2, area: localArea(rect(10, 15, 12, 12)))
      else:
        OutlineRect(stroke: ink, thickness: 1, area: localArea(rect(13, 13, 9, 9)))
        PaintRect(fill: theme.field, area: localArea(rect(9, 17, 9, 9)))
        OutlineRect(stroke: ink, thickness: 2, area: localArea(rect(9, 17, 9, 9)))

proc dragStep(ui: var WidgetUi; place: var DialogPlacement; handle: WidgetId) =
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
      grabX: press.get.x, grabY: press.get.y, grabDx: place.dx, grabDy: place.dy)

proc clampOffset(ui: var WidgetUi; place: var DialogPlacement; id: WidgetId) =
  let panel = ui.gui.layerPanel(id)
  if panel.isNone: return
  let view = ui.viewport()
  let mx = max(0'f32, (view.w - 2 * windowMargin - panel.get.w) / 2)
  let my = max(0'f32, (view.h - 2 * windowMargin - panel.get.h) / 2)
  place.dx = clamp(place.dx, -mx, mx)
  place.dy = clamp(place.dy, -my, my)

widget Modal(ui: var WidgetUi, key: string, title: string,
             body: openArray[WidgetNode], footer: openArray[WidgetNode],
             header = DialogHeader(), width = 420'f32,
             dismissable = true, closing = false) -> WidgetNode {.Container.}:
  ## call every frame while open; discard the result. to close with an
  ## exit animation keep calling with closing = true until DialogClosed,
  ## then stop; without it, stopping the calls closes instantly. the
  ## entrance fade/slide replays on every reopen. only last frame's top
  ## dialog takes the keys; while closing nothing is interactive, but
  ## the layer still blocks the app behind it.
  emits DialogDismissed
  emits DialogClosed
  let id = widgetId(key)
  let panelId = id.panelIdOf
  var place = ui.dialogs.getOrDefault(id, DialogPlacement())
  let top = not closing and (ui.gui.topModalKey == id or ui.gui.layerOf(id) == 0)
  var reason = ""
  if dismissable and top and ui.takeKey(Escape):
    reason = "escape"
  let full = header.enabled and header.fullscreen and place.full
  let theme = ui.theme

  var inner: seq[WidgetNode]
  var sections: seq[WidgetNode]
  if header.enabled:
    let handleId = childId(key, "header")
    let titleNode = ui.gui.build:
      box(handleId, id = handleId, height = px(headerHeight), grow = 1):
        fill(theme.field, 0)
        ui.textPaint(title, 17, theme.text, insetArea(16, 0, 8, 0))
    var bar = @[titleNode]
    if header.fullscreen:
      let fsId = childId(key, "fullscreen")
      if not closing and ui.clicked(fsId):
        place.full = not place.full
        place.dragging = false
      bar.add ui.headerButton(fsId, if full: 2 else: 1)
    if header.closeButton:
      let closeId = childId(key, "close")
      if not closing and ui.clicked(closeId): reason = "close"
      bar.add ui.headerButton(closeId, 0)
    if header.draggable and not full and top:
      ui.noteCursor(handleId, ckMove)
      ui.dragStep(place, handleId)
    sections.add row(bar)
  elif title.len > 0:
    inner.add Label(ui, title, size = 24, height = 40)
  if not full: ui.clampOffset(place, id)
  inner.add column(body, gap = 8'px).withSizing(limits = SizeLimits(min: px(0)))
  if footer.len > 0:
    inner.add row(footer, gap = 8'px, justify = JustifyEnd)
  sections.add column(inner, gap = 12'px, padding = Insets(left: 18'px,
    right: 18'px, bottom: 18'px,
    top: px(if header.enabled: 14 else: 16))).withSizing(
      limits = SizeLimits(min: px(0)))
  let panel = if full: column(sections)
              else: column(sections, width = px(width))

  let press = ui.pressedAt()
  if dismissable and top and press.isSome and ui.over(id, press.get) and
      not ui.inLayer(id, press.get):
    ui.pointerUsed = true
    reason = "backdrop"

  let fade = ui.dialogFade(id, closing, 0.14'f32)
  ui.gui.paint(id, PaintRect(fill: color(0, 0, 0, 0.45'f32 * fade)))
  ui.panelPaint(panelId, if full: 0'f32 else: 12'f32)  ## panel stays opaque; fade only drives backdrop + slide
  ui.gui.floatLayer(LayerSpec[WidgetId](key: id, panelId: panelId, node: panel,
    point: AttachCenter, anchorPoint: AttachCenter,
    offsetX: (if full: 0'f32 else: place.dx),
    offsetY: (if full: 0'f32 else: place.dy + (1 - fade) * 12),
    z: DialogZ, fill: full, modal: true))
  ui.dialogs[id] = place
  if reason.len > 0:
    ui.dialogs.del(id)
    emit DialogDismissed(id: id, reason: reason)
  if closing and fade <= 0:
    emit DialogClosed(id: id)
  WidgetNode()
