## Docking layout: five zones (left/top/right/bottom/center), draggable
## splitters, tabbed panes, per-pane corner radius, and undocking a pane
## into its own native external window (ellipse-overlay helper).
##
## DSL (macro, one pane per line, body = one widget expression):
##
##   Dock(ui, "main", gap = 8'px, radius = 12'f32):
##     left   "explorer", "Explorer", 280'px:         treeBody
##     right  "inspector", "Inspector", 320'px, radius = 0:
##       inspectorBody
##     bottom "log", "Log", 170'px:                   logBody
##     center "canvas", "Canvas":                     canvasBody
##     center "preview", "Preview":                   previewBody
##
## A second pane in the same zone becomes a tab. Declarations seed the
## dock state once; runtime placement (undock/redock/close/splitter
## sizes) lives in DockState and survives re-declaration.

import std/[macros, tables]
import ./[context, button, icon, icons, label, popover, regions, tooltip, windowDecoration]

defineEvent DockPaneClosed(id: string)
defineEvent DockPaneUndocked(id: string)
defineEvent DockPaneDocked(id: string, zone: DockZone)

type
  DockEventKind = enum dekClosed, dekUndocked, dekDocked
  DockEvent = object
    kind: DockEventKind
    pane: string
    zone: DockZone

const allZones = [dzLeft, dzTop, dzRight, dzBottom, dzCenter]
const minZoneSize = 110'f32
const
  splitterSize = 6'f32
  dockHeaderHeight = 26'f32
  dockRadius = 5'f32
  dockGap = 4'px
const defaultZoneSizes: array[DockZone, float32] = [280, 180, 300, 180, 0]

## floating panel chrome: the column's 6px padding on every side sits
## outside the explicit floatW/floatH content size, so a popped-out
## window measures floatW + floatChromeW across
const
  floatChromeW = 12'f32
  minFloatW = 80'f32
  minFloatH = 60'f32
  floatGripH = 12'f32

proc zoneName(zone: DockZone): string =
  case zone
  of dzLeft: "left"
  of dzTop: "top"
  of dzRight: "right"
  of dzBottom: "bottom"
  of dzCenter: "center"

proc paneWidgetId(key, paneId: string): WidgetId =
  widgetId(key & "/pane/" & paneId)

proc tabWidgetId(key, paneId: string): WidgetId =
  widgetId(key & "/tab/" & paneId)

proc splitWidgetId(key: string; zone: DockZone): WidgetId =
  widgetId(key & "/split/" & zoneName(zone))

proc floatWidgetId(key, paneId: string): WidgetId =
  widgetId(key & "/float/" & paneId)

proc zoneSize(st: DockState; zone: DockZone): float32 =
  case zone
  of dzLeft: st.leftW
  of dzTop: st.topH
  of dzRight: st.rightW
  of dzBottom: st.bottomH
  of dzCenter: 0

proc setZoneSize(st: var DockState; zone: DockZone; value: float32) =
  case zone
  of dzLeft: st.leftW = value
  of dzTop: st.topH = value
  of dzRight: st.rightW = value
  of dzBottom: st.bottomH = value
  of dzCenter: discard

proc saneZoneSize(v, fallback: float32): float32 =
  ## stored/effective zone sizes are always in [minZoneSize, 1e6]:
  ## NaN, negative, zero, or absurd values reset to the zone default,
  ## anything below the minimum rises to it - a zone can never reach
  ## layout with a negative or non-finite explicit size
  if v != v or v <= 0 or v > 1_000_000'f32: fallback
  elif v < minZoneSize: minZoneSize
  else: v

proc ensureSizes(st: var DockState) =
  for zone in allZones:
    if zone != dzCenter:
      st.setZoneSize(zone, saneZoneSize(st.zoneSize(zone),
        defaultZoneSizes[zone]))

proc ensureActive(st: var DockState) =
  for zone in allZones:
    let ids = st.order.getOrDefault(zone, @[])
    if ids.len == 0:
      st.active[zone] = ""
    elif st.active.getOrDefault(zone, "") notin ids:
      st.active[zone] = ids[0]

proc removeFromOrder(st: var DockState; paneId: string) =
  let zone = st.panes[paneId].decl.zone
  if zone in st.order:
    let ids = st.order[zone]
    for i, pid in ids:
      if pid == paneId:
        st.order[zone].delete(i)
        break

proc appendToOrder(st: var DockState; paneId: string; zone: DockZone) =
  if zone notin st.order: st.order[zone] = @[]
  if paneId notin st.order[zone]:
    st.order[zone].add paneId

proc closePane(st: var DockState; events: var seq[DockEvent]; paneId: string) =
  if paneId notin st.panes: return
  var p = st.panes[paneId]
  p.float = false
  st.panes[paneId] = p
  if paneId notin st.closed:
    st.closed.add paneId
  st.removeFromOrder(paneId)
  if st.menuFor == paneId: st.menuFor = ""
  events.add DockEvent(kind: dekClosed, pane: paneId)

proc undockPane(ui: var WidgetUi; st: var DockState;
                events: var seq[DockEvent]; key, paneId: string) =
  if paneId notin st.panes: return
  var p = st.panes[paneId]
  ## capture the pane's full panel rect (not the dock bar): the popped-out
  ## window keeps the size and the exact spot the pane occupied in the UI
  let bounds = ui.gui.widgetBounds(widgetId(key & "/panel/" & paneId))
  if bounds.isSome:
    let b = bounds.get
    p.floatW = max(b.w - floatChromeW, 1'f32)
    p.floatH = max(b.h - floatChromeW, 1'f32)
    p.floatX = b.x
    p.floatY = b.y
    p.floatAnchored = true
    ## in-app float layers are placed by center offset: seed the placement
    ## so the panel lands on the pane's old rect (external windows get the
    ## same rect via the anchored presentation in floatPane)
    let vp = ui.viewport()
    ui.dialogs[floatWidgetId(key, paneId)] = DialogPlacement(
      dx: b.x + b.w / 2 - (vp.x + vp.w / 2),
      dy: b.y + b.h / 2 - (vp.y + vp.h / 2))
  else:
    p.floatW = 480'f32
    p.floatH = 320'f32
    p.floatAnchored = false
  p.prevZone = p.decl.zone
  let ids = st.order.getOrDefault(p.decl.zone, @[])
  p.prevIndex = 0
  for i, pid in ids:
    if pid == paneId: p.prevIndex = i
  p.float = true
  st.panes[paneId] = p
  st.removeFromOrder(paneId)
  if st.menuFor == paneId: st.menuFor = ""
  events.add DockEvent(kind: dekUndocked, pane: paneId)

proc redockPane(st: var DockState; events: var seq[DockEvent];
                paneId: string; zone: DockZone; replace: bool) =
  if paneId notin st.panes: return
  if replace:
    let ids = st.order.getOrDefault(zone, @[])
    if ids.len > 0:
      let displaced = st.active.getOrDefault(zone, ids[0])
      if displaced != paneId:
        st.closePane(events, displaced)
  var p = st.panes[paneId]
  p.float = false
  p.decl.zone = zone
  st.panes[paneId] = p
  for i, cid in st.closed:
    if cid == paneId: st.closed.delete(i)
  st.appendToOrder(paneId, zone)
  st.active[zone] = paneId
  st.menuFor = ""
  events.add DockEvent(kind: dekDocked, pane: paneId, zone: zone)

proc seedDock(ui: var WidgetUi; st: var DockState;
              panes: openArray[DockPaneDecl]) =
  ## first frame: decls are placement; later frames: decls refresh
  ## bodies/titles only (state owns placement, sizes, closed set)
  if not st.seeded:
    st.seeded = true
    for decl in panes:
      st.panes[decl.id] = DockPaneState(decl: decl)
      st.declOrder.add decl.id
      st.appendToOrder(decl.id, decl.zone)
      if decl.zone != dzCenter and st.zoneSize(decl.zone) <= 0:
        let probe = box(widgetId("dock/probe"), id = widgetId("dock/probe"),
          width = if decl.zone in {dzLeft, dzRight}: decl.size else: px(0),
          height = if decl.zone in {dzTop, dzBottom}: decl.size else: px(0))
        let sized = preferredSize(probe, ui.viewport())
        let pxSize = if decl.zone in {dzLeft, dzRight}: sized.width else: sized.height
        if pxSize > 0:
          st.setZoneSize(decl.zone, pxSize)
  else:
    for decl in panes:
      if decl.id in st.panes:
        var p = st.panes[decl.id]
        p.decl.body = decl.body
        p.decl.title = decl.title
        p.decl.closable = decl.closable
        if decl.radius >= 0: p.decl.radius = decl.radius
        st.panes[decl.id] = p
      else:
        st.panes[decl.id] = DockPaneState(decl: decl)
        st.declOrder.add decl.id
        st.appendToOrder(decl.id, decl.zone)
  st.ensureSizes()
  st.ensureActive()

proc splitterDrag(ui: var WidgetUi; st: var DockState; key: string;
                  zone: DockZone; horizontal: bool; dir: float32) =
  ## dir: +1 grows the zone when dragging toward +axis (left/top),
  ## -1 the other way (right/bottom splitters move the zone's inner edge)
  let id = splitWidgetId(key, zone)
  ui.noteCursor(id, if horizontal: ckEwResize else: ckNsResize)
  let press = ui.pressIn(id)
  if press.isSome and not ui.pointerUsed:
    ui.pointerUsed = true
    ui.capture(id, if horizontal: ckEwResize else: ckNsResize)
    st.dragActive = true
    st.dragZone = zone
    st.dragStartPos = if horizontal: press.get.x else: press.get.y
    st.dragStartSize = st.zoneSize(zone)
  elif st.dragActive and st.dragZone == zone:
    let cap = ui.capturing(id)
    if cap.isSome:
      let delta = ((if horizontal: cap.get.x else: cap.get.y) -
        st.dragStartPos) * dir
      let nextSize = st.dragStartSize + delta
      if nextSize == nextSize:
        st.setZoneSize(zone, clamp(nextSize, minZoneSize, 4096'f32))
    else:
      st.dragActive = false

proc splitterNode(ui: var WidgetUi; key: string; zone: DockZone;
                  horizontal: bool; dragging: bool;
                  size = splitterSize): WidgetNode =
  ## the splitter carries the full inter-zone spacing
  ## (max(splitterSize, dock gap)) so every pane gap measures the
  ## same on both axes
  let id = splitWidgetId(key, zone)
  let active = dragging or ui.hovered(id)
  let ink = if dragging: ui.theme.accent else: ui.theme.border
  if horizontal:
    ui.build:
      box(id, id = id, width = px(size), shrink = 0):
        if active:
          fill(ink, 1, insetArea(2, 0, 2, 0))
  else:
    ui.build:
      box(id, id = id, height = px(size), shrink = 0):
        if active:
          fill(ink, 1, insetArea(0, 2, 0, 2))

proc paneInteractions(ui: var WidgetUi; st: var DockState;
                      events: var seq[DockEvent]; key: string) =
  ## click handling against last frame's bounds, before any node builds
  for zone in allZones:
    let ids = st.order.getOrDefault(zone, @[])
    if ids.len == 0: continue
    for pid in ids:
      if ui.clicked(tabWidgetId(key, pid)):
        st.active[zone] = pid
    let activeId = st.active.getOrDefault(zone, ids[0])
    if activeId == "" or activeId notin st.panes: continue
    let undockId = widgetId(key & "/undock/" & activeId)
    if ui.clicked(undockId):
      undockPane(ui, st, events, key, activeId)
      continue
    if st.panes[activeId].decl.closable:
      let closeId = widgetId(key & "/close/" & activeId)
      if ui.clicked(closeId):
        closePane(st, events, activeId)
        continue
    ## drag the docked bar spacer: popping the pane out of its zone
    let spacerId = paneWidgetId(key, activeId)
    let barPress = ui.pressIn(spacerId)
    if barPress.isSome and not ui.pointerUsed and st.barDragPane.len == 0:
      ui.pointerUsed = true
      ui.capture(spacerId, ckMove)
      st.barDragPane = activeId
      st.barDragX = barPress.get.x
      st.barDragY = barPress.get.y
      st.barDragArmed = true
    elif st.barDragArmed and st.barDragPane == activeId:
      let cap = ui.capturing(spacerId)
      if cap.isSome:
        if abs(cap.get.x - st.barDragX) + abs(cap.get.y - st.barDragY) > 8:
          st.barDragArmed = false
          st.barDragPane = ""
          undockPane(ui, st, events, key, activeId)
      else:
        st.barDragArmed = false
        st.barDragPane = ""

proc dockedBar(ui: var WidgetUi; key: string; st: DockState;
               zone: DockZone): WidgetNode =
  var bar: seq[WidgetNode] = @[]
  let ids = st.order.getOrDefault(zone, @[])
  let activeId = st.active.getOrDefault(zone, "")
  for pid in ids:
    bar.add Button(tabWidgetId(key, pid), st.panes[pid].decl.title,
      selected = ids.len > 1 and pid == activeId, height = px(dockHeaderHeight),
      flat = true).withSizing(shrink = 1, limits = SizeLimits(min: px(0)))
  let spacerId = if activeId != "": paneWidgetId(key, activeId)
                 else: widgetId(key & "/barspacer/" & zoneName(zone))
  if activeId != "": ui.noteCursor(spacerId, ckMove)
  let spacer = ui.build:
    box(spacerId, id = spacerId, height = px(dockHeaderHeight), grow = 1)
  bar.add spacer
  if activeId != "":
    let undockId = widgetId(key & "/undock/" & activeId)
    ui.tooltip(undockId, "Undock pane into its own window")
    bar.add IconButton(undockId, iconSquareArrowOutUpRight,
      width = 24'px, height = px(dockHeaderHeight), padding = 6, flat = true)
    if st.panes[activeId].decl.closable:
      let closeId = widgetId(key & "/close/" & activeId)
      ui.tooltip(closeId, "Close pane")
      bar.add IconButton(closeId, iconX, width = 24'px, height = px(dockHeaderHeight), padding = 6, flat = true)
  row(bar, gap = 2'px, padding = (0'px, 4'px)).withSizing(shrink = 0)

proc paneRadius(decl: DockPaneDecl; dockRadius: float32): float32 =
  if decl.radius >= 0: decl.radius else: dockRadius

const
  minCenterW = 180'f32
  minCenterH = 120'f32

proc clampZonePair(a, b, avail: float32): tuple[a, b: float32] =
  ## shrink a+b toward minZoneSize each when they exceed avail;
  ## unchanged when they fit. Effective sizes only - the stored
  ## DockState sizes survive a temporarily small window.
  let room = if avail != avail: 0'f32 else: avail
  if a + b <= room:
    return (a, b)
  let slackA = max(0'f32, a - minZoneSize)
  let slackB = max(0'f32, b - minZoneSize)
  let slack = slackA + slackB
  if slack <= 0:
    return (a, b)
  let excess = a + b - room
  ## floor at minZoneSize: when avail cannot fit both minimums the
  ## zones keep their minimums (the window overflows) instead of
  ## shrinking through zero into negative explicit sizes
  ((if a > 0: max(minZoneSize, a - excess * slackA / slack) else: a),
   (if b > 0: max(minZoneSize, b - excess * slackB / slack) else: b))

proc effectiveZoneSizes(st: DockState; vp: Rect; hasLeft, hasRight,
                        hasTop, hasBottom: bool):
    tuple[left, right, top, bottom: float32] =
  result = (left: st.leftW, right: st.rightW, top: st.topH, bottom: st.bottomH)
  if hasLeft or hasRight:
    let avail = vp.w - minCenterW - 24'f32
    let (l2, r2) = clampZonePair(if hasLeft: st.leftW else: 0'f32,
      if hasRight: st.rightW else: 0'f32, avail)
    if hasLeft: result.left = saneZoneSize(l2, defaultZoneSizes[dzLeft])
    if hasRight: result.right = saneZoneSize(r2, defaultZoneSizes[dzRight])
  if hasTop or hasBottom:
    let avail = vp.h - minCenterH - 24'f32
    let (t2, b2) = clampZonePair(if hasTop: st.topH else: 0'f32,
      if hasBottom: st.bottomH else: 0'f32, avail)
    if hasTop: result.top = saneZoneSize(t2, defaultZoneSizes[dzTop])
    if hasBottom: result.bottom = saneZoneSize(b2, defaultZoneSizes[dzBottom])

proc zoneNode(st: var DockState; ui: var WidgetUi; key: string;
              zone: DockZone; radius: float32; effSize: float32): WidgetNode =
  let ids = st.order.getOrDefault(zone, @[])
  if ids.len == 0: return WidgetNode()
  let activeId = st.active.getOrDefault(zone, ids[0])
  let pane = st.panes[activeId]
  let rad = paneRadius(pane.decl, radius)
  let panelId = widgetId(key & "/panel/" & activeId)
  # Refresh the pane body when its identity or docked size changes.
  # Pane children still rerun on their own watches/input (panel then
  # runs as a pass-through), and a dirty parent forces the panel.
  # frameIndex deps here previously reran every panel subtree on
  # every frame the dock was visited (any hover/scroll anywhere).
  let panelDeps = (activeId, int(zone), int(effSize * 16), pane.full,
                   pane.decl.title)
  region(panelId, onChange(), panelDeps):
    ui.gui.paint(panelId, fill(ui.theme.panel, rad))
    ui.gui.paint(panelId, OutlineRoundedRect(roundedStroke: ui.theme.border,
      cornerRadius: rad, area: insetArea(0.5, 0.5, 0.5, 0.5)))
    ui.gui.paint(panelId, PaintRect(fill: withAlpha(ui.theme.border, 0.65),
      area: DrawArea(width: 1, height: 0, offsetX: 1, offsetY: dockHeaderHeight,
        offsetWidth: -2, offsetHeight: 1)))
    let bar = dockedBar(ui, key, st, zone)
    var body = if pane.decl.body != nil: pane.decl.body() else: WidgetNode()
    if not body.isEmpty:
      body = body.withSizing(grow = 1, limits = SizeLimits(min: px(0)))
    let content = column([body], padding = 5'px).withSizing(grow = 1,
      limits = SizeLimits(min: px(0)))
    var node = column([bar, content])
    let safeSize = saneZoneSize(effSize, defaultZoneSizes[zone])
    case zone
    of dzLeft, dzRight:
      node.setNodeSize(px(safeSize), px(0))
      node = node.withSizing(shrink = 0, limits = SizeLimits(min: px(minZoneSize)))
    of dzTop, dzBottom:
      node.setNodeSize(px(0), px(safeSize))
      node = node.withSizing(shrink = 0, limits = SizeLimits(min: px(minZoneSize)))
    of dzCenter:
      node = node.withSizing(grow = 1, shrink = 1,
        limits = SizeLimits(min: px(0)))
    node

proc centerPlaceholder(ui: var WidgetUi; key: string;
                       radius: float32): WidgetNode =
  let id = widgetId(key & "/pane/center-empty")
  ui.build:
    box(id, id = id, grow = 1):
      fill(ui.theme.panel, radius)
      OutlineRoundedRect(roundedStroke: ui.theme.border, cornerRadius: radius,
        area: insetArea(0.5, 0.5, 0.5, 0.5))
      ui.textPaint("No center pane - reset the dock to restore panes.",
        15, ui.theme.muted, insetArea(16, 12, 16, 0))

proc floatPane(st: var DockState; ui: var WidgetUi; key: string;
               events: var seq[DockEvent]; paneId: string; radius: float32) =
  var p = st.panes[paneId]
  let floatKey = floatWidgetId(key, paneId)
  let dismiss = ui.externalOverlays.takeOverlayDismissal(floatKey)
  if dismiss == "close":
    stderr.writeLine("dock: pane " & paneId & " closed by external window")
    st.closePane(events, paneId)
    return
  if dismiss == "external-error" or
      ui.overlayStatus(floatKey).placement == overlayFailed:
    stderr.writeLine("dock: pane " & paneId & " redocked, external window failed: " &
      ui.overlayStatus(floatKey).detail)
    st.redockPane(events, paneId, p.prevZone, replace = false)
    return
  if ui.externalOverlays.enabled and not p.full:
    ## the user drag-resized the native window: adopt its logical size so
    ## the panel re-lays out at the new size instead of forcing it back
    let reported = ui.overlayStatus(floatKey)
    if reported.width > 0 and reported.height > 0:
      let newW = max(reported.width.float32 - floatChromeW, minFloatW)
      let newH = max(reported.height.float32 - floatChromeW, minFloatH)
      if newW != p.floatW or newH != p.floatH:
        p.floatW = newW
        p.floatH = newH
        st.panes[paneId] = p
  ## in-app only: corner-grip resize drag (external windows resize natively)
  let gripId = widgetId(key & "/floatgrip/" & paneId)
  if not ui.externalOverlays.enabled and not p.full:
    ui.noteCursor(gripId, ckNwseResize)
    if p.floatResizing:
      let cap = ui.capturing(gripId)
      if cap.isSome:
        p.floatW = max(p.floatGrabW + cap.get.x - p.floatGrabX, minFloatW)
        p.floatH = max(p.floatGrabH + cap.get.y - p.floatGrabY, minFloatH)
        st.panes[paneId] = p
      else:
        p.floatResizing = false
        st.panes[paneId] = p
    else:
      let press = ui.pressIn(gripId)
      if press.isSome and not ui.pointerUsed:
        ui.pointerUsed = true
        ui.capture(gripId, ckNwseResize)
        p.floatResizing = true
        p.floatGrabX = press.get.x
        p.floatGrabY = press.get.y
        p.floatGrabW = p.floatW
        p.floatGrabH = p.floatH
        st.panes[paneId] = p
  let handleId = childId(key & "/float/" & paneId, "header")
  var place = ui.dialogs.getOrDefault(floatKey, DialogPlacement())
  if not ui.externalOverlays.enabled:
    ui.windowDragStep(place, handleId)
  let tabBtnId = widgetId(key & "/docktab/" & paneId)
  if ui.clicked(tabBtnId):
    st.menuFor = if st.menuFor == paneId: "" else: paneId
  ui.tooltip(tabBtnId, "Dock into a zone...")
  let trailing = @[
    IconButton(tabBtnId, iconDock, width = px(windowBarHeight),
      height = px(windowBarHeight), flat = true)]
  var minHit, fsHit, closeHit = false
  var actions = WindowActions(fullscreenOn: p.full)
  actions.onMinimize = proc() {.closure.} = minHit = true
  actions.onFullscreen = proc() {.closure.} = fsHit = true
  actions.onClose = proc() {.closure.} = closeHit = true
  let bar = WindowDecoration(ui, key & "/float/" & paneId, p.decl.title,
    actions, trailing, draggable = true)
  if closeHit:
    st.closePane(events, paneId)
    return
  if minHit:
    ui.requestOverlayWindowAction(floatKey, "minimize")
  if fsHit:
    p.full = not p.full
    st.panes[paneId] = p
  if st.menuFor == paneId:
    let menuKey = widgetId(key & "/zonemenu/" & paneId)
    var closeMenu = false
    if st.menuFresh:
      st.menuFresh = false
    elif ui.pressedOutside(menuKey, tabBtnId):
      closeMenu = true
    if closeMenu:
      st.menuFor = ""
    else:
      var rows: seq[WidgetNode] = @[Label( "Dock as tab", size = 13, muted = true, height = 20)]
      for zone in allZones:
        let rowId = widgetId(key & "/menurow/" & paneId & "/" & zoneName(zone))
        if ui.clicked(rowId):
          st.redockPane(events, paneId, zone, replace = false)
          return
        rows.add Button(rowId, zoneName(zone), height = px(32))
      rows.add Label( "Replace pane", size = 13, muted = true, height = 20)
      for zone in allZones:
        let rowId = widgetId(key & "/menurow-replace/" & paneId & "/" & zoneName(zone))
        if ui.clicked(rowId):
          st.redockPane(events, paneId, zone, replace = true)
          return
        rows.add Button(rowId, zoneName(zone), height = px(32))
      ui.popover(menuKey, tabBtnId, column(rows, gap = 2'px),
        point = AttachTopLeft, anchorPoint = AttachBottomLeft, offsetY = 4)
  var body = if p.decl.body != nil: p.decl.body() else: WidgetNode()
  if not body.isEmpty:
    body = body.withSizing(grow = 1, limits = SizeLimits(min: px(0)))
  let rad = paneRadius(p.decl, radius)
  let panelId = floatKey.panelIdOf
  var children = @[bar, body]
  if not ui.externalOverlays.enabled and not p.full:
    let gripBox = ui.build:
      box(gripId, id = gripId, width = px(22), height = px(floatGripH),
          shrink = 0):
        fill(ui.theme.border, 2, insetArea(8, 9, 2, 1))
        fill(ui.theme.border, 2, insetArea(13, 4, 2, 6))
    let grip = row([gripBox], justify = JustifyEnd)
    children.add grip
  let node = column(children, gap = 4'px, padding = 6'px,
    width = px(if p.full: 0'f32 else: p.floatW),
    height = px(if p.full: 0'f32 else: p.floatH))
  ui.panelPaint(panelId, rad)
  var presentation = OverlayPresentation()
  if ui.externalOverlays.enabled:
    presentation = externalOverlay()
    presentation.windowed = true
    presentation.resizable = true
    presentation.dragHandle = handleId
    presentation.onTop = true ## popped out over everything else
    if p.floatAnchored:
      ## pop out at the pane's old screen spot (parent-window offset),
      ## not centered on the monitor
      presentation.anchored = true
      presentation.x = int32(round(p.floatX))
      presentation.y = int32(round(p.floatY))
    if p.full:
      presentation.fullscreen = true
      let mon = ui.overlayMonitorFor(floatKey, presentation)
      if mon.id.len > 0:
        let sz = ui.workAreaLogical(mon)
        presentation.fullW = sz.w
        presentation.fullH = sz.h
  ui.dialogs[floatKey] = place
  ui.gui.floatLayer(LayerSpec[WidgetId](key: floatKey, panelId: panelId,
    node: node, point: AttachCenter, anchorPoint: AttachCenter,
    offsetX: place.dx, offsetY: place.dy,
    z: DialogZ, modal: false, presentation: presentation,
    nativeTitle: p.decl.title))

proc renderDock(ui: var WidgetUi; key: string;
                panes: openArray[DockPaneDecl]; gap: Length;
                radius: float32): tuple[node: WidgetNode, events: seq[DockEvent]] =
  let dockId = widgetId(key)
  if dockId notin ui.docks:
    ui.docks[dockId] = DockState()
  var st = ui.docks[dockId]
  var events: seq[DockEvent] = @[]
  seedDock(ui, st, panes)
  paneInteractions(ui, st, events, key)
  let hasLeft = st.order.getOrDefault(dzLeft, @[]).len > 0
  let hasRight = st.order.getOrDefault(dzRight, @[]).len > 0
  let hasTop = st.order.getOrDefault(dzTop, @[]).len > 0
  let hasBottom = st.order.getOrDefault(dzBottom, @[]).len > 0
  let hasCenter = st.order.getOrDefault(dzCenter, @[]).len > 0
  if hasLeft: ui.splitterDrag(st, key, dzLeft, horizontal = true, dir = 1)
  if hasRight: ui.splitterDrag(st, key, dzRight, horizontal = true, dir = -1)
  if hasTop: ui.splitterDrag(st, key, dzTop, horizontal = false, dir = 1)
  if hasBottom: ui.splitterDrag(st, key, dzBottom, horizontal = false, dir = -1)
  st.ensureActive()
  let eff = effectiveZoneSizes(st, ui.viewport(), hasLeft, hasRight,
    hasTop, hasBottom)
  ## one balanced spacing: splitters carry max(splitterSize, gap)
  ## on both axes; container gaps stay 0 so nothing double-counts
  let vp = ui.viewport()
  let gapW = max(splitterSize, lengthPx(gap, vp.w))
  let gapH = max(splitterSize, lengthPx(gap, vp.h))
  var cols: seq[WidgetNode] = @[]
  if hasTop:
    cols.add st.zoneNode(ui, key, dzTop, radius, eff.top)
    cols.add ui.splitterNode(key, dzTop, horizontal = false,
      dragging = st.dragActive and st.dragZone == dzTop, size = gapH)
  var mid: seq[WidgetNode] = @[]
  if hasLeft:
    mid.add st.zoneNode(ui, key, dzLeft, radius, eff.left)
    mid.add ui.splitterNode(key, dzLeft, horizontal = true,
      dragging = st.dragActive and st.dragZone == dzLeft, size = gapW)
  if hasCenter:
    mid.add st.zoneNode(ui, key, dzCenter, radius, 0'f32)
  else:
    mid.add ui.centerPlaceholder(key, radius)
  if hasRight:
    mid.add ui.splitterNode(key, dzRight, horizontal = true,
      dragging = st.dragActive and st.dragZone == dzRight, size = gapW)
    mid.add st.zoneNode(ui, key, dzRight, radius, eff.right)
  cols.add row(mid, gap = 0'px).withSizing(grow = 1,
    limits = SizeLimits(min: px(0)))
  if hasBottom:
    cols.add ui.splitterNode(key, dzBottom, horizontal = false,
      dragging = st.dragActive and st.dragZone == dzBottom, size = gapH)
    cols.add st.zoneNode(ui, key, dzBottom, radius, eff.bottom)
  let root = column(cols, gap = 0'px).withSizing(grow = 1,
    limits = SizeLimits(min: px(0)))
  var floating: seq[string] = @[]
  for paneId, p in st.panes:
    if p.float and paneId notin st.closed:
      floating.add paneId
  for paneId in floating:
    st.floatPane(ui, key, events, paneId, radius)
  if events.len > 0: ui.dockChanged()
  ui.docks[dockId] = st
  (node: root, events: events)

proc DockView*(ui: var WidgetUi; key: string; panes: openArray[DockPaneDecl];
                gap = dockGap; radius = dockRadius): WidgetNode =
  ## dock layout from pane declarations; see module doc. Panes are
  ## usually declared with the Dock macro. Emits DockPaneClosed /
  ## DockPaneUndocked / DockPaneDocked as the user rearranges panes.
  let rendered = renderDock(ui, key, panes, gap, radius)
  for ev in rendered.events:
    case ev.kind
    of dekClosed: emit DockPaneClosed(id: ev.pane)
    of dekUndocked: emit DockPaneUndocked(id: ev.pane)
    of dekDocked: emit DockPaneDocked(id: ev.pane, zone: ev.zone)
  rendered.node

proc dockSnapshot*(ui: var WidgetUi; key: string): DockState =
  ## current dock state (placement, sizes, closed set) for hosts/tests
  ui.docks.getOrDefault(widgetId(key), DockState())

proc resetDock*(ui: var WidgetUi; key: string) =
  ## restore every declared pane to its declared zone, reopening closed
  ## panes and re-docking floated ones
  let dockId = widgetId(key)
  if dockId notin ui.docks: return
  var st = ui.docks[dockId]
  st.closed.setLen(0)
  st.order = initTable[DockZone, seq[string]]()
  st.active = initTable[DockZone, string]()
  st.menuFor = ""
  for paneId in st.declOrder:
    if paneId in st.panes:
      var p = st.panes[paneId]
      p.float = false
      st.panes[paneId] = p
      st.appendToOrder(paneId, p.decl.zone)
  st.ensureActive()
  ui.docks[dockId] = st
  ui.dockChanged()

proc openDockPane*(ui: var WidgetUi; key, paneId: string) =
  ## reopen one closed pane into its declared zone (as active tab)
  let dockId = widgetId(key)
  if dockId notin ui.docks: return
  var st = ui.docks[dockId]
  if paneId notin st.panes: return
  for i, cid in st.closed:
    if cid == paneId: st.closed.delete(i)
  var p = st.panes[paneId]
  p.float = false
  st.panes[paneId] = p
  st.appendToOrder(paneId, p.decl.zone)
  st.active[p.decl.zone] = paneId
  ui.docks[dockId] = st
  ui.dockChanged()

proc undockDockPane*(ui: var WidgetUi; key, paneId: string) =
  ## pop a docked pane into its own floating (windowed) window
  let dockId = widgetId(key)
  if dockId notin ui.docks: return
  var st = ui.docks[dockId]
  var events: seq[DockEvent] = @[]
  undockPane(ui, st, events, key, paneId)
  ui.docks[dockId] = st
  ui.dockChanged()

proc openDockMenu*(ui: var WidgetUi; key, paneId: string) =
  ## open a floated pane's dock-zone menu
  let dockId = widgetId(key)
  if dockId notin ui.docks: return
  var st = ui.docks[dockId]
  st.menuFor = paneId
  st.menuFresh = true
  ui.docks[dockId] = st
  ui.dockChanged()

macro Dock*(args: varargs[untyped]): untyped =
  ## Dock("main", gap = 8'px, radius = 12'f32): with pane lines
  ##   left "id", "Title", 280'px:
  ##     bodyWidget
  ## Zones: left right top bottom center. Second pane in a zone = tab.
  if args.len < 2:
    error("Dock needs a key and a pane block: Dock(\"main\"):", args)
  let uiArg = newCall(newIdentNode("currentUi"))
  let keyArg = args[0]
  let blockArg = args[^1]
  if blockArg.kind != nnkStmtList:
    error("Dock takes a trailing pane block", blockArg)
  var gapArg: NimNode = nil
  var radiusArg: NimNode = nil
  for i in 1 ..< args.len - 1:
    let arg = args[i]
    if arg.kind in {nnkExprColonExpr, nnkExprEqExpr} and arg[0].kind == nnkIdent:
      case $arg[0]
      of "gap": gapArg = arg[1]
      of "radius": radiusArg = arg[1]
      else: error("Dock: unknown option " & $arg[0] & " (gap, radius)", arg)
    else:
      error("Dock options are named: gap = ..., radius = ...", arg)
  let declsVar = genSym(nskVar, "dockDecls")
  result = newStmtList()
  var build = newStmtList()
  build.add quote do:
    var `declsVar`: seq[DockPaneDecl] = @[]
  const zoneIdents = ["left", "right", "top", "bottom", "center"]
  let zoneKinds = [ident("dzLeft"), ident("dzRight"), ident("dzTop"),
    ident("dzBottom"), ident("dzCenter")]
  for stmt in blockArg:
    if stmt.kind == nnkCommentStmt:
      continue
    if stmt.kind notin {nnkCall, nnkCommand} or stmt[0].kind != nnkIdent or
        $stmt[0] notin zoneIdents:
      error("Dock block holds pane lines: left/right/top/bottom/center " &
        "\"id\", \"Title\"[, size][, radius = ...]: body", stmt)
    var zoneNode = ident("dzCenter")
    for i, name in zoneIdents:
      if $stmt[0] == name: zoneNode = zoneKinds[i]
    if stmt.len < 4:
      error("Dock pane needs an id, a title and a body block", stmt)
    let bodyBlock = stmt[^1]
    if bodyBlock.kind != nnkStmtList:
      error("Dock pane body must be a block", bodyBlock)
    let idArg = stmt[1]
    let titleArg = stmt[2]
    var sizeArg = newCall(ident("px"), newLit(0))
    var radiusValue: NimNode = nil
    var closableValue: NimNode = nil
    for i in 3 ..< stmt.len - 1:
      let arg = stmt[i]
      if arg.kind in {nnkExprColonExpr, nnkExprEqExpr} and arg[0].kind == nnkIdent:
        case $arg[0]
        of "radius": radiusValue = arg[1]
        of "closable": closableValue = arg[1]
        else: error("Dock pane: unknown option " & $arg[0], arg)
      elif i == 3:
        sizeArg = arg
      else:
        error("Dock pane: unexpected argument (named options: radius, closable)", arg)
    let bodyNodes = genSym(nskVar, "paneNodes")
    var closureBody = newStmtList()
    closureBody.add quote do:
      var `bodyNodes`: seq[WidgetNode] = @[]
    for bodyStmt in bodyBlock:
      if bodyStmt.kind == nnkCommentStmt:
        continue
      case bodyStmt.kind
      of nnkLetSection, nnkVarSection, nnkConstSection, nnkForStmt,
         nnkWhileStmt, nnkIfStmt, nnkWhenStmt, nnkDiscardStmt:
        error("Dock pane body holds one widget expression per line", bodyStmt)
      else:
        closureBody.add quote do:
          `bodyNodes`.add `bodyStmt`
    closureBody.add quote do:
      if `bodyNodes`.len == 1: `bodyNodes`[0]
      else: column(`bodyNodes`, gap = 4'px)
    let procBody = closureBody
    let radiusPart = if radiusValue != nil: radiusValue else: newLit(-1.0'f32)
    let closablePart = if closableValue != nil: closableValue else: newLit(true)
    build.add quote do:
      `declsVar`.add DockPaneDecl(id: `idArg`, title: `titleArg`,
        zone: `zoneNode`, size: `sizeArg`, radius: `radiusPart`,
        closable: `closablePart`,
        body: proc(): WidgetNode =
          `procBody`)
  let gapPart = if gapArg != nil: gapArg else: bindSym"dockGap"
  let radiusPart = if radiusArg != nil: radiusArg else: bindSym"dockRadius"
  build.add quote do:
    DockView(`uiArg`, `keyArg`, `declsVar`, gap = `gapPart`,
      radius = `radiusPart`)
  result.add newTree(nnkBlockStmt, newEmptyNode(), build)
