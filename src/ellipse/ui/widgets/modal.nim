## Escape / backdrop click dismiss (unless dismissable = false).
## focus and the pointer stay trapped inside; header can drag/fullscreen/close.

import std/tables
import chroma
import ./[context, label, popover, windowDecoration]

type
  DialogHeader* = object
    ## off: the title is just a heading
    enabled*: bool
    draggable*: bool = true
    fullscreen*: bool
    minimize*: bool ## in-app: collapse to restore pill; external: native minimize (sway scratchpad)
    closeButton*: bool = true

## DialogDismissed.reason: "escape" | "backdrop" | "close"
defineEvent DialogDismissed(id: WidgetId, reason: string)
## emitted once when a closing=true fade reaches 0; stop calling then
defineEvent DialogClosed(id: WidgetId)

const
  windowMargin = 24'f32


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
             dismissable = true, closing = false,
             presentation = OverlayPresentation()) -> WidgetNode {.Container.}:
  ## call every frame while open; discard the result. to close with an
  ## exit animation keep calling with closing = true until DialogClosed,
  ## then stop; without it, stopping the calls closes instantly. the
  ## entrance fade/slide replays on every reopen. only last frame's top
  ## dialog takes the keys; while closing nothing is interactive, but
  ## the layer still blocks the app behind it.
  emits DialogDismissed
  emits DialogClosed
  let id = widgetId(key)
  let external = presentation.external
  if external and closing:
    emit DialogClosed(id: id)
    return WidgetNode()
  let panelId = id.panelIdOf
  var place = ui.dialogs.getOrDefault(id, DialogPlacement())
  let top = not closing and (ui.gui.topModalKey == id or ui.gui.layerOf(id) == 0)
  var reason = if external: ui.externalOverlays.takeOverlayDismissal(id) else: ""
  let available = not external or ui.overlayStatus(id).placement notin {overlayFailed, overlayClosed}
  let keyboardHere = ui.externalOverlays.keyboardSurface == (if external: id else: WidgetId())
  if dismissable and top and keyboardHere and ui.takeKey(Escape):
    reason = "escape"
  let full = header.enabled and header.fullscreen and place.full
  let theme = ui.theme

  if place.minimized and not external:
    ## minimized in-app dialog: a restore pill; state stays in ui.dialogs
    if closing:
      ui.dialogs.del(id)
      emit DialogClosed(id: id)
      return WidgetNode()
    let pillId = childId(key, "restore-pill")
    if ui.clicked(pillId):
      place.minimized = false
    else:
      let pill = ui.gui.build:
        box(pillId, id = pillId, width = px(240), height = px(38), shrink = 0):
          fill(theme.panel, 19)
          outline(theme.border)
          ui.textPaint(title, 15, theme.text, insetArea(16, 0, 70, 0))
          ui.textPaint("Restore", 14, theme.muted, insetArea(180, 0, 10, 0))
      ui.gui.floatLayer(LayerSpec[WidgetId](key: id, panelId: pillId, node: pill,
        point: AttachBottomLeft, anchorPoint: AttachBottomLeft,
        offsetX: 12'f32, offsetY: -12'f32, z: DialogZ, modal: available))
      ui.dialogs[id] = place
      return WidgetNode()

  var inner: seq[WidgetNode]
  var sections: seq[WidgetNode]
  if header.enabled:
    let handleId = childId(key, "header")
    var actions = WindowActions(showClose: header.closeButton,
      showMinimize: header.minimize, showFullscreen: header.fullscreen,
      fullscreenOn: full)
    var closeHit, minHit, fsHit = false
    if not closing:
      actions.onClose = proc() {.closure.} =
        closeHit = true
      actions.onMinimize = proc() {.closure.} =
        minHit = true
      actions.onFullscreen = proc() {.closure.} =
        fsHit = true
    sections.add WindowDecoration(ui, key, title, actions,
      draggable = header.draggable and not full)
    if closeHit:
      reason = "close"
    if minHit:
      if external:
        ui.requestOverlayWindowAction(id, "minimize")
      else:
        place.minimized = true
    if fsHit:
      ## in-app: fill the viewport; external: panel re-lays out at the
      ## full monitor size and the window resizes via its spec (no SDL
      ## fullscreen stretch of a small texture)
      place.full = not place.full
      place.dragging = false
    if header.draggable and not external and not full and top:
      ui.windowDragStep(place, handleId)
    if external and header.draggable and not closing:
      ## toolbar as drag point: compositor moves the native window
      if ui.pressIn(handleId).isSome:
        ui.requestOverlayWindowAction(id, "dragstart")
  elif title.len > 0:
    inner.add Label(ui, title, size = 24, height = 40)
  if not full and not external: ui.clampOffset(place, id)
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

  let fade = if external: 1'f32 else: ui.dialogFade(id, closing, 0.14'f32)
  if available:
    ui.gui.paint(id, PaintRect(fill: color(0, 0, 0, 0.45'f32 * fade)))
  ui.panelPaint(panelId, if full: 0'f32 else: 12'f32)  ## panel stays opaque; fade only drives backdrop + slide
  var pres = presentation
  if external and full:
    pres.fullscreen = true
    let mon = ui.overlayMonitorFor(id, presentation)
    if mon.id.len > 0:
      let sz = mon.logicalSize()
      pres.fullW = sz.w
      pres.fullH = sz.h
  ui.gui.floatLayer(LayerSpec[WidgetId](key: id, panelId: panelId, node: panel,
    point: AttachCenter, anchorPoint: AttachCenter,
    offsetX: (if full: 0'f32 else: place.dx),
    offsetY: (if full: 0'f32 else: place.dy + (1 - fade) * 12),
    z: DialogZ, fill: full, modal: available,
    presentation: pres, nativeTitle: title))
  ui.dialogs[id] = place
  if reason.len > 0:
    ui.dialogs.del(id)
    emit DialogDismissed(id: id, reason: reason)
  if closing and fade <= 0:
    emit DialogClosed(id: id)
  WidgetNode()
