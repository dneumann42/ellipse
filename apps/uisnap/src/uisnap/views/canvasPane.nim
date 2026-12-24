## canvas pane: the dumb-client view of the edited project app.
## Clicks emit CanvasClickedAt (canvas-relative); the controller
## forwards them to the bridge session as EditorCmdKind.SelectAt.

import std/[hashes, math, monotimes]
import bumpy
import ellipse/ui/widgets
import ellipse/streaming/remoteView
from ellipse/streaming/client import viewportMatches
import ../model/types
import ../controller/runtime
import ./optimistic

proc paintOptIndicator(ui: var WidgetUi; canvasId: WidgetId;
                       rt: HotloadRuntime) =
  ## corner pie-chart: pending-build completion while the real
  ## preview app rebuilds; determinate sweep once a duration
  ## estimate exists, rotating wedge on the first build
  let now = getMonoTime().ticks
  let frac = optProgress(rt, now)
  let spinning = rt.optStage == Building and rt.lastBuildMs == 0
  let sweepKey = if spinning: int((now div 100_000_000) mod 36)
    else: int(frac * 36'f32)
  let ink = ui.theme.accent
  let track = ui.theme.field
  let panel = ui.theme.panel
  let stage = rt.optStage
  let cmd = CustomDraw(signature: hash((stage, sweepKey)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect;
                options: DrawOptions) =
      let c = vec2(bounds.x + bounds.w - 20, bounds.y + 20)
      artist.fillCircle(circle(c, 11'f32), track)
      if spinning:
        let a0 = float32(now mod 1_000_000_000'i64) / 1_000_000_000'f32 *
          float32(TAU)
        artist.fillArc(circle(c, 11'f32), a0, 1.2'f32, ink)
      elif frac > 0:
        artist.fillArc(circle(c, 11'f32), -float32(PI) / 2,
          frac * float32(TAU), ink)
      artist.fillCircle(circle(c, 3.5'f32), panel))
  ui.gui.paint(canvasId, cmd)

widget CanvasPane(m: var EditorModel, st: var EditorUiState,
                  rt: var HotloadRuntime, artist: Artist2D) -> WidgetNode {.Region.}:
  emits CanvasClickedAt(x: float32, y: float32)
  watches m.version, m.selectedPath, rt.stageRev, st.playPreview
  let canvasId = widgetId(CanvasKey)
  let previousBounds = widgetBounds(canvasId)
  let canvasScale = currentUi().gui.runtime.canvasScale
  let ready = previousBounds.isSome and (rt.optimistic or
    (rt.session != nil and
     rt.session.viewportMatches(vec2(previousBounds.get.w, previousBounds.get.h),
       if canvasScale > 0: canvasScale else: 1'f32)))
  let suppressSelect = st.dragJustEnded
  st.dragJustEnded = false
  if ready and not st.playPreview.value and not suppressSelect and
      not st.drag.active:
    let press = pressIn(canvasId)
    if press.isSome and not pointerUsed and over(canvasId, press.get):
      pointerUsed = true
      st.canvasPressActive = true
      st.canvasPressX = press.get.x
      st.canvasPressY = press.get.y
    elif st.canvasPressActive:
      let rel = input.pointerReleased()
      if rel.isSome or not input.held:
        st.canvasPressActive = false
        let bounds = widgetBounds(canvasId)
        if bounds.isSome:
          let at = if rel.isSome: rel.get else: input.pointer
          let moved = abs(at.x - st.canvasPressX) +
            abs(at.y - st.canvasPressY)
          if moved < 8.0'f32:
            if rt.optimistic:
              ## local tree: resolve against local bounds, the
              ## server map is stale until the real frame lands
              discard optimisticSelectAt(m, st, at)
            else:
              emit CanvasClickedAt(x: at.x - bounds.get.x,
                                   y: at.y - bounds.get.y)
  else:
    st.canvasPressActive = false
  var node: WidgetNode
  if rt.optimistic and not st.playPreview.value:
    node = optimisticNode(m, rt, canvasId)
    if st.drag.active:
      currentUi().gui.paint(canvasId, outline(theme.accent))
    ## mirror the server editorPreview chrome (serverPlugin buildUi):
    ## accent outline on the selected widget, muted outlines on
    ## mapped widgets under the pointer
    let selPath = m.selectedPath.value
    if selPath.len > 0:
      for e in canvasMapEntries(m):
        if e.path == selPath and e.widgetId.len > 0:
          currentUi().gui.paint(widgetId(e.widgetId), outline(theme.accent))
          break
    if not st.drag.active and previousBounds.isSome:
      let pt = input.pointer
      if previousBounds.get.contains(pt):
        for e in canvasMapEntries(m):
          if e.widgetId.len == 0:
            continue
          let b = currentUi().gui.widgetBounds(widgetId(e.widgetId))
          if b.isSome and b.get.contains(pt):
            currentUi().gui.paint(widgetId(e.widgetId), outline(theme.muted))
  elif rt.session != nil and rt.socketPath.len > 0:
    node = DumbClient(currentUi(), CanvasKey, rt.socketPath,
      limits = SizeLimits(min: px(0)), artist = artist)
    if st.drag.active:
      currentUi().gui.paint(canvasId, outline(theme.accent))
  else:
    let message = if rt.supervisor != nil: rt.supervisor.statusText()
                  elif m.projectEntry.len > 0: "Preview unavailable"
                  else: "No project open"
    node = currentUi().gui.build:
      box(canvasId, id = canvasId, width = containerFraction(1),
          height = containerFraction(1)):
        textPaint(message, 14, theme.muted)
  if rt.pendingBuild or rt.optStage != Idle:
    paintOptIndicator(currentUi(), canvasId, rt)
  node
