## body runs as its own region with the canvas rect as its window:
## vw/fraction/ui.viewport()/box positions resolve against the canvas,
## not the real window, and it clips to the canvas slot. one view proc
## works both places: as scene root it sees the window, here the canvas.
## body is in the caller's scope (can use its vars); the hosted scene
## isn't pushed -- the outer scene stays current.

import std/hashes
import ./context

template SceneCanvas*(ui: var WidgetUi; key: string; width = Length();
                      height = Length(); grow = 1'f32; shrink = 1'f32;
                      limits = SizeLimits(); backdrop = true;
                      body: untyped): WidgetNode =
  block:
    let canvasId = widgetId(key)
    discard ui.viewport()
    if backdrop:
      ui.gui.paint(canvasId, fill(ui.theme.panel, 0'f32))
      ui.gui.paint(canvasId, outline(ui.theme.border))
    let bounds = ui.gui.widgetBounds(canvasId).get(rect(0, 0, 0, 0))
    ui.flushReads()
    let entry = ui.gui.enterRegion(canvasId, onChange(),
      hash((bounds.x, bounds.y, bounds.w, bounds.h)), true)
    ui.gui.runtime.setHostViewport(entry.slot, bounds, width, height,
                                   grow, shrink, limits)
    if entry.run:
      var content: WidgetNode
      var done = false
      try:
        content = body
        done = true
      finally:
        ui.flushReads()
        if not done: ui.gui.abortRegion(entry)
      ui.gui.leaveRegion(entry, content)
    ui.gui.placeholder(entry)

template SceneCanvas*(ui: var WidgetUi; key: string;
                      body: untyped): WidgetNode =
  SceneCanvas(ui, key, Length(), Length(), 1'f32, 1'f32, SizeLimits(), true, body)
