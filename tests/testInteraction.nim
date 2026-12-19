import std/unittest
import ellipse/ui/testing
import ellipse/ui/widgets

suite "interaction sampling":
  test "activated() after an Interactive Button still reports the press":
    ## Button's Interactive prologue samples interactionOf(id) first
    ## (consuming the press via pointerUsed). A following manual
    ## activated(id) must consult that cache, not re-run clicked()
    ## behind the pointerUsed gate.
    var fired = 0
    let btnId = widgetId("test/toggle")
    let sim = newUiSim(proc(): WidgetNode =
      let btn = Button(btnId, "Toggle")
      if activated(btnId):
        inc fired
      currentUi().gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    check fired == 0
    discard sim.click(btnId)
    check fired == 1
    discard sim.click(btnId)
    check fired == 2
