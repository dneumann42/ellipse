## Windows stub for the streaming host plugin: headless streaming over a
## unix socket is unsupported, every hook is a no-op.

import ../applications
import ../orders

plugin StreamHost:
  proc load*(app: Application, ui: var WidgetUi, artist: Artist2D) {.order: EllipseGuiLoad.} =
    discard

  proc update*(app: Application, ui: var WidgetUi, uiInput: var WidgetInput,
               artist: Artist2D, root: var WidgetNode, scenes: SceneStack) {.order: EllipseGuiUpdate.} =
    discard

  proc buildUi*(ui: var WidgetUi) {.order: EllipseBuildUi.} =
    discard

  proc draw*(ui: var WidgetUi, artist: Artist2D) {.order: EllipseGuiDraw.} =
    discard

  proc afterPresent*(artist: Artist2D) =
    discard

  proc unload*(app: Application) =
    discard
