import std/[sets, unittest]
import ellipse/ui/widgets
import ellipse/ui/testing

suite "programmatic input simulation":
  test "emacs chord parsing":
    check parseEmacsKey("C-f") == Letter(ch: 'f', ctrl: true)
    check parseEmacsKey("M-b") == Letter(ch: 'b', alt: true)
    check parseEmacsKey("C-M-u") == Letter(ch: 'u', ctrl: true, alt: true)
    check parseEmacsKey("C-M-S-d") == Letter(ch: 'd', ctrl: true, alt: true, shift: true)
    check parseEmacsKey("M-<") == Letter(ch: ',', alt: true, shift: true)
    check parseEmacsKey("C-M-F") == Letter(ch: 'f', ctrl: true, alt: true, shift: true)
    check parseEmacsKey("C-SPC") == Letter(ch: ' ', ctrl: true)
    check parseEmacsKey("C-@") == Letter(ch: '@', ctrl: true)
    check parseEmacsKey("M-\\") == Letter(ch: '\\', alt: true)
    check parseEmacsKey("RET") == Enter()
    check parseEmacsKey("C-RET") == Enter(ctrl: true)
    check parseEmacsKey("<down>") == Down()
    check parseEmacsKey("S-Tab") == Tab(shift: true)
    check parseEmacsKey("SPC") == Text(text: " ")
    check parseEmacsKey("x") == Text(text: "x")
    check parseEmacsKey("A") == Text(text: "A")
    check parseEmacsKey("S-a") == Text(text: "A")
    check parseEmacsKey("C--") == Letter(ch: '-', ctrl: true)
    check parseEmacsKeys("C-a hi C-e").len == 4
    expect ValueError:
      discard parseEmacsKey("C-foo")
    expect ValueError:
      discard parseEmacsKey("")

  test "clicks focus and typing reaches a text field":
    var field = ""
    let sim = newUiSim(proc(): WidgetNode =
      result = currentUi().gui.build:
        column([
          TextField(widgetId("sim/field"), field, "Type here"),
          Button(widgetId("sim/button"), "Count")])
      )
    discard sim.idle()
    discard sim.settle()
    discard sim.click(widgetId("sim/button"))
    discard sim.click(widgetId("sim/field"))
    check sim.focused() == widgetId("sim/field")
    discard sim.typeText("hi")
    check field == "hi"
    discard sim.sendKeys("C-a")
    discard sim.typeText("X")
    check field == "Xhi"
    discard sim.sendKey("C-e")
    discard sim.typeText("!")
    check field == "Xhi!"
    discard sim.sendKeys("C-h")
    check field == "Xhi"
    discard sim.sendKey("Backspace")
    check field == "Xh"
    let ran = sim.sendKey("z")
    check "TextField" in ran
    check field == "Xhz"
