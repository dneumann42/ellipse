## problems pane: status line, parse errors, build output, and
## floated-pane overlay status. Scrollable; output capped by lines,
## not by collapsing the pane.

import std/strutils
import ellipse/ui/widgets
import ../model/types
import ../controller/runtime

widget ProblemsPane(m: var EditorModel, rt: HotloadRuntime) -> WidgetNode {.Region.}:
  watches m.version
  var nodes: seq[WidgetNode]
  nodes.add Label(m.status, size = 13, height = 22)
  for err in m.errors:
    nodes.add Label(err, size = 12, muted = true, height = 18)
  if rt.supervisor != nil:
    nodes.add Label(rt.supervisor.statusText(), size = 13, height = 20)
    let text = if rt.supervisor.liveOutput.len > 0:
        rt.supervisor.liveOutput
      else:
        rt.supervisor.output
    let lines = text.splitLines()
    let start = max(0, lines.len - 200)
    for i in start ..< lines.len:
      if lines[i].len > 0:
        nodes.add Label(lines[i], size = 12, muted = true, height = 16)
  let snap = dockSnapshot(currentUi(), "uisnap-dock")
  for paneId, pane in snap.panes:
    if pane.float:
      let stt = overlayStatus("uisnap-dock/float/" & paneId)
      nodes.add Label("floated: " & paneId & " - " & $stt.placement &
        (if stt.detail.len > 0: " - " & stt.detail else: ""),
        size = 12, muted = true, height = 18)
  column(nodes, gap = 2'px, padding = 6'px,
    overflowY = OvAuto).withSizing(grow = 1, limits = SizeLimits(min: px(0)))
