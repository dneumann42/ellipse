import std/[sets, unittest]
import ellipse/ui/widgets
import ellipse/ui/testing

suite "programmatic input simulation":
  test "emacs chord parsing":
    check parseEmacsKey("C-f") == KeyEvent(kind: Letter, ch: 'f', ctrl: true)
    check parseEmacsKey("M-b") == KeyEvent(kind: Letter, ch: 'b', alt: true)
    check parseEmacsKey("C-M-u") == KeyEvent(kind: Letter, ch: 'u', ctrl: true, alt: true)
    check parseEmacsKey("C-M-S-d") == KeyEvent(kind: Letter, ch: 'd', ctrl: true, alt: true, shift: true)
    check parseEmacsKey("M-<") == KeyEvent(kind: Letter, ch: ',', alt: true, shift: true)
    check parseEmacsKey("C-M-F") == KeyEvent(kind: Letter, ch: 'f', ctrl: true, alt: true, shift: true)
    check parseEmacsKey("C-SPC") == KeyEvent(kind: Letter, ch: ' ', ctrl: true)
    check parseEmacsKey("C-@") == KeyEvent(kind: Letter, ch: '@', ctrl: true)
    check parseEmacsKey("M-\\") == KeyEvent(kind: Letter, ch: '\\', alt: true)
    check parseEmacsKey("RET") == KeyEvent(kind: Enter)
    check parseEmacsKey("C-RET") == KeyEvent(kind: Enter, ctrl: true)
    check parseEmacsKey("<down>") == KeyEvent(kind: Down)
    check parseEmacsKey("S-Tab") == KeyEvent(kind: Tab, shift: true)
    check parseEmacsKey("SPC") == KeyEvent(kind: Text, text: " ")
    check parseEmacsKey("x") == KeyEvent(kind: Text, text: "x")
    check parseEmacsKey("A") == KeyEvent(kind: Text, text: "A")
    check parseEmacsKey("S-a") == KeyEvent(kind: Text, text: "A")
    check parseEmacsKey("C--") == KeyEvent(kind: Letter, ch: '-', ctrl: true)
    check parseEmacsKeys("C-a hi C-e").len == 4
    expect ValueError:
      discard parseEmacsKey("C-foo")
    expect ValueError:
      discard parseEmacsKey("")

  test "clicks focus and typing reaches a text field":
    var field = ""
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      result = ui.gui.build:
        column([
          TextField(widgetId("sim/field"), ui, field, "Type here"),
          Button(widgetId("sim/button"), ui, "Count")])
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
