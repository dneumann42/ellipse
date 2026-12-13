import std/unittest
import ellipse/ui/testing
import ellipse/ui/widgets

suite "interaction sampling":
  test "activated() after an Interactive Button still reports the press":
    ## Button's Interactive prologue samples interactionOf(id) first
    ## (consuming the press via pointerUsed). A following manual
    ## ui.activated(id) must consult that cache, not re-run clicked()
    ## behind the pointerUsed gate.
    var fired = 0
    let btnId = widgetId("test/toggle")
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      let btn = Button(btnId, ui, "Toggle")
      if ui.activated(btnId):
        inc fired
      ui.gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    check fired == 0
    discard sim.click(btnId)
    check fired == 1
    discard sim.click(btnId)
    check fired == 2
