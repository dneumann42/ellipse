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
## Dragging a folder tab onto another zone moves the pane there as
## a tab. Empty edge zones open a drop preview near the edge and an
## empty center can be restored from the middle of the dock.
##
## DockViewMenu adds a "View" menu for a dock: layout presets, a
## Not-docked submenu restoring floating/Closed panes, and
## save/load of named layouts as NIF files (captureDockLayout /
## applyDockLayout / saveDockLayoutTo / loadDockLayoutFrom).

import std/[algorithm, macros, math, os, strutils, tables]
import ../../serialization/serialization
import ../watched
import ./[context, button, icon, icons, label, menu, popover, regions, textField, tooltip, windowDecoration]

defineEvent DockPaneClosed(id: string)
defineEvent DockPaneUndocked(id: string)
defineEvent DockPaneDocked(id: string, zone: DockZone)
defineEvent DockLayoutSaved(name: string)
defineEvent DockLayoutLoaded(name: string)
defineEvent DockPresetApplied(preset: string)

type
  DockEvent = object
    pane: string
    case
    of Closed:
      discard
    of Undocked:
      discard
    of Docked:
      zone: DockZone

const AllZones = [DockZone.Left, DockZone.Top, DockZone.Right,
                    DockZone.Bottom, DockZone.Center]
const MinZoneSize = 110'f32
const
  SplitterSize = 6'f32
  DockHeaderHeight = 26'f32
  FolderTabInsetH = 4'f32 ## inactive folder tabs sit this far below the active tab
  FolderTabMaxRadius = 12'f32
  FolderTabTextSize = 14'f32
  DockRadius = 5'f32
  DockGap = 4'px
const DefaultZoneSizes: array[DockZone, float32] = [280, 180, 300, 180, 0]

## floating panel chrome: the column's 6px padding on every side sits
## outside the explicit floatW/floatH content size, so a popped-out
## window measures floatW + FloatChromeW across
const
  FloatChromeW = 12'f32
  DefaultFloatW = 480'f32
  DefaultFloatH = 320'f32
  MinFloatW = 80'f32
  MinFloatH = 60'f32
  FloatGripH = 12'f32

proc zoneName(zone: DockZone): string =
  case zone
  of Left: "left"
  of Top: "top"
  of Right: "right"
  of Bottom: "bottom"
  of Center: "center"

proc paneWidgetId(key, paneId: string): WidgetId =
  widgetId(key & "/pane/" & paneId)

proc tabWidgetId(key, paneId: string): WidgetId =
  widgetId(key & "/tab/" & paneId)

proc panelWidgetId(key, paneId: string): WidgetId =
  widgetId(key & "/panel/" & paneId)

proc dockControlsId(key: string): WidgetId =
  childId(key, "dock-controls")

proc animateDock[T](ui: var WidgetUi; dock: string; key: WidgetId; target: T;
                    transition: Transition; parent = WidgetId()): T =
  ui.animate(key, target, transition, parent, wakeOwner = dockControlsId(dock))

proc splitWidgetId(key: string; zone: DockZone): WidgetId =
  widgetId(key & "/split/" & zoneName(zone))

proc floatWidgetId(key, paneId: string): WidgetId =
  widgetId(key & "/float/" & paneId)

proc zoneSize(st: DockState; zone: DockZone): float32 =
  case zone
  of Left: st.leftW
  of Top: st.topH
  of Right: st.rightW
  of Bottom: st.bottomH
  of Center: 0

proc setZoneSize(st: var DockState; zone: DockZone; value: float32) =
  case zone
  of Left: st.leftW = value
  of Top: st.topH = value
  of Right: st.rightW = value
  of Bottom: st.bottomH = value
  of Center: discard

proc saneZoneSize(v, fallback: float32): float32 =
  ## stored/effective zone sizes are always in [MinZoneSize, 1e6]:
  ## NaN, negative, zero, or absurd values reset to the zone default,
  ## anything below the minimum rises to it - a zone can never reach
  ## layout with a negative or non-finite explicit size
  if v != v or v <= 0 or v > 1_000_000'f32: fallback
  elif v < MinZoneSize: MinZoneSize
  else: v

proc ensureSizes(st: var DockState) =
  for zone in AllZones:
    if zone != DockZone.Center:
      st.setZoneSize(zone, saneZoneSize(st.zoneSize(zone),
        DefaultZoneSizes[zone]))

proc ensureActive(st: var DockState) =
  for zone in AllZones:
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

proc queuePanelInvalidate(st: var DockState; paneId: string) =
  ## A pane returning from float/close must recapture its zone-panel
  ## segment on a later frame: the segment captured on the placement-
  ## change frame itself (float layer still resolving) loses the pane
  ## body, and region replay then keeps it missing. renderDock
  ## invalidates queued panels at its end, so the next visit reruns.
  if paneId notin st.pendingInvalidate:
    st.pendingInvalidate.add paneId

proc closePane(st: var DockState; events: var seq[DockEvent]; paneId: string) =
  if paneId notin st.panes: return
  var p = st.panes[paneId]
  var alreadyClosing = false
  for ct in st.closingTabs:
    if ct.pane == paneId: alreadyClosing = true; break
  if not alreadyClosing:
    st.closingTabs.add DockClosingTab(pane: paneId, zone: p.decl.zone,
      title: p.decl.title,
      wasActive: st.active.getOrDefault(p.decl.zone) == paneId)
  p.float = false
  inc p.gen
  st.panes[paneId] = p
  st.queuePanelInvalidate(paneId)
  if paneId notin st.closed:
    st.closed.add paneId
  st.removeFromOrder(paneId)
  if st.menuFor == paneId: st.menuFor = ""
  events.add Closed(pane: paneId)

proc undockPane(ui: var WidgetUi; st: var DockState;
                events: var seq[DockEvent]; key, paneId: string) =
  if paneId notin st.panes: return
  var p = st.panes[paneId]
  if p.float: return
  ## capture the pane's full panel rect (not the dock bar): the popped-out
  ## window keeps the size and the exact spot the pane occupied in the UI
  let bounds = ui.gui.widgetBounds(widgetId(key & "/panel/" & paneId))
  if bounds.isSome:
    let b = bounds.get
    p.floatW = max(b.w - FloatChromeW, 1'f32)
    p.floatH = max(b.h - FloatChromeW, 1'f32)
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
  elif p.floatW <= 0 or p.floatH <= 0:
    p.floatW = DefaultFloatW
    p.floatH = DefaultFloatH
    p.floatAnchored = false
  p.prevZone = p.decl.zone
  let ids = st.order.getOrDefault(p.decl.zone, @[])
  p.prevIndex = 0
  for i, pid in ids:
    if pid == paneId: p.prevIndex = i
  p.float = true
  inc p.gen
  st.panes[paneId] = p
  st.queuePanelInvalidate(paneId)
  st.removeFromOrder(paneId)
  if st.menuFor == paneId: st.menuFor = ""
  events.add Undocked(pane: paneId)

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
  inc p.gen
  st.panes[paneId] = p
  st.queuePanelInvalidate(paneId)
  for i, cid in st.closed:
    if cid == paneId: st.closed.delete(i)
  st.appendToOrder(paneId, zone)
  st.active[zone] = paneId
  st.menuFor = ""
  events.add Docked(pane: paneId, zone: zone)

proc seedDock(ui: var WidgetUi; st: var DockState;
              panes: openArray[DockPaneDecl]) =
  ## first frame: decls are placement; later frames: decls refresh
  ## bodies/titles only (state owns placement, sizes, Closed set)
  let first = not st.seeded
  if first:
    st.seeded = true
    for decl in panes:
      st.panes[decl.id] = DockPaneState(decl: decl, initialZone: decl.zone)
      st.declOrder.add decl.id
      if decl.initiallyClosed:
        st.closed.add decl.id
      else:
        st.appendToOrder(decl.id, decl.zone)
      if decl.zone != DockZone.Center and st.zoneSize(decl.zone) <= 0:
        let probe = box(widgetId("dock/probe"), id = widgetId("dock/probe"),
          width = if decl.zone in {DockZone.Left, DockZone.Right}: decl.size else: px(0),
          height = if decl.zone in {DockZone.Top, DockZone.Bottom}: decl.size else: px(0))
        let sized = preferredSize(probe, ui.viewport())
        let pxSize = if decl.zone in {DockZone.Left, DockZone.Right}: sized.width else: sized.height
        if pxSize > 0:
          st.setZoneSize(decl.zone, pxSize)
  else:
    for decl in panes:
      if decl.id in st.panes:
        var p = st.panes[decl.id]
        p.decl.body = decl.body
        p.decl.title = decl.title
        p.decl.closable = decl.closable
        p.decl.floatMode = decl.floatMode
        if decl.radius >= 0: p.decl.radius = decl.radius
        st.panes[decl.id] = p
      else:
        st.panes[decl.id] = DockPaneState(decl: decl, initialZone: decl.zone)
        st.declOrder.add decl.id
        if decl.initiallyClosed:
          st.closed.add decl.id
        else:
          st.appendToOrder(decl.id, decl.zone)
  st.ensureSizes()
  if first:
    for zone in AllZones:
      st.initialSizes[zone] = st.zoneSize(zone)
  st.ensureActive()

proc splitterDrag(ui: var WidgetUi; st: var DockState; key: string;
                  zone: DockZone; horizontal: bool; dir: float32) =
  ## dir: +1 grows the zone when dragging toward +axis (left/top),
  ## -1 the other way (right/bottom splitters move the zone's inner edge)
  let id = splitWidgetId(key, zone)
  ui.tooltip(id, "Drag to resize the dock zones")
  ui.noteCursor(id, if horizontal: CursorKind.EwResize else: CursorKind.NsResize)
  let press = ui.pressIn(id)
  if press.isSome and not ui.pointerUsed:
    ui.pointerUsed = true
    ui.capture(id, if horizontal: CursorKind.EwResize else: CursorKind.NsResize)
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
        st.setZoneSize(zone, clamp(nextSize, MinZoneSize, 4096'f32))
    else:
      st.dragActive = false

proc splitterNode(ui: var WidgetUi; key: string; zone: DockZone;
                  horizontal: bool; dragging: bool;
                  size = SplitterSize): WidgetNode =
  ## the splitter carries the full inter-zone spacing
  ## (max(SplitterSize, dock gap)) so every pane gap measures the
  ## same on both axes
  let id = splitWidgetId(key, zone)
  region(id, onChange(), (horizontal, dragging, size)):
    let active = dragging or ui.hovered(id)
    let ink = if dragging: ui.theme.accent else: ui.theme.border
    ui.build:
      box(id, id = id, width = px(if horizontal: size else: 0'f32),
          height = px(if horizontal: 0'f32 else: size), shrink = 0):
        if active:
          fill(ink, 1, if horizontal: insetArea(2, 0, 2, 0)
                       else: insetArea(0, 2, 0, 2))

proc dragPreviewKey(key: string; zone: DockZone): WidgetId =
  widgetId(key & "/dragpreview/" & zoneName(zone))

proc dockAreaId(key: string): WidgetId =
  childId(key, "dock-area")

type DockDropTarget = tuple[zone: DockZone, ok: bool, preview: Rect]

proc dockDropTarget(ui: var WidgetUi; key: string; st: DockState;
                   p: Vec2): DockDropTarget =
  # The preview is a layer, so these bounds never include the preview
  # or a splitter created by it. The same geometry drives release.
  let area = ui.gui.widgetBounds(dockAreaId(key))
  if area.isNone or not area.get.contains(p):
    return
  let dock = area.get
  var panes: array[DockZone, Rect]
  var occupied: set[DockZone]
  for zone in AllZones:
    let active = st.active.getOrDefault(zone)
    if active.len == 0: continue
    let bounds = ui.gui.widgetBounds(panelWidgetId(key, active))
    if bounds.isSome:
      let b = bounds.get
      panes[zone] = rect(b.x, b.y - DockHeaderHeight, b.w, b.h + DockHeaderHeight)
      occupied.incl zone

  var midY = dock.y
  var midEnd = dock.y + dock.h
  if DockZone.Top in occupied:
    let split = ui.gui.widgetBounds(splitWidgetId(key, DockZone.Top))
    midY = if split.isSome: split.get.y + split.get.h
           else: panes[DockZone.Top].y + panes[DockZone.Top].h
  if DockZone.Bottom in occupied:
    let split = ui.gui.widgetBounds(splitWidgetId(key, DockZone.Bottom))
    midEnd = if split.isSome: split.get.y else: panes[DockZone.Bottom].y
  let midH = max(0'f32, midEnd - midY)

  var entries, previews: array[DockZone, Rect]
  for zone in [DockZone.Top, DockZone.Bottom]:
    let height = min(st.zoneSize(zone), dock.h * 0.45'f32)
    let entry = min(height, 64'f32)
    entries[zone] = rect(dock.x,
      if zone == DockZone.Top: dock.y else: dock.y + dock.h - entry, dock.w, entry)
    previews[zone] = rect(dock.x,
      if zone == DockZone.Top: dock.y else: dock.y + dock.h - height, dock.w, height)
  for zone in [DockZone.Left, DockZone.Right]:
    let width = min(st.zoneSize(zone), dock.w * 0.45'f32)
    let entry = min(width, 64'f32)
    entries[zone] = rect(
      if zone == DockZone.Left: dock.x else: dock.x + dock.w - entry, midY, entry, midH)
    previews[zone] = rect(
      if zone == DockZone.Left: dock.x else: dock.x + dock.w - width, midY, width, midH)
  # When the center is hidden, the side panes may fill the middle.
  let centerWidth = dock.w * 0.4'f32
  previews[DockZone.Center] = rect(dock.x + (dock.w - centerWidth) * 0.5'f32,
    midY, centerWidth, midH)

  for zone in occupied - {st.tabDragFrom}:
    if p.y < panes[zone].y + DockHeaderHeight and panes[zone].contains(p):
      for paneId in st.order.getOrDefault(zone):
        let bounds = ui.gui.widgetBounds(tabWidgetId(key, paneId))
        if bounds.isSome and bounds.get.contains(p):
          return (zone, true, Rect())

  # An explicit edge can take over even where two previews overlap.
  for zone in [DockZone.Top, DockZone.Bottom, DockZone.Left, DockZone.Right]:
    if zone notin occupied and entries[zone].contains(p):
      return (zone, true, previews[zone])

  # Once visible, the entire highlight accepts the drop. The pointer
  # need not stay pinned to the edge strip that opened it.
  if st.tabDropOk and st.tabDropZone notin occupied and
      previews[st.tabDropZone].contains(p):
    return (st.tabDropZone, true, previews[st.tabDropZone])
  if DockZone.Center notin occupied and previews[DockZone.Center].contains(p):
    return (DockZone.Center, true, previews[DockZone.Center])

  for zone in AllZones:
    if zone in occupied and panes[zone].contains(p):
      return (zone, true, Rect())

proc paneInteractions(ui: var WidgetUi; st: var DockState;
                      events: var seq[DockEvent]; key: string) =
  ## click handling against last frame's bounds, before any node builds
  for zone in AllZones:
    let ids = st.order.getOrDefault(zone, @[])
    if ids.len == 0: continue
    for pid in ids:
      if ui.clicked(tabWidgetId(key, pid)):
        st.active[zone] = pid
      ## press a folder tab: potential drag into another zone.
      ## Record only — clicked() above already consumed this press
      ## (pointerUsed), so capture waits until the drag threshold
      ## passes (see below); a plain click still activates the tab.
      let tabPress = ui.pressIn(tabWidgetId(key, pid))
      if tabPress.isSome and st.tabDragPane.len == 0:
        st.tabDragPane = pid
        st.tabDragFrom = zone
        st.tabDragX = tabPress.get.x
        st.tabDragY = tabPress.get.y
        st.tabDragArmed = false
        st.tabDropOk = false
    ## folder tabs are hand-rolled boxes: Enter/Space on the focused
    ## tab activates it, like the Button they replaced
    for pid in ids:
      let tabId = tabWidgetId(key, pid)
      if ui.focused(tabId):
        var kept: typeof(ui.input.keys)
        for stroke in ui.input.keys:
          if (case stroke:
              of Enter: true
              of Text(text): text == " "
              else: false):
            st.active[zone] = pid
          else:
            kept.add stroke
        ui.input.keys = kept
        break
    let activeId = st.active.getOrDefault(zone, ids[0])
    if ids.len > 1:
      let panelId = panelWidgetId(key, activeId)
      ui.gui.runtime.note(WheelAbove, panelId, DockHeaderHeight.int)
      let input = ui.inputSnapshot()
      let wheel = input.wheel
      let panelB = ui.gui.widgetBounds(panelId)
      if wheel != vec2(0, 0) and panelB.isSome:
        let barRect = rect(panelB.get.x,
          panelB.get.y - DockHeaderHeight, panelB.get.w, DockHeaderHeight)
        if not input.pointerOutside and barRect.contains(input.pointer) and
            not ui.gui.occluded(panelId, input.pointer):
          ui.input.wheel = vec2(0, 0)
          let dir = if wheel.x != 0: wheel.x else: wheel.y
          var off = st.tabScroll.getOrDefault(zone, 0)
          off += (if dir < 0: 1 else: -1)
          st.tabScroll[zone] = clamp(off, 0, max(0, ids.len - 1))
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
      ui.capture(spacerId, CursorKind.Move)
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
  ## tab drag: arm past a threshold, track the drop zone under the
  ## pointer, drop = redock as a tab in the target zone
  if st.tabDragPane.len > 0:
    let tabId = tabWidgetId(key, st.tabDragPane)
    var cancelDrag = false
    var keptKeys: typeof(ui.input.keys)
    for stroke in ui.input.keys:
      if stroke.kindOf == Escape: cancelDrag = true
      else: keptKeys.add stroke
    if cancelDrag:
      ui.input.keys = keptKeys
      if ui.capturing(tabId).isSome:
        ui.capture(WidgetId(), CursorKind.Default)
      st.tabDragPane = ""
      st.tabDragArmed = false
      st.tabDropOk = false
    elif not st.tabDragArmed and ui.input.held() and
        abs(ui.input.pointer.x - st.tabDragX) +
          abs(ui.input.pointer.y - st.tabDragY) > 8:
      st.tabDragArmed = true
      ui.pointerUsed = true
      ui.capture(tabId, CursorKind.Move)
    if st.tabDragArmed:
      let cap = ui.capturing(tabId)
      let released = ui.input.pointerReleased()
      let pointer = released.get(ui.input.pointer)
      let outside = ui.inputSnapshot().pointerOutside
      let target = if not outside or released.isSome:
                     dockDropTarget(ui, key, st, pointer)
                   else: default(DockDropTarget)
      if cap.isSome:
        st.tabDropZone = target.zone
        st.tabDropOk = target.ok
        st.tabDropPreview = target.preview
      else:
        if not ui.input.held() and target.ok and target.zone != st.tabDragFrom and
            st.tabDragPane in st.order.getOrDefault(st.tabDragFrom):
          let paneId = st.tabDragPane
          st.removeFromOrder(paneId)
          st.redockPane(events, paneId, target.zone, replace = false)
        st.tabDragPane = ""
        st.tabDragArmed = false
        st.tabDropOk = false
    elif not ui.input.held():
      st.tabDragPane = ""

proc folderTabWidth(ui: WidgetUi; title: string): float32 =
  ui.font.textWidth(title, FolderTabTextSize) + 24

proc dockedBar(ui: var WidgetUi; key: string; st: var DockState;
               zone: DockZone; rises: openArray[float32];
               barWHint: float32): WidgetNode =
  var bar: seq[WidgetNode] = @[]
  let ids = st.order.getOrDefault(zone, @[])
  let activeId = st.active.getOrDefault(zone, "")
  let panelId = panelWidgetId(key, activeId)
  ## tab bar virtualization: only the tabs fitting the bar width
  ## (from the scroll offset) are built; the crossing tab is
  ## clipped by OverflowMode.Hidden, the rest are reachable by wheel
  ## scrolling over the bar (paneInteractions). The active tab is
  ## always kept visible by adjusting the offset here.
  var widths: seq[float32] = @[]
  for pid in ids:
    widths.add folderTabWidth(ui, st.panes[pid].decl.title)
  let barBounds = ui.gui.widgetBounds(panelId)
  ## width from zone geometry (renderDock) or last frame's panel
  ## bounds (same width, tab bar sits directly above it): the build
  ## may not rerun while idle, so frame 1 must already subset
  ## correctly without previous bounds
  let barW = max(barWHint,
    if barBounds.isSome: barBounds.get.w else: 0'f32)
  var off = clamp(st.tabScroll.getOrDefault(zone, 0), 0,
    max(0, ids.len - 1))
  if barW > 0 and ids.len > 0:
    var activeIdx = 0
    for i, pid in ids:
      if pid == activeId: activeIdx = i; break
    ## reveal the active tab only when activation changes, so
    ## manual wheel scrolling away from it is not fought
    if st.tabScrollActive.getOrDefault(zone) != activeId:
      st.tabScrollActive[zone] = activeId
      if activeIdx < off:
        off = activeIdx
      else:
        var w = 2'f32 * (activeIdx - off).float32
        for i in off .. activeIdx: w += widths[i]
        while off < activeIdx and w > barW:
          w -= widths[off] + 2'f32
          inc off
    ## clamp: never scroll past the last page (tail fitting the bar)
    var tailW = 0'f32
    var maxOff = ids.len - 1
    for i in countdown(ids.len - 1, 0):
      tailW += widths[i] + 2'f32
      if tailW > barW:
        maxOff = i + 1
        break
      if i == 0: maxOff = 0
    off = min(off, maxOff)
  if st.tabScroll.getOrDefault(zone, -1) != off:
    st.tabScroll[zone] = off
  var usedW = 0'f32
  for i, pid in ids:
    if i < off: continue
    if i > off and barW > 0 and usedW + widths[i] > barW: break
    ## folder tab: hand-rolled box (paints live in zoneNode, behind /
    ## merged with the panel body); focus + Enter/Space handled like
    ## the Button it replaces (see paneInteractions). All boxes are
    ## full height; the rise animation sinks paint + text instead.
    let tabId = tabWidgetId(key, pid)
    registerFocus(tabId)
    let isActive = pid == activeId
    let title = st.panes[pid].decl.title
    ui.tooltip(tabId, title)
    let tabW = folderTabWidth(ui, title)
    let sink = (1 - rises[i]) * FolderTabInsetH
    let textX = (tabW - ui.font.textWidth(title, FolderTabTextSize)) / 2
    let tabNode = region(childId(tabId.widgetIdLabel, "title"), onChange(),
                         (title, tabW, textX, sink, isActive)):
      ui.noteCursor(tabId, CursorKind.Pointer)
      let ink = if isActive or ui.hovered(tabId): ui.theme.text else: ui.theme.muted
      ui.build:
        box(tabId, id = tabId, width = px(tabW), height = px(DockHeaderHeight),
            shrink = 0):
          textPaint(title, FolderTabTextSize, ink,
            DrawArea(offsetX: textX, offsetY: sink, offsetHeight: -sink))
    bar.add tabNode
    usedW += widths[i] + 2'f32
    ## keep the close channel initialized at 1 so a later close
    ## animates from fully open
    discard ui.animateDock(key, widgetId(tabId.widgetIdLabel & "/close"),
      1'f32, damp(20), parent = tabId)
  ## closing tabs collapse out of the bar (width + alpha + sink)
  var stillClosing: seq[DockClosingTab] = @[]
  for ct in st.closingTabs:
    if ct.zone != zone:
      stillClosing.add ct
      continue
    let tabId = tabWidgetId(key, ct.pane)
    let factor = ui.animateDock(key,
      widgetId(tabId.widgetIdLabel & "/close"), 0'f32, damp(20),
      parent = tabId)
    if factor < 0.02'f32: continue
    stillClosing.add ct
    let naturalW = folderTabWidth(ui, ct.title)
    let w = naturalW * factor
    let baseInk = if ct.wasActive: ui.theme.text else: ui.theme.muted
    let sink = if ct.wasActive: (1 - factor) * FolderTabInsetH
               else: FolderTabInsetH
    let textX = (w - ui.font.textWidth(ct.title, FolderTabTextSize)) / 2
    let tabNode = ui.build:
      box(tabId, id = tabId, width = px(w), height = px(DockHeaderHeight),
          shrink = 0):
        textPaint(ct.title, FolderTabTextSize,
          withAlpha(baseInk, factor),
          DrawArea(offsetX: textX, offsetY: sink, offsetHeight: -sink))
    bar.add tabNode
  st.closingTabs = stillClosing
  let spacerId = if activeId != "": paneWidgetId(key, activeId)
                 else: widgetId(key & "/barspacer/" & zoneName(zone))
  if activeId != "": ui.noteCursor(spacerId, CursorKind.Move)
  let spacer = ui.build:
    box(spacerId, id = spacerId, height = px(DockHeaderHeight), grow = 1)
  bar.add spacer
  if activeId != "":
    let undockId = widgetId(key & "/undock/" & activeId)
    ui.tooltip(undockId,
      if st.panes[activeId].decl.floatMode == DockFloatMode.InApp:
        "Float pane over the workspace"
      else:
        "Undock pane into its own window")
    bar.add IconButton(undockId, IconSquareArrowOutUpRight,
      width = 24'px, height = px(DockHeaderHeight), padding = 6, flat = true)
    if st.panes[activeId].decl.closable:
      let closeId = widgetId(key & "/close/" & activeId)
      ui.tooltip(closeId, "Close pane")
      bar.add IconButton(closeId, IconX, width = 24'px, height = px(DockHeaderHeight), padding = 6, flat = true)
  ## no left padding: the first tab sits flush with the panel's left
  ## edge so the border runs continuous into it. Plain layout row
  ## (no region): tab boxes stay owned by the parent region, so
  ## cross-zone drops never fight slot ownership transfers
  row(bar, gap = 2'px, padding = Insets(right: 4'px)).withSizing(shrink = 0)

proc paneRadius(decl: DockPaneDecl; DockRadius: float32): float32 =
  if decl.radius >= 0: decl.radius else: DockRadius

const
  MinCenterW = 180'f32
  MinCenterH = 120'f32

proc clampZonePair(a, b, avail: float32): tuple[a, b: float32] =
  ## shrink a+b toward MinZoneSize each when they exceed avail;
  ## unchanged when they fit. Effective sizes only - the stored
  ## DockState sizes survive a temporarily small window.
  let room = if avail != avail: 0'f32 else: avail
  if a + b <= room:
    return (a, b)
  let slackA = max(0'f32, a - MinZoneSize)
  let slackB = max(0'f32, b - MinZoneSize)
  let slack = slackA + slackB
  if slack <= 0:
    return (a, b)
  let excess = a + b - room
  ## floor at MinZoneSize: when avail cannot fit both minimums the
  ## zones keep their minimums (the window overflows) instead of
  ## shrinking through zero into negative explicit sizes
  ((if a > 0: max(MinZoneSize, a - excess * slackA / slack) else: a),
   (if b > 0: max(MinZoneSize, b - excess * slackB / slack) else: b))

proc effectiveZoneSizes(st: DockState; vp: Rect; hasLeft, hasRight,
                        hasTop, hasBottom: bool):
    tuple[left, right, top, bottom: float32] =
  result = (left: st.leftW, right: st.rightW, top: st.topH, bottom: st.bottomH)
  if hasLeft or hasRight:
    let avail = vp.w - MinCenterW - 24'f32
    let (l2, r2) = clampZonePair(if hasLeft: st.leftW else: 0'f32,
      if hasRight: st.rightW else: 0'f32, avail)
    if hasLeft: result.left = saneZoneSize(l2, DefaultZoneSizes[DockZone.Left])
    if hasRight: result.right = saneZoneSize(r2, DefaultZoneSizes[DockZone.Right])
  if hasTop or hasBottom:
    let avail = vp.h - MinCenterH - 24'f32
    let (t2, b2) = clampZonePair(if hasTop: st.topH else: 0'f32,
      if hasBottom: st.bottomH else: 0'f32, avail)
    if hasTop: result.top = saneZoneSize(t2, DefaultZoneSizes[DockZone.Top])
    if hasBottom: result.bottom = saneZoneSize(b2, DefaultZoneSizes[DockZone.Bottom])

proc zoneNode(st: var DockState; ui: var WidgetUi; key: string;
              zone: DockZone; radius: float32; effSize: float32;
              fill = false; barW = 0'f32; squeeze = false): WidgetNode =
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
  let highlighted = st.tabDragArmed and st.tabDropOk and st.tabDropZone == zone
  let panelDeps = (activeId, int(zone), int(effSize * 16), pane.full,
                   pane.decl.title, pane.gen, rad, highlighted)
  ## folder tabs, paint order: inactive tabs first (recessed, their
  ## bases buried under the panel body), panel body next (its top
  ## edge crosses behind the inactive tabs), active tab last in
  ## panel color merging into the body (its fill covers the panel
  ## top edge under it; sides/top outlined open at the bottom).
  ## The tab bar lives OUTSIDE the panel region: tab boxes belong to
  ## zones, not panes, so inside the active pane's panel region they
  ## changed owning slot on every activation and cross-zone drops
  ## raised duplicate-ID placement errors. Panel paints below use
  ## offsets relative to the content box (panelTopY rel. column top
  ## minus the bar height).
  let tabRad = min(FolderTabMaxRadius, rad)
  let panelTopY = DockHeaderHeight - 2'f32
  ## rise animation: 1 = active (flush with panel top), 0 = recessed
  ## by FolderTabInsetH. Boxes stay full height (layout-stable);
  ## only paints + text sink, so activation animates without
  ## reflowing the zone
  var rises: seq[float32] = @[]
  var activeIdx = 0
  for i, pid in ids:
    if pid == activeId: activeIdx = i
    let tabId = tabWidgetId(key, pid)
    rises.add ui.animateDock(key, tabId,
      if pid == activeId: 1'f32 else: 0'f32,
      damp(24), parent = tabId)
  for i, pid in ids:
    if pid == activeId: continue
    let tabId = tabWidgetId(key, pid)
    let sink = (1 - rises[i]) * FolderTabInsetH
    # Use the tab box as the anchor and keep this paint before the panel.
    discard region(childId(tabId.widgetIdLabel, "decoration"), onChange(), (sink, tabRad)):
      let focused = ui.focused(tabId)
      let outlineInk = if focused: withAlpha(ui.theme.accent, 0.85'f32)
                       else: ui.theme.border
      let fillTarget = if ui.hovered(tabId) or focused: ui.theme.border else: ui.theme.field
      let fillInk = ui.animColor(
        widgetId(tabId.widgetIdLabel & "/fill"), fillTarget,
        rate = 32'f32, parent = tabId)
      ui.gui.paint(tabId, fill(fillInk, tabRad,
        DrawArea(offsetY: sink, offsetHeight: FolderTabInsetH + 2 - sink)))
      ui.gui.paint(tabId, OutlineRoundedRect(roundedStroke: outlineInk,
        cornerRadius: tabRad,
        area: DrawArea(offsetX: 0.5, offsetY: sink + 0.5, offsetWidth: -1,
          offsetHeight: FolderTabInsetH + 1 - sink)))
      box(tabId, id = tabId)
  for ct in st.closingTabs:
    if ct.zone != zone: continue
    let tabId = tabWidgetId(key, ct.pane)
    let factor = ui.animateDock(key,
      widgetId(tabId.widgetIdLabel & "/close"), 0'f32, damp(20),
      parent = tabId)
    if factor < 0.02'f32: continue
    let sink = if ct.wasActive: (1 - factor) * FolderTabInsetH
               else: FolderTabInsetH
    let fillBase = if ct.wasActive: ui.theme.panel else: ui.theme.field
    ui.gui.paint(tabId, fill(withAlpha(fillBase, factor), tabRad,
      DrawArea(offsetY: sink,
        offsetHeight: FolderTabInsetH + 2 - sink)))
    ui.gui.paint(tabId, OutlineRoundedRect(
      roundedStroke: withAlpha(ui.theme.border, factor),
      cornerRadius: tabRad,
      area: DrawArea(offsetX: 0.5, offsetY: sink + 0.5, offsetWidth: -1,
        offsetHeight: FolderTabInsetH + 1 - sink)))
  let panelNode = region(panelId, onChange(), panelDeps):

    ui.gui.paint(panelId, fill(ui.theme.panel, rad,
      DrawArea(offsetY: panelTopY - DockHeaderHeight,
        offsetHeight: DockHeaderHeight - panelTopY)))
    ui.gui.paint(panelId, OutlineRoundedRect(roundedStroke: ui.theme.border,
      cornerRadius: rad,
      area: DrawArea(offsetX: 0.5,
        offsetY: panelTopY - DockHeaderHeight + 0.5,
        offsetWidth: -1, offsetHeight: -(panelTopY + 1) + DockHeaderHeight)))
    if rad > 0:
      ## straighten the top-left corner: the first folder tab sits
      ## flush with the left edge, so the border must run straight
      ## up into it instead of arcing away underneath (disconnect).
      ## Erase the arc, redraw square corner segments meeting it.
      ui.gui.paint(panelId, fill(ui.theme.panel, 0,
        DrawArea(width: 0, height: 0, offsetX: 0,
          offsetY: panelTopY - DockHeaderHeight,
          offsetWidth: rad + 1, offsetHeight: rad + 1)))
      ui.gui.paint(panelId, PaintRect(fill: ui.theme.border,
        area: DrawArea(width: 0, height: 0, offsetX: 0,
          offsetY: panelTopY - DockHeaderHeight,
          offsetWidth: 1, offsetHeight: rad + 0.5)))
      ui.gui.paint(panelId, PaintRect(fill: ui.theme.border,
        area: DrawArea(width: 0, height: 0, offsetX: 0,
          offsetY: panelTopY - DockHeaderHeight,
          offsetWidth: rad + 0.5, offsetHeight: 1)))
    if highlighted:
      ui.gui.paint(panelId, OutlineRoundedRect(
        roundedStroke: ui.theme.accent, cornerRadius: rad,
        area: DrawArea(offsetX: 3,
          offsetY: panelTopY + 3 - DockHeaderHeight,
          offsetWidth: -6, offsetHeight: -(panelTopY + 6) + DockHeaderHeight),
        roundedThickness: 2))
    var body = if pane.decl.body != nil: pane.decl.body() else: WidgetNode()
    if not body.isEmpty:
      body = body.withSizing(grow = 1, limits = SizeLimits(min: px(0)))
    ## padding-0 outer column: region bounds exclude the returned
    ## node's padding, so the panel paints (bound to panelId) would
    ## otherwise resolve against the padded content box and the
    ## body fill would cover the panel outline
    column([column([body], padding = 5'px).withSizing(grow = 1,
        limits = SizeLimits(min: px(0)))]).withSizing(grow = 1,
      limits = SizeLimits(min: px(0)))
  block:
    let tabId = tabWidgetId(key, activeId)
    let tabW = folderTabWidth(ui, pane.decl.title)
    let sink = (1 - rises[activeIdx]) * FolderTabInsetH
    let outlineInk = if ui.focused(tabId):
                       withAlpha(ui.theme.accent, 0.85'f32)
                     else: ui.theme.border
    let fillInk = ui.animateDock(key,
      widgetId(tabId.widgetIdLabel & "/fill"), ui.theme.panel,
      damp(32, epsilon = 0.002'f32), parent = tabId)
    ui.gui.paint(tabId, fill(fillInk, tabRad,
      DrawArea(offsetY: sink, offsetHeight: 2 - sink)))
    # square the fill's bottom corners off where the tab merges into
    # the panel: the rounded bottom corners would leave background
    # notches at both joins (the strip is panel-colored, same as the
    # fill above it, so its top edge is invisible)
    ui.gui.paint(tabId, fill(fillInk, 0,
      DrawArea(offsetY: DockHeaderHeight + 2 - tabRad,
        offsetHeight: tabRad - DockHeaderHeight)))
    let fx = 0.5'f32 / tabW
    let fy = (sink + 0.5'f32) / DockHeaderHeight
    let rx = tabRad / tabW
    let ry = tabRad / DockHeaderHeight
    ## side lines end at the panel top edge, not past it — except
    ## the first tab's left line, which extends down the panel's
    ## left edge to the corner arc start: the tab fill covers the
    ## straightened corner segment beneath it, so the outline must
    ## bridge over its own fill to stay connected
    let rightEnd = (panelTopY + 0.5'f32) / DockHeaderHeight
    let leftEnd = if activeIdx == 0:
      max(panelTopY + rad + 0.5'f32, DockHeaderHeight + 2'f32) /
        DockHeaderHeight
    else: rightEnd
    var outlinePoints = @[vec2(fx, leftEnd)]
    const CornerSegments = 6
    for segment in 0 .. CornerSegments:
      let angle = Pi.float32 +
        Pi.float32 / 2 * float32(segment) / float32(CornerSegments)
      outlinePoints.add vec2(fx + rx + rx * cos(angle),
        fy + ry + ry * sin(angle))
    for segment in 0 .. CornerSegments:
      let angle = Pi.float32 * 1.5'f32 +
        Pi.float32 / 2 * float32(segment) / float32(CornerSegments)
      outlinePoints.add vec2(1 - fx - rx + rx * cos(angle),
        fy + ry + ry * sin(angle))
    outlinePoints.add vec2(1 - fx, rightEnd)
    ui.gui.paint(tabId, PaintPolyline(
      points: outlinePoints,
      pathColor: outlineInk, pathThickness: 1))
  let bar = dockedBar(ui, key, st, zone, rises, barW)
  var node = column([bar, panelNode])
  let safeSize = saneZoneSize(effSize, DefaultZoneSizes[zone])
  case zone
  of Left, Right:
    node.setNodeSize(px(safeSize), px(0))
    node = node.withSizing(grow = if fill: 1'f32 else: 0'f32,
      shrink = if squeeze: 1'f32 else: 0'f32,
      limits = SizeLimits(min: px(MinZoneSize)))
  of Top, Bottom:
    node.setNodeSize(px(0), px(safeSize))
    node = node.withSizing(grow = if fill: 1'f32 else: 0'f32,
      shrink = if squeeze: 1'f32 else: 0'f32,
      limits = SizeLimits(min: px(MinZoneSize)))
  of Center:
    node = node.withSizing(grow = 1, shrink = 1,
      limits = SizeLimits(min: px(0)))
  node

proc centerPlaceholder(ui: var WidgetUi; key: string): WidgetNode =
  ## 1px invisible strip keeping the mid-row structure constant
  ## while the center is empty.
  let id = widgetId(key & "/pane/center-empty")
  ui.build:
    box(id, id = id, width = px(1), height = px(1))

proc zoneVisKey(key: string; zone: DockZone): WidgetId =
  widgetId(key & "/zonevis/" & zoneName(zone))

proc zoneGhostNode(ui: var WidgetUi; key: string; zone: DockZone;
                   radius: float32; w: float32): WidgetNode =
  ## panel fragment shown while its zone collapses to nothing
  ## (last pane Closed/undocked/moved out): size animates to 0,
  ## neighbours squeeze in as it goes
  let id = widgetId(key & "/ghost/" & zoneName(zone))
  let horizontal = zone in {DockZone.Top, DockZone.Bottom}
  ui.build:
    box(id, id = id,
      width = if horizontal: px(0) else: px(w),
      height = if horizontal: px(w) else: px(0), shrink = 0):
      fill(ui.theme.panel, radius)
      OutlineRoundedRect(roundedStroke: ui.theme.border,
        cornerRadius: radius, area: insetArea(0.5, 0.5, 0.5, 0.5))

proc showDockDropPreview(ui: var WidgetUi; key: string; zone: DockZone;
                         radius: float32; target: Rect; reveal: float32) =
  var area = target
  case zone
  of Top, Bottom:
    area.h *= reveal
    if zone == DockZone.Bottom: area.y += target.h - area.h
  of Left, Right, Center:
    area.w *= reveal
    if zone == DockZone.Right: area.x += target.w - area.w
    elif zone == DockZone.Center: area.x += (target.w - area.w) * 0.5'f32
  let anchor = dockAreaId(key)
  let dock = ui.gui.widgetBounds(anchor)
  if dock.isNone or area.w <= 0 or area.h <= 0: return
  let id = dragPreviewKey(key, zone)
  let node = ui.build:
    box(id, id = id, width = px(area.w), height = px(area.h)):
      fill(withAlpha(ui.theme.accent, 0.16'f32 * reveal), radius)
      OutlineRoundedRect(roundedStroke: withAlpha(ui.theme.accent, reveal),
        cornerRadius: radius, area: insetArea(1, 1, 1, 1),
        roundedThickness: 2)
      if area.w >= 100 and area.h >= 34:
        let ink = withAlpha(ui.theme.text, clamp((reveal - 0.3'f32) / 0.7'f32, 0, 1))
        ui.textPaint("Dock " & zoneName(zone), 15, ink, insetArea(16, 12, 16, 0))
  # The layer key owns the empty hit rect; the painted node retains
  # its own bounds even though pointer events pass through the layer.
  let layer = childId(id.widgetIdLabel, "layer")
  ui.gui.floatLayer(LayerSpec[WidgetId](key: layer, node: node, anchor: anchor,
    point: AttachTopLeft, anchorPoint: AttachTopLeft,
    offsetX: area.x - dock.get.x, offsetY: area.y - dock.get.y,
    z: DialogZ - 1, passThrough: true))

proc floatPane(st: var DockState; ui: var WidgetUi; key: string;
               events: var seq[DockEvent]; paneId: string; radius: float32) =
  var p = st.panes[paneId]
  let floatKey = floatWidgetId(key, paneId)
  let native = ui.externalOverlays.enabled and p.decl.floatMode == DockFloatMode.Native
  let dismiss = if native: ui.externalOverlays.takeOverlayDismissal(floatKey) else: ""
  if dismiss == "close":
    stderr.writeLine("dock: pane " & paneId & " Closed by external window")
    st.closePane(events, paneId)
    return
  if native and (dismiss == "external-error" or
      ui.overlayStatus(floatKey).placement == OverlayPlacement.Failed):
    stderr.writeLine("dock: pane " & paneId & " redocked, external window failed: " &
      ui.overlayStatus(floatKey).detail)
    st.redockPane(events, paneId, p.prevZone, replace = false)
    return
  if native and not p.full:
    ## the user drag-resized the native window: adopt its logical size so
    ## the panel re-lays out at the new size instead of forcing it back
    let reported = ui.overlayStatus(floatKey)
    if reported.width > 0 and reported.height > 0:
      let newW = max(reported.width.float32 - FloatChromeW, MinFloatW)
      let newH = max(reported.height.float32 - FloatChromeW, MinFloatH)
      if newW != p.floatW or newH != p.floatH:
        p.floatW = newW
        p.floatH = newH
        st.panes[paneId] = p
  ## in-app only: corner-grip resize drag (external windows resize natively)
  let gripId = widgetId(key & "/floatgrip/" & paneId)
  if not native:
    ui.noteCursor(gripId, CursorKind.NwseResize)
    if p.floatResizing:
      let cap = ui.capturing(gripId)
      if cap.isSome:
        p.floatW = max(p.floatGrabW + cap.get.x - p.floatGrabX, MinFloatW)
        p.floatH = max(p.floatGrabH + cap.get.y - p.floatGrabY, MinFloatH)
        st.panes[paneId] = p
      else:
        p.floatResizing = false
        st.panes[paneId] = p
    else:
      let press = ui.pressIn(gripId)
      if press.isSome and not ui.pointerUsed:
        ui.pointerUsed = true
        ui.capture(gripId, CursorKind.NwseResize)
        p.floatResizing = true
        p.floatGrabX = press.get.x
        p.floatGrabY = press.get.y
        p.floatGrabW = p.floatW
        p.floatGrabH = p.floatH
        st.panes[paneId] = p
  let handleId = childId(key & "/float/" & paneId, "header")
  var place = ui.dialogs.getOrDefault(floatKey, DialogPlacement())
  if not native:
    ui.windowDragStep(place, handleId)
  let tabBtnId = widgetId(key & "/docktab/" & paneId)
  if ui.clicked(tabBtnId):
    st.menuFor = if st.menuFor == paneId: "" else: paneId
  ui.tooltip(tabBtnId, "Dock into a zone...")
  let trailing = @[
    IconButton(tabBtnId, IconDock, width = px(WindowBarHeight),
      height = px(WindowBarHeight), flat = true)]
  var minHit, fsHit, closeHit = false
  var actions = WindowActions(fullscreenOn: p.full, showMinimize: native,
    showFullscreen: native, showClose: p.decl.closable)
  if native:
    actions.onMinimize = proc() {.closure.} = minHit = true
    actions.onFullscreen = proc() {.closure.} = fsHit = true
  if p.decl.closable:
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
      for zone in AllZones:
        let rowId = widgetId(key & "/menurow/" & paneId & "/" & zoneName(zone))
        if ui.clicked(rowId):
          st.redockPane(events, paneId, zone, replace = false)
          return
        rows.add Button(rowId, zoneName(zone), height = px(32))
      rows.add Label( "Replace pane", size = 13, muted = true, height = 20)
      for zone in AllZones:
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
  if not native:
    let gripBox = ui.build:
      box(gripId, id = gripId, width = px(22), height = px(FloatGripH),
          shrink = 0):
        fill(ui.theme.border, 2, insetArea(8, 9, 2, 1))
        fill(ui.theme.border, 2, insetArea(13, 4, 2, 6))
    let grip = row([gripBox], justify = JustifyEnd)
    children.add grip
  let width = if p.floatW > 0: p.floatW else: DefaultFloatW
  let height = if p.floatH > 0: p.floatH else: DefaultFloatH
  let node = column(children, gap = 4'px, padding = 6'px,
    width = px(if native and p.full: 0'f32 else: width),
    height = px(if native and p.full: 0'f32 else: height))
  ui.panelPaint(panelId, rad)
  var presentation = OverlayPresentation()
  if native:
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
  if not native:
    let vp = ui.viewport()
    let horizontal = max(0'f32, (vp.w + width) / 2 - MinFloatW)
    let top = min(0'f32, (height - vp.h) / 2)
    let bottom = max(0'f32, (vp.h + height) / 2 - WindowBarHeight - FloatChromeW)
    place.dx = clamp(place.dx, -horizontal, horizontal)
    place.dy = clamp(place.dy, top, bottom)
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
  let controlsId = dockControlsId(key)
  var controlsDeps: array[DockZone, tuple[ids: seq[string], active: string, closable: bool]]
  for zone in AllZones:
    let active = st.active.getOrDefault(zone)
    controlsDeps[zone] = (st.order.getOrDefault(zone), active,
                         active in st.panes and st.panes[active].decl.closable)
  # A tab click or splitter drag must reach this input region without
  # forcing the region that builds the other panes and surrounding app.
  discard region(controlsId, onChange(), controlsDeps):
    paneInteractions(ui, st, events, key)
    if st.order.getOrDefault(DockZone.Left).len > 0:
      ui.splitterDrag(st, key, DockZone.Left, horizontal = true, dir = 1)
    if st.order.getOrDefault(DockZone.Right).len > 0:
      ui.splitterDrag(st, key, DockZone.Right, horizontal = true, dir = -1)
    if st.order.getOrDefault(DockZone.Top).len > 0:
      ui.splitterDrag(st, key, DockZone.Top, horizontal = false, dir = 1)
    if st.order.getOrDefault(DockZone.Bottom).len > 0:
      ui.splitterDrag(st, key, DockZone.Bottom, horizontal = false, dir = -1)
    box(controlsId, id = controlsId)
  let hasLeft = st.order.getOrDefault(DockZone.Left, @[]).len > 0
  let hasRight = st.order.getOrDefault(DockZone.Right, @[]).len > 0
  let hasTop = st.order.getOrDefault(DockZone.Top, @[]).len > 0
  let hasBottom = st.order.getOrDefault(DockZone.Bottom, @[]).len > 0
  let hasCenter = st.order.getOrDefault(DockZone.Center, @[]).len > 0
  st.ensureActive()
  let eff = effectiveZoneSizes(st, ui.viewport(), hasLeft, hasRight,
    hasTop, hasBottom)
  ## one balanced spacing: splitters carry max(SplitterSize, gap)
  ## on both axes; container gaps stay 0 so nothing double-counts
  let vp = ui.viewport()
  let gapW = max(SplitterSize, lengthPx(gap, vp.w))
  let gapH = max(SplitterSize, lengthPx(gap, vp.h))
  var cols: seq[WidgetNode] = @[]
  ## with the center hidden there is no grow child to absorb the
  ## leftover space, so side zones grow to fill and balance it
  let fillZones = not hasCenter
  ## top/bottom fill only when the mid row is completely empty:
  ## otherwise the mid row's own grow absorbs vertical leftover
  ## and top/bottom keep their declared heights
  let fillTB = not hasLeft and not hasRight and not hasCenter
  let centerBarW = vp.w - (if hasLeft: eff.left + gapW else: 0'f32) -
    (if hasRight: eff.right + gapW else: 0'f32)
  # Spring the overlay independently from the full-size drop bounds.
  # An empty target can retract even after the pointer has left it.
  let previewActive = st.tabDragArmed and st.tabDropOk and
    st.tabDropPreview.w > 0 and st.tabDropPreview.h > 0
  if previewActive:
    st.dropPreviewAreas[st.tabDropZone] = st.tabDropPreview
  for zone in AllZones:
    let opening = previewActive and zone == st.tabDropZone
    let reveal = ui.animateDock(key, dragPreviewKey(key, zone),
      if opening: 1'f32 else: 0'f32, spring(220, 26, epsilon = 0.003'f32),
      parent = dockAreaId(key))
    if reveal > 0.005'f32 and st.order.getOrDefault(zone).len == 0:
      ui.showDockDropPreview(key, zone, radius, st.dropPreviewAreas[zone],
        clamp(reveal, 0'f32, 1'f32))
  var squeezing = false
  ## zone visibility: 1 while occupied, damps to 0 when the last
  ## pane leaves — the zone collapses as a ghost panel instead of
  ## vanishing, neighbours squeezing in as it goes
  var zoneVis: array[DockZone, float32]
  for zone in AllZones:
    let occupied = st.order.getOrDefault(zone, @[]).len > 0
    let v = ui.animateDock(key, zoneVisKey(key, zone),
      if occupied: 1'f32 else: 0'f32, damp(18), parent = WidgetId())
    zoneVis[zone] = v
    if v > 0.02'f32 and v < 0.98'f32: squeezing = true
  if hasCenter:
    let cb = ui.gui.widgetBounds(
      widgetId(key & "/panel/" & st.active.getOrDefault(DockZone.Center, "")))
    if cb.isSome: st.lastCenterW = cb.get.w
  if hasTop:
    cols.add st.zoneNode(ui, key, DockZone.Top, radius, eff.top,
      fill = fillTB, barW = vp.w, squeeze = squeezing)
    cols.add ui.splitterNode(key, DockZone.Top, horizontal = false,
      dragging = st.dragActive and st.dragZone == DockZone.Top, size = gapH)
  elif zoneVis[DockZone.Top] > 0.02'f32:
    cols.add ui.zoneGhostNode(key, DockZone.Top, radius, eff.top * zoneVis[DockZone.Top])
    cols.add ui.splitterNode(key, DockZone.Top, horizontal = false,
      dragging = false, size = gapH)
  var mid: seq[WidgetNode] = @[]
  if hasLeft:
    mid.add st.zoneNode(ui, key, DockZone.Left, radius, eff.left,
      fill = fillZones, barW = eff.left, squeeze = squeezing)
    mid.add ui.splitterNode(key, DockZone.Left, horizontal = true,
      dragging = st.dragActive and st.dragZone == DockZone.Left, size = gapW)
  elif zoneVis[DockZone.Left] > 0.02'f32:
    mid.add ui.zoneGhostNode(key, DockZone.Left, radius, eff.left * zoneVis[DockZone.Left])
    mid.add ui.splitterNode(key, DockZone.Left, horizontal = true,
      dragging = false, size = gapW)
  if hasCenter:
    mid.add st.zoneNode(ui, key, DockZone.Center, radius, 0'f32, barW = centerBarW)
  elif zoneVis[DockZone.Center] > 0.02'f32:
    let gw = (if st.lastCenterW > 0: st.lastCenterW else: centerBarW) *
      zoneVis[DockZone.Center]
    mid.add ui.zoneGhostNode(key, DockZone.Center, radius, gw)
  else:
    ## empty center stays hidden (1px strip)
    mid.add ui.centerPlaceholder(key)
  if hasRight:
    mid.add ui.splitterNode(key, DockZone.Right, horizontal = true,
      dragging = st.dragActive and st.dragZone == DockZone.Right, size = gapW)
    mid.add st.zoneNode(ui, key, DockZone.Right, radius, eff.right,
      fill = fillZones, barW = eff.right, squeeze = squeezing)
  elif zoneVis[DockZone.Right] > 0.02'f32:
    mid.add ui.splitterNode(key, DockZone.Right, horizontal = true,
      dragging = false, size = gapW)
    mid.add ui.zoneGhostNode(key, DockZone.Right, radius,
      eff.right * zoneVis[DockZone.Right])
  cols.add row(mid, gap = 0'px).withSizing(grow = 1,
    limits = SizeLimits(min: px(0)))
  if hasBottom:
    cols.add ui.splitterNode(key, DockZone.Bottom, horizontal = false,
      dragging = st.dragActive and st.dragZone == DockZone.Bottom, size = gapH)
    cols.add st.zoneNode(ui, key, DockZone.Bottom, radius, eff.bottom,
      fill = fillTB, barW = vp.w, squeeze = squeezing)
  elif zoneVis[DockZone.Bottom] > 0.02'f32:
    cols.add ui.splitterNode(key, DockZone.Bottom, horizontal = false,
      dragging = false, size = gapH)
    cols.add ui.zoneGhostNode(key, DockZone.Bottom, radius,
      eff.bottom * zoneVis[DockZone.Bottom])
  let root = region(dockAreaId(key), onChange(), cols):
    column(cols, gap = 0'px).withSizing(grow = 1,
      limits = SizeLimits(min: px(0)))
  var floating: seq[string] = @[]
  for paneId, p in st.panes:
    if p.float and paneId notin st.closed:
      floating.add paneId
  for paneId in floating:
    let pane = st.panes[paneId]
    let owner = childId(key, "float-controls/" & paneId)
    let floatKey = floatWidgetId(key, paneId)
    let status = ui.overlayStatus(floatKey)
    let external = ui.externalOverlays.entries.getOrDefault(floatKey)
    let deps = (pane.gen, pane.full, pane.decl.title, pane.decl.floatMode,
                pane.decl.radius, pane.decl.closable, radius,
                pane.floatW, pane.floatH, st.menuFor == paneId,
                ui.externalOverlays.enabled, status.placement,
                status.width, status.height, status.monitor,
                if external != nil: external.dismissed else: "")
    discard region(owner, onChange(), deps):
      st.floatPane(ui, key, events, paneId, radius)
      let anchor = floatKey.panelIdOf
      box(anchor, id = anchor)
  for paneId in st.pendingInvalidate:
    ui.invalidate(widgetId(key & "/panel/" & paneId))
  st.pendingInvalidate.setLen(0)
  if events.len > 0: ui.dockChanged()
  ui.docks[dockId] = st
  (node: root, events: events)

proc DockView*(ui: var WidgetUi; key: string; panes: openArray[DockPaneDecl];
                gap = DockGap; radius = DockRadius): WidgetNode =
  ## dock layout from pane declarations; see module doc. Panes are
  ## usually declared with the Dock macro. Emits DockPaneClosed /
  ## DockPaneUndocked / DockPaneDocked as the user rearranges panes.
  let rendered = renderDock(ui, key, panes, gap, radius)
  for ev in rendered.events:
    case ev:
    of Closed: emit DockPaneClosed(id: ev.pane)
    of Undocked: emit DockPaneUndocked(id: ev.pane)
    of Docked(zone): emit DockPaneDocked(id: ev.pane, zone: zone)
  rendered.node

proc dockSnapshot*(ui: var WidgetUi; key: string): DockState =
  ## current dock state (placement, sizes, Closed set) for hosts/tests
  ui.docks.getOrDefault(widgetId(key), DockState())

proc openDockPane*(ui: var WidgetUi; key, paneId: string) =
  ## reopen one Closed pane into its declared zone (as active tab)
  let dockId = widgetId(key)
  if dockId notin ui.docks: return
  var st = ui.docks[dockId]
  if paneId notin st.panes: return
  for i, cid in st.closed:
    if cid == paneId: st.closed.delete(i)
  var p = st.panes[paneId]
  p.float = false
  inc p.gen
  st.panes[paneId] = p
  st.queuePanelInvalidate(paneId)
  st.appendToOrder(paneId, p.decl.zone)
  st.active[p.decl.zone] = paneId
  ui.docks[dockId] = st
  ui.dockChanged()

proc undockDockPane*(ui: var WidgetUi; key, paneId: string) =
  ## Show a pane using its declared floating presentation.
  let dockId = widgetId(key)
  if dockId notin ui.docks: return
  var st = ui.docks[dockId]
  if paneId notin st.panes or st.panes[paneId].float: return
  for i, id in st.closed:
    if id == paneId:
      st.closed.delete(i)
      break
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


## --- saved layouts, presets, and the View menu ----------------------------

type
  DockPaneLayout* = object
    id*: string
    zone*: string ## effective zone name; a floating pane's return zone
    float*: bool
    full*: bool
    floatW*, floatH*: float64
    closed*: bool

  DockZoneLayout* = object
    zone*: string
    panes*: seq[string]
    active*: string

  DockLayout* = object
    ## serializable (NIF via ellipse/serialization) snapshot of one dock:
    ## zone sizes, per-pane placement, tab order and active panes
    name*: string
    leftW*, rightW*, topH*, bottomH*: float64
    panes*: seq[DockPaneLayout]
    zones*: seq[DockZoneLayout]

  DockPreset* = enum
    Default, Focus, Sides, Floating

const DockLayoutSection = "dockLayout"
const DockLayoutVersion = 1

proc parseZone(name: string): DockZone =
  case name
  of "left": Left
  of "top": Top
  of "right": Right
  of "bottom": Bottom
  else: DockZone.Center

proc paneLayout(st: DockState; paneId: string): DockPaneLayout =
  let p = st.panes[paneId]
  let zone = if p.float: p.prevZone else: p.decl.zone
  DockPaneLayout(id: paneId, zone: zoneName(zone), float: p.float,
    full: p.full, floatW: p.floatW.float64, floatH: p.floatH.float64,
    closed: paneId in st.closed)

proc captureDockLayout*(ui: var WidgetUi; key: string; name = ""): DockLayout =
  ## snapshot the dock's current placement as a serializable layout
  let st = ui.dockSnapshot(key)
  result = DockLayout(name: name, leftW: st.leftW.float64,
    rightW: st.rightW.float64, topH: st.topH.float64,
    bottomH: st.bottomH.float64)
  for paneId in st.declOrder:
    if paneId in st.panes:
      result.panes.add st.paneLayout(paneId)
  for zone in AllZones:
    let ids = st.order.getOrDefault(zone, @[])
    let active = st.active.getOrDefault(zone, "")
    if ids.len > 0 or active.len > 0:
      result.zones.add DockZoneLayout(zone: zoneName(zone), panes: ids,
        active: active)

proc rebuildZoneOrder(layout: var DockLayout) =
  ## drop zone order/active, rebuild from pane flags in pane order
  ## (declaration order in captures, so the first docked pane per
  ## zone becomes active)
  layout.zones.setLen(0)
  for p in layout.panes:
    if p.closed or p.float: continue
    var entry = -1
    for i, z in layout.zones:
      if z.zone == p.zone: entry = i; break
    if entry < 0:
      layout.zones.add DockZoneLayout(zone: p.zone)
      entry = layout.zones.len - 1
    layout.zones[entry].panes.add p.id
    if layout.zones[entry].active.len == 0:
      layout.zones[entry].active = p.id

proc applyDockLayout*(ui: var WidgetUi; key: string; layout: DockLayout) =
  ## restore a captured layout: zone sizes, pane placement (floating
  ## panes float again, Closed panes stay Closed), tab order and actives.
  ## Panes missing from the layout return to their declared defaults.
  let dockId = widgetId(key)
  if dockId notin ui.docks: return
  var st = ui.docks[dockId]
  st.leftW = saneZoneSize(layout.leftW.float32, DefaultZoneSizes[DockZone.Left])
  st.rightW = saneZoneSize(layout.rightW.float32, DefaultZoneSizes[DockZone.Right])
  st.topH = saneZoneSize(layout.topH.float32, DefaultZoneSizes[DockZone.Top])
  st.bottomH = saneZoneSize(layout.bottomH.float32, DefaultZoneSizes[DockZone.Bottom])
  st.closed.setLen(0)
  st.order = initTable[DockZone, seq[string]]()
  st.active = initTable[DockZone, string]()
  st.menuFor = ""
  for paneId in st.declOrder:
    if paneId notin st.panes: continue
    var p = st.panes[paneId]
    p.float = false
    p.full = false
    p.decl.zone = p.initialZone
    if p.decl.initiallyClosed:
      st.closed.add paneId
    inc p.gen
    st.panes[paneId] = p
    st.queuePanelInvalidate(paneId)
  for pl in layout.panes:
    if pl.id notin st.panes: continue
    var p = st.panes[pl.id]
    p.decl.zone = parseZone(pl.zone)
    p.prevZone = parseZone(pl.zone)
    p.float = pl.float and not pl.closed
    p.full = pl.full and p.float
    if pl.floatW > 0: p.floatW = pl.floatW.float32
    if pl.floatH > 0: p.floatH = pl.floatH.float32
    st.panes[pl.id] = p
    if pl.closed and pl.id notin st.closed:
      st.closed.add pl.id
    elif not pl.closed:
      for i, id in st.closed:
        if id == pl.id:
          st.closed.delete(i)
          break
  for zl in layout.zones:
    let zone = parseZone(zl.zone)
    for paneId in zl.panes:
      if paneId notin st.panes: continue
      let p = st.panes[paneId]
      if p.float or paneId in st.closed: continue
      if p.decl.zone != zone:
        var pp = p
        pp.decl.zone = zone
        st.panes[paneId] = pp
      st.appendToOrder(paneId, zone)
    if zl.active.len > 0 and zl.active in st.panes and
        zl.active in st.order.getOrDefault(zone, @[]):
      st.active[zone] = zl.active
  for paneId in st.declOrder:
    if paneId notin st.panes: continue
    let p = st.panes[paneId]
    if p.float or paneId in st.closed: continue
    var placed = false
    for ids in st.order.values:
      if paneId in ids: placed = true; break
    if not placed:
      st.appendToOrder(paneId, p.decl.zone)
  st.ensureSizes()
  st.ensureActive()
  ui.docks[dockId] = st
  ui.dockChanged()

proc dockPresetLayout*(ui: var WidgetUi; key: string; preset: DockPreset): DockLayout =
  ## the layout a preset would apply to this dock, without applying it:
  ## DockPreset.Default restores the original zones and sizes, DockPreset.Focus closes
  ## every non-center pane, DockPreset.Sides closes top/bottom, DockPreset.Floating
  ## floats every non-center pane
  result = captureDockLayout(ui, key, $preset)
  let dock = ui.dockSnapshot(key)
  if preset == DockPreset.Default:
    result.leftW = dock.initialSizes[DockZone.Left]
    result.rightW = dock.initialSizes[DockZone.Right]
    result.topH = dock.initialSizes[DockZone.Top]
    result.bottomH = dock.initialSizes[DockZone.Bottom]
  for i in 0 ..< result.panes.len:
    let zone = parseZone(result.panes[i].zone)
    result.panes[i].full = false
    case preset
    of Default:
      result.panes[i].zone = zoneName(dock.panes[result.panes[i].id].initialZone)
      result.panes[i].closed = dock.panes[result.panes[i].id].decl.initiallyClosed
      result.panes[i].float = false
    of Focus:
      result.panes[i].closed = zone != DockZone.Center
      result.panes[i].float = false
    of Sides:
      result.panes[i].closed = zone in {DockZone.Top, DockZone.Bottom}
      result.panes[i].float = false
    of Floating:
      result.panes[i].closed = false
      result.panes[i].float = zone != DockZone.Center
  result.rebuildZoneOrder()

proc applyDockPreset*(ui: var WidgetUi; key: string; preset: DockPreset) =
  ## apply one of the dockPresetLayout presets to the dock
  ui.applyDockLayout(key, ui.dockPresetLayout(key, preset))

proc resetDock*(ui: var WidgetUi; key: string) =
  ui.applyDockPreset(key, DockPreset.Default)

proc dockLayoutPath(dir: string; name: string): string {.raises: [SerializationError].} =
  dir / (encodeSegment(name) & ".nif")

proc saveDockLayoutTo*(ui: var WidgetUi; key: string; dir: string;
                       name: string): bool =
  ## save the dock's current layout as <dir>/<name>.nif: serialization
  ## framework bundle, NIF format, section "dockLayout" v1 written
  ## atomically. False on any encode/name/IO failure
  try:
    ensureDirectory(dir)
    var bundle = SerializedBundle.init(Nif)
    discard registerSchema[DockLayout](bundle.schemas(), DockLayoutSection,
      DockLayoutVersion)
    bundle.add(DockLayoutSection, captureDockLayout(ui, key, name))
    writeFileAtomic(dockLayoutPath(dir, name),
      bundle.sectionPayload(DockLayoutSection))
    true
  except SerializationError:
    false

proc loadDockLayoutFrom*(ui: var WidgetUi; key: string; dir: string;
                         name: string): bool =
  ## restore a layout saved by saveDockLayoutTo; false when the file is
  ## missing, corrupt, or from an unsupported schema version
  try:
    let path = dockLayoutPath(dir, name)
    if not fileExists(path): return false
    var bundle = SerializedBundle.init(Nif)
    discard registerSchema[DockLayout](bundle.schemas(), DockLayoutSection,
      DockLayoutVersion)
    bundle.storeSectionPayload(DockLayoutSection,
      readWrapped(path, "Failed to read dock layout"))
    applyDockLayout(ui, key, bundle.get(DockLayoutSection, DockLayout))
    true
  except SerializationError:
    false

proc listDockLayoutNames*(dir: string): seq[string] =
  ## names of layouts saved in dir (see saveDockLayoutTo), sorted
  if not dirExists(dir): return @[]
  try:
    for kind, path in walkDir(dir):
      if kind notin {pcFile, pcLinkToFile}: continue
      let fileName = extractFileName(path)
      if not fileName.endsWith(".nif"): continue
      try:
        result.add decodeSegment(fileName[0 ..< fileName.len - 4])
      except SerializationError:
        continue
  except CatchableError:
    discard
  sort(result)

proc deleteDockLayout*(dir: string; name: string): bool =
  ## delete a saved layout file; false when missing or undeletable
  try:
    let path = dockLayoutPath(dir, name)
    if not fileExists(path): return false
    removeFile(path)
    true
  except CatchableError:
    false

proc restoreDockPane*(ui: var WidgetUi; key: string; paneId: string): bool =
  ## return one pane to the dock: a floating pane redocks as a tab in
  ## the zone it floated from, a Closed pane reopens in its declared
  ## zone. False when the pane is unknown or already docked
  let dockId = widgetId(key)
  if dockId notin ui.docks: return false
  var st = ui.docks[dockId]
  if paneId notin st.panes: return false
  let p = st.panes[paneId]
  if not p.float and paneId notin st.closed: return false
  var events: seq[DockEvent] = @[]
  if p.float:
    st.redockPane(events, paneId, p.prevZone, replace = false)
  else:
    for i, cid in st.closed:
      if cid == paneId: st.closed.delete(i); break
    var pp = st.panes[paneId]
    inc pp.gen
    st.panes[paneId] = pp
    st.queuePanelInvalidate(paneId)
    st.appendToOrder(paneId, p.decl.zone)
    st.active[p.decl.zone] = paneId
  ui.docks[dockId] = st
  ui.dockChanged()
  true

proc notDockedPanes*(ui: var WidgetUi; key: string): seq[DockPaneLayout] =
  ## panes currently not in the dock - floating (undocked) or Closed -
  ## in declaration order; restore each with restoreDockPane
  let st = ui.dockSnapshot(key)
  for paneId in st.declOrder:
    if paneId notin st.panes: continue
    let p = st.panes[paneId]
    if (p.float and paneId notin st.closed) or paneId in st.closed:
      result.add st.paneLayout(paneId)

proc DockViewMenu*(ui: var WidgetUi; key: string; dockKey: string;
                   layoutsDir = "layouts"; height = 36'px;
                   icon = IconGlyph(Rune(0)), trigger = MenuTrigger.Button): WidgetNode =
  ## "View" menu for the dock named dockKey: layout presets, a
  ## Not-docked submenu restoring floating/Closed panes, layout reset,
  ## and save/load/delete of named layouts in layoutsDir (NIF files
  ## via the serialization framework). Emits DockPresetApplied,
  ## DockLayoutSaved, DockLayoutLoaded and DockPaneDocked (restore).
  let dockId = widgetId(dockKey)
  if dockId notin ui.docks:
    ui.docks[dockId] = DockState()
  let triggerId = widgetId(key)
  let snap = ui.dockSnapshot(dockKey)
  var restoreItems: seq[MenuItem] = @[]
  for paneId in snap.declOrder:
    if paneId notin snap.panes: continue
    let p = snap.panes[paneId]
    if p.float and paneId notin snap.closed:
      restoreItems.add menuItem(p.decl.title & " (floating)",
        id = "restore:" & paneId,
        tip = "Bring " & p.decl.title & " back into the dock")
    elif paneId in snap.closed:
      restoreItems.add menuItem(p.decl.title & " (Closed)",
        id = "restore:" & paneId,
        tip = "Reopen " & p.decl.title & " in its dock zone")
  if restoreItems.len == 0:
    restoreItems.add menuItem("All panes docked", enabled = false,
      tip = "No pane is floating or Closed")
  var loadItems: seq[MenuItem] = @[]
  var deleteItems: seq[MenuItem] = @[]
  for name in listDockLayoutNames(layoutsDir):
    loadItems.add menuItem(name, id = "load:" & name,
      tip = "Load layout " & name)
    deleteItems.add menuItem(name, id = "delete:" & name,
      tip = "Delete saved layout " & name)
  if loadItems.len == 0:
    loadItems.add menuItem("No saved layouts", enabled = false,
      tip = "No layouts saved in " & layoutsDir & " yet")
    deleteItems.add menuItem("No saved layouts", enabled = false,
      tip = "No layouts saved in " & layoutsDir & " yet")
  var items = @[
    subMenu("Presets", [
      menuItem("Default", id = "preset:default",
        tip = "Return every pane to its starting zone and size"),
      menuItem("Focus center", id = "preset:focus",
        tip = "Close every side pane, leaving only the center pane"),
      menuItem("Side panels", id = "preset:sides",
        tip = "Close the top and bottom panes, keep the side panes"),
      menuItem("Floating panels", id = "preset:floating",
        tip = "Undock every side pane into its own window")]),
    menuSeparator(),
    subMenu("Not docked", restoreItems),
    menuSeparator(),
    menuItem("Reset layout", id = "reset",
      tip = "Restore the starting zones and sizes"),
    menuSeparator(),
    menuItem("Save layout\u2026", id = "save",
      tip = "Save the current pane arrangement under a name"),
    subMenu("Load layout", loadItems),
    subMenu("Delete layout", deleteItems)]
  items[0].tip = "Dock layout presets"
  items[2].tip = "Floating or Closed panes"
  items[7].tip = "Load a saved pane arrangement"
  items[8].tip = "Delete a saved pane arrangement"
  var picked = ""
  var menu: WidgetNode
  handleEvents:
    event MenuPicked(e):
      picked = e.label
    menu = MenuTree(key, "View", items, height = height, icon = icon,
                      trigger = trigger)
  if picked.len > 0:
    if picked == "reset":
      resetDock(ui, dockKey)
    elif picked.startsWith("preset:"):
      let presetName = picked[7 ..^ 1]
      let preset = case presetName
        of "focus": Focus
        of "sides": Sides
        of "floating": Floating
        else: DockPreset.Default
      applyDockPreset(ui, dockKey, preset)
      emit DockPresetApplied(preset: presetName)
    elif picked.startsWith("restore:"):
      let paneId = picked[8 ..^ 1]
      if restoreDockPane(ui, dockKey, paneId):
        let after = ui.dockSnapshot(dockKey)
        if paneId in after.panes:
          emit DockPaneDocked(id: paneId, zone: after.panes[paneId].decl.zone)
    elif picked == "save":
      ui.docks[dockId].viewSaveOpen = true
      ui.docks[dockId].viewSaveFresh = true
      ui.docks[dockId].viewSaveError = ""
      ui.dockChanged()
    elif picked.startsWith("load:"):
      let name = picked[5 ..^ 1]
      if loadDockLayoutFrom(ui, dockKey, layoutsDir, name):
        emit DockLayoutLoaded(name: name)
    elif picked.startsWith("delete:"):
      discard deleteDockLayout(layoutsDir, picked[7 ..^ 1])
  ## save-name popover, anchored under the View trigger
  let popId = widgetId(key & "/save-pop")
  if ui.docks[dockId].viewSaveOpen:
    if ui.docks[dockId].viewSaveFresh:
      ui.docks[dockId].viewSaveFresh = false
    elif ui.pressedOutside(popId, triggerId):
      ui.docks[dockId].viewSaveOpen = false
      ui.dockChanged()
  if ui.docks[dockId].viewSaveOpen:
    let saveBtnId = widgetId(key & "/save-btn")
    let cancelBtnId = widgetId(key & "/cancel-btn")
    if ui.clicked(saveBtnId):
      let name = $ui.docks[dockId].viewSaveText
      if saveDockLayoutTo(ui, dockKey, layoutsDir, name.strip):
        ui.docks[dockId].viewSaveOpen = false
        ui.docks[dockId].viewSaveError = ""
        ui.dockChanged()
        emit DockLayoutSaved(name: name.strip)
      else:
        ui.docks[dockId].viewSaveError =
          if name.strip.len == 0: "Enter a layout name."
          else: "Could not save layout '" & name.strip & "'."
        ui.dockChanged()
    elif ui.clicked(cancelBtnId):
      ui.docks[dockId].viewSaveOpen = false
      ui.dockChanged()
  if ui.docks[dockId].viewSaveOpen:
    let nameField = ui.docks[dockId].viewSaveText.bound(text):
      TextField(widgetId(key & "/save-name"), text, "Layout name", width = 220)
    var rows = @[
      Label( "Save layout as", size = 13, muted = true, height = 20),
      nameField,
      row([Button(widgetId(key & "/save-btn"), "Save", height = px(32)),
           Button(widgetId(key & "/cancel-btn"), "Cancel", height = px(32))],
          gap = 4'px)]
    let err = ui.docks[dockId].viewSaveError
    if err.len > 0:
      rows.add Label(err, size = 13, muted = true, height = 20)
    ui.popover(popId, triggerId, column(rows, gap = 6'px, padding = 8'px),
      point = AttachTopLeft, anchorPoint = AttachBottomLeft, offsetY = 4)
  menu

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
  const ZoneIdents = ["left", "right", "top", "bottom", "center"]
  let zoneKinds = [newTree(nnkDotExpr, bindSym("DockZone"), ident("Left")),
    newTree(nnkDotExpr, bindSym("DockZone"), ident("Right")),
    newTree(nnkDotExpr, bindSym("DockZone"), ident("Top")),
    newTree(nnkDotExpr, bindSym("DockZone"), ident("Bottom")),
    newTree(nnkDotExpr, bindSym("DockZone"), ident("Center"))]
  for stmt in blockArg:
    if stmt.kind == nnkCommentStmt:
      continue
    if stmt.kind notin {nnkCall, nnkCommand} or stmt[0].kind != nnkIdent or
        $stmt[0] notin ZoneIdents:
      error("Dock block holds pane lines: left/right/top/bottom/center " &
        "\"id\", \"Title\"[, size][, radius = ...]: body", stmt)
    var zoneNode = newTree(nnkDotExpr, bindSym("DockZone"), ident("Center"))
    for i, name in ZoneIdents:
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
    var floatModeValue: NimNode = nil
    var initiallyClosedValue: NimNode = nil
    for i in 3 ..< stmt.len - 1:
      let arg = stmt[i]
      if arg.kind in {nnkExprColonExpr, nnkExprEqExpr} and arg[0].kind == nnkIdent:
        case $arg[0]
        of "radius": radiusValue = arg[1]
        of "closable": closableValue = arg[1]
        of "floatMode": floatModeValue = arg[1]
        of "initiallyClosed": initiallyClosedValue = arg[1]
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
    let floatModePart = if floatModeValue != nil: floatModeValue
                        else: newDotExpr(bindSym("DockFloatMode"), ident("Native"))
    let initiallyClosedPart = if initiallyClosedValue != nil: initiallyClosedValue
                              else: newLit(false)
    build.add quote do:
      `declsVar`.add DockPaneDecl(id: `idArg`, title: `titleArg`,
        zone: `zoneNode`, size: `sizeArg`, radius: `radiusPart`,
        closable: `closablePart`, floatMode: `floatModePart`,
        initiallyClosed: `initiallyClosedPart`,
        body: proc(): WidgetNode =
          `procBody`)
  let gapPart = if gapArg != nil: gapArg else: bindSym"DockGap"
  let radiusPart = if radiusArg != nil: radiusArg else: bindSym"DockRadius"
  build.add quote do:
    DockView(`uiArg`, `keyArg`, `declsVar`, gap = `gapPart`,
      radius = `radiusPart`)
  result.add newTree(nnkBlockStmt, newEmptyNode(), build)
