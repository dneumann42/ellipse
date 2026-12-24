## Headless checks that widgets declare the mouse cursor a host would
## show over them (runtime hit-test + drag-capture hold). The SDL3
## application of these kinds lives in platform/cursors.nim.

import std/[options, unittest]
import nifkit, niftree
import ellipse/ui/widgets
import ellipse/ui/testing
import ellipse/drivers

registerVendoredDrivers()

proc centre(s: UiSim; id: WidgetId): Vec2 =
  let b = s.bounds(id)
  b.xy + b.wh * 0.5'f32

proc atCursor(s: UiSim; id: WidgetId): CursorKind =
  discard s.moveTo(s.centre(id))
  discard s.settle()
  s.cursor()

suite "widget cursors":
  test "buttons, toggles and text fields":
    var text = "hello"
    var checked = false
    var on = false
    var volume = 0.5
    var count = 1.0
    var scrollPos: ScrollPosition
    let items = @["one", "two", "three", "four", "five", "six"]
    let sim = newUiSim(proc(): WidgetNode =
      currentUi().gui.build:
        column(gap = 8'px):
          Button(widgetId("cursors/button"), "Go")
          Button(widgetId("cursors/button-off"), "Off", enabled = false)
          TextLink(widgetId("cursors/link"), "Docs")
          TextField(widgetId("cursors/text"), text)
          NumberField(widgetId("cursors/number"), "cursors/number", count)
          Checkbox(widgetId("cursors/check"), "Check", checked)
          Switch(widgetId("cursors/switch"), "Switch", on)
          Slider(widgetId("cursors/slider"), "cursors/slider", volume)
          Slider(widgetId("cursors/slider-off"), "cursors/slider-off",
                 volume, enabled = false)
          ScrollPanel( "cursors/scroll", items, scrollPos, visible = 3))
    discard sim.idle()
    check sim.atCursor(widgetId("cursors/button")) == CursorKind.Pointer
    check sim.atCursor(widgetId("cursors/button-off")) == CursorKind.Default
    check sim.atCursor(widgetId("cursors/link")) == CursorKind.Pointer
    check sim.atCursor(widgetId("cursors/text")) == CursorKind.Text
    check sim.atCursor(widgetId("cursors/number")) == CursorKind.Text
    check sim.atCursor(widgetId("cursors/check")) == CursorKind.Pointer
    check sim.atCursor(widgetId("cursors/switch")) == CursorKind.Pointer
    check sim.atCursor(widgetId("cursors/slider")) == CursorKind.EwResize
    check sim.atCursor(widgetId("cursors/slider-off")) == CursorKind.Default
    check sim.atCursor(childId("cursors/scroll", "scrollbar")) == CursorKind.NsResize
    discard sim.moveTo(vec2(1260, 700))
    check sim.cursor() == CursorKind.Default

  test "dragging a slider holds the resize cursor outside its box":
    var volume = 0.25
    let sliderId = widgetId("cursors/drag-slider")
    let sim = newUiSim(proc(): WidgetNode =
      currentUi().gui.build:
        column(gap = 8'px):
          Slider(sliderId, "cursors/drag-slider", volume))
    discard sim.idle()
    let start = sim.centre(sliderId)
    discard sim.moveTo(start)
    discard sim.frame(WidgetInput(pointer: start, pressed: some(start),
                                  held: true))
    let far = vec2(1200, 650)
    sim.pointer = far
    discard sim.frame(WidgetInput(pointer: far, held: true))
    check sim.cursor() == CursorKind.EwResize
    discard sim.idle()
    check sim.cursor() == CursorKind.Default

  test "color picker square, hue strip and swatches":
    var ink = color(1, 0.25, 0.25)
    var palette = pico8Palette()
    let sim = newUiSim(proc(): WidgetNode =
      currentUi().gui.build:
        ColorPicker( "cursors/picker", ink, palette))
    discard sim.idle()
    check sim.atCursor(childId("cursors/picker", "square")) == CursorKind.Crosshair
    check sim.atCursor(childId("cursors/picker", "hue-strip")) == CursorKind.NsResize
    check sim.atCursor(childId("cursors/picker", "swatch-0")) == CursorKind.Pointer

  test "menu trigger and rows":
    let sim = newUiSim(proc(): WidgetNode =
      var items = @[menuItem("Copy"), subMenu("More", [menuItem("Deep")])]
      var nope = menuItem("Nope")
      nope.enabled = false
      items.add nope
      MenuTree( "cursors/file", "File", items))
    discard sim.idle()
    check sim.atCursor(widgetId("cursors/file")) == CursorKind.Pointer
    discard sim.click(widgetId("cursors/file"))
    discard sim.settle()
    check sim.atCursor(childId("cursors/file", "0")) == CursorKind.Pointer
    check sim.atCursor(childId("cursors/file", "1")) == CursorKind.Pointer
    check sim.atCursor(childId("cursors/file", "2")) == CursorKind.Default

  test "modal: backdrop occludes the button under it, header moves":
    let underId = widgetId("cursors/under")
    let sim = newUiSim(proc(): WidgetNode =
      let under = Button(underId, "Under", width = 400'px, height = 300'px)
      discard Modal( "cursors/modal", "Title",
                    footer = [Button(widgetId("cursors/modal-ok"), "OK")],
                    header = DialogHeader(enabled: true)):
        Label( "Body")
      currentUi().gui.build:
        column([under], gap = 8'px))
    discard sim.idle()
    discard sim.settle()
    check sim.ui.gui.modalOpen()
    check sim.atCursor(underId) == CursorKind.Default
    check sim.atCursor(childId("cursors/modal", "header")) == CursorKind.Move
    check sim.atCursor(childId("cursors/modal", "close")) == CursorKind.Pointer

  test "scrollable region fill bar":
    let sim = newUiSim(proc(): WidgetNode =
      region(widgetId("cursors/fill"), onChange()):
        var rows: seq[WidgetNode]
        for i in 0 ..< 40:
          rows.add Label( "row " & $i, height = 30)
        column(rows, overflowY = OverflowMode.Auto, gap = 0'px))
    discard sim.idle()
    discard sim.settle()
    let viewBounds = sim.bounds(widgetId("cursors/fill"))
    discard sim.moveTo(vec2(viewBounds.x + viewBounds.w - 4,
                            viewBounds.y + 50))
    discard sim.settle()
    check sim.cursor() == CursorKind.NsResize

  test "depressed while held; disabled and forced states":
    var seen: InteractionState
    var seenState = WidgetState.Normal
    var forced: Option[WidgetState]
    var off = false
    let probeId = widgetId("cursors/probe")
    let sim = newUiSim(proc(): WidgetNode =
      forcedState = forced
      seen = interactionOf(probeId, enabled = not off)
      seenState = visualState(probeId, enabled = not off)
      currentUi().gui.build:
        column(gap = 8'px):
          box(probeId, id = probeId, width = px(120), height = px(36), shrink = 0):
            fill(theme.field, 0'f32))
    discard sim.idle()
    discard sim.settle()
    check not seen.disabled and not seen.depressed and seenState == WidgetState.Normal
    let c = sim.centre(probeId)
    discard sim.moveTo(c)
    discard sim.settle()
    check seen.hovered and seenState == WidgetState.Hovered
    discard sim.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
    check seen.pressedNow and seen.depressed and seenState == WidgetState.Depressed
    discard sim.frame(WidgetInput(pointer: vec2(1200, 650), held: true))
    check seen.depressed and not seen.heldInside
    discard sim.frame(WidgetInput(pointer: vec2(1200, 650),
                                  pointerReleased: some(vec2(1200, 650))))
    check seen.releasedNow and not seen.depressed
    discard sim.moveTo(c)
    discard sim.settle()
    check seen.hovered
    off = true
    discard sim.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
    check seen.disabled and not seen.activated and seenState == WidgetState.Disabled
    off = false
    discard sim.idle()
    check not seen.disabled
    forced = some(WidgetState.Depressed)
    discard sim.frame(WidgetInput(pointer: c, pressed: some(c), held: true))
    check seen.depressed and seen.hovered and not seen.activated and
      not seen.pressedNow and seenState == WidgetState.Depressed
    forced = some(WidgetState.Disabled)
    discard sim.idle()
    check seen.disabled and seenState == WidgetState.Disabled
    forced = some(WidgetState.Focused)
    discard sim.idle()
    check seen.focused and seenState == WidgetState.Focused
    forced = some(WidgetState.Hovered)
    discard sim.idle()
    check seen.hovered and not seen.depressed and seenState == WidgetState.Hovered
    forced = some(WidgetState.Normal)
    discard sim.idle()
    check seen.hovered and seenState == WidgetState.Hovered
    forced = none(WidgetState)
    discard sim.idle()
    check seen.hovered and not seen.hoverEntered

  test "tree editor surface is text":
    let r = tryTreeEditor(driverForPath("x.nim"), "x.nim", "let a = 1\n",
                          defaultCodecLimits())
    doAssert r.ok, r.message
    var state = r.state
    let sim = newUiSim(proc(): WidgetNode =
      TreeEditor(widgetId("cursors/tree-editor"), state,
                 width = 640, height = 260))
    discard sim.idle()
    check sim.atCursor(widgetId("cursors/tree-editor")) == CursorKind.Text
