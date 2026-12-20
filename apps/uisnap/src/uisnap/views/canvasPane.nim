## canvas pane: the dumb-client view of the edited project app.
## Clicks emit CanvasClickedAt (canvas-relative); the controller
## forwards them to the bridge session as ecSelectAt.

import ellipse/ui/widgets
import ellipse/streaming/remoteView
from ellipse/streaming/client import viewportMatches
import ../model/types
import ../controller/runtime

widget CanvasPane(m: var EditorModel, st: var EditorUiState,
                  rt: HotloadRuntime, artist: Artist2D) -> WidgetNode {.Region.}:
  emits CanvasClickedAt(x: float32, y: float32)
  watches m.version, m.selectedPath
  let canvasId = widgetId(canvasKey)
  let previousBounds = widgetBounds(canvasId)
  let canvasScale = currentUi().gui.runtime.canvasScale
  let ready = rt.session != nil and previousBounds.isSome and
    rt.session.viewportMatches(vec2(previousBounds.get.w, previousBounds.get.h),
      if canvasScale > 0: canvasScale else: 1'f32)
  let suppressSelect = st.dragJustEnded
  st.dragJustEnded = false
  if ready and not suppressSelect and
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
            emit CanvasClickedAt(x: at.x - bounds.get.x,
                                 y: at.y - bounds.get.y)
  else:
    st.canvasPressActive = false
  var node: WidgetNode
  if rt.session != nil and rt.socketPath.len > 0:
    node = DumbClient(currentUi(), canvasKey, rt.socketPath,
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
  node
