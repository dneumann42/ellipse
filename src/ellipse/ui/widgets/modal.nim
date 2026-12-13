## Modal dialogs, ported from the old ellipse's inline dialogs: a dimmed
## backdrop over the window and a panel centred on it, floated above the
## layout so the app underneath keeps its place. Escape and a click on the
## backdrop dismiss it (unless `dismissable` is off); focus and the pointer
## stay inside it. An optional header bar drags the panel, toggles a
## full-window view, and has a close button.

import std/tables
import chroma
import ./[context, label, popover, tooltip]

type
  DialogHeader* = object
    ## An inline dialog's title bar. Off by default: the title is then a
    ## plain heading.
    enabled*: bool
    draggable*: bool = true
    fullscreen*: bool
    closeButton*: bool = true

## `DialogDismissed.reason` is "escape", "backdrop" or "close".
defineEvent DialogDismissed(id: WidgetId, reason: string)

const
  headerHeight = 42'f32
  windowMargin = 24'f32

proc headerButton(ui: var WidgetUi; id: WidgetId; glyph: int): WidgetNode =
  ## 0 close (×), 1 enter fullscreen (a square), 2 leave it (two squares).
  let theme = ui.theme
  let over = ui.hovered(id)
  let ink = if over: theme.text else: theme.muted
  ui.tooltip(id, if glyph == 0: "Close"
                 elif glyph == 1: "Expand to a full-window dialog"
                 else: "Restore the dialog size")
  ui.gui.build:
    box(id, id = id, width = 32'px, height = px(headerHeight), shrink = 0):
      fill(theme.field, 0)
      if over:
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
             dismissable = true) -> WidgetNode {.Container.}:
  ## Floats a modal dialog; call it every frame while the dialog is open.
  ## Returns an empty node (the dialog is not part of the caller's layout):
  ## `discard Modal(...)`. Closing it is up to the caller -- stop calling
  ## it -- on its own buttons or on `DialogDismissed`. Last frame's top
  ## dialog takes the keys; a new dialog is on top.
  emits DialogDismissed
  let id = widgetId(key)
  let panelId = id.panelIdOf
  var place = ui.dialogs.getOrDefault(id, DialogPlacement())
  let top = ui.gui.topModalKey == id or ui.gui.layerOf(id) == 0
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
      if ui.clicked(fsId):
        place.full = not place.full
        place.dragging = false
      bar.add ui.headerButton(fsId, if full: 2 else: 1)
    if header.closeButton:
      let closeId = childId(key, "close")
      if ui.clicked(closeId): reason = "close"
      bar.add ui.headerButton(closeId, 0)
    if header.draggable and not full and top:
      ui.dragStep(place, handleId)
    sections.add row(bar)
  elif title.len > 0:
    inner.add Label(ui, title, size = 24, height = 40)
  if not full: ui.clampOffset(place, id)
  inner.add column(body, gap = 8'px)
  if footer.len > 0:
    inner.add row(footer, gap = 8'px, justify = JustifyEnd)
  sections.add column(inner, gap = 12'px, padding = Insets(left: 18'px,
    right: 18'px, bottom: 18'px, top: px(if header.enabled: 14 else: 16)))
  let panel = if full: column(sections)
              else: column(sections, width = px(width))

  let press = ui.pressedAt()
  if dismissable and top and press.isSome and ui.over(id, press.get) and
      not ui.inLayer(id, press.get):
    ui.pointerUsed = true
    reason = "backdrop"

  let fade = ui.fadeIn(id, 0.14'f32)
  ui.gui.paint(id, PaintRect(fill: color(0, 0, 0, 0.45'f32 * fade)))
  ui.panelPaint(panelId, if full: 0'f32 else: 12'f32)  ## opaque panel; fade drives backdrop + slide only
  ui.gui.floatLayer(LayerSpec[WidgetId](key: id, panelId: panelId, node: panel,
    point: AttachCenter, anchorPoint: AttachCenter,
    offsetX: (if full: 0'f32 else: place.dx),
    offsetY: (if full: 0'f32 else: place.dy + (1 - fade) * 12),
    z: DialogZ, fill: full, modal: true))
  ui.dialogs[id] = place
  if reason.len > 0:
    ui.dialogs.del(id)
    emit DialogDismissed(id: id, reason: reason)
  WidgetNode()
