## A canvas that hosts a sub-scene inside another scene's layout.
##
## The body runs as its own region whose window is the canvas widget:
## it is measured and placed as if the window were the canvas rect, so
## viewport fractions (1.0'vw, fraction(1, 2)), ui.viewport(), and every
## box position resolve against the canvas's size and position instead
## of the real window's. The canvas itself takes its slot from the
## parent layout through the placeholder sizing (grow to fill it by
## default) and clips the hosted subtree to that slot.
##
## Put the scene's view in a plain proc returning its root node and call
## it from both places: as the scene root it sees the real window, and
## inside SceneCanvas it sees the canvas. That is how a game scene runs
## standalone full-window and embedded in an editor shell unchanged.
##
## The body runs in the caller's region scope, so code in it can use the
## caller's variables (for example the SceneStack) directly. The hosted
## scene is not pushed on the stack: the outer scene stays current.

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
  ## The common form: the canvas fills its slot in the parent layout.
  SceneCanvas(ui, key, Length(), Length(), 1'f32, 1'f32, SizeLimits(), true, body)
