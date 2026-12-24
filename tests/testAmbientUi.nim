import std/[options, unittest]
import ellipse/ui/widgets

const View = rect(0, 0, 400, 300)
var clockNs: int64

proc fresh(): WidgetUi =
  result = newWidgetUi()
  result.gui.runtime.clock.source = proc(): int64 = clockNs

proc idle(): WidgetInput = WidgetInput(pointer: vec2(-1, -1))

proc frame(ui: var WidgetUi; body: proc(): WidgetNode): WidgetNode =
  ui.beginWidgets(View, View, idle())
  result = ui.build:
    body()
  ui.gui.resolveOnly(result)

widget AmbientBox(label: string) -> WidgetNode {.Region.}:
  box(widgetId("ambient/" & label), width = 40'px, height = 20'px,
      id = widgetId("ambient/" & label)):
    fill(theme.accent)

widget LegacyBox(ui: var WidgetUi, label: string) -> WidgetNode:
  ui.gui.build:
    box(widgetId("legacy/" & label), width = 40'px, height = 20'px,
        id = widgetId("legacy/" & label)):
      fill(ui.theme.accent)

var probeAccents: seq[Color]

widget Probe(label: string) -> WidgetNode {.Region.}:
  probeAccents.add theme.accent
  box(widgetId("probe/" & label), width = 10'px, height = 10'px,
      id = widgetId("probe/" & label))

widget Boom() -> WidgetNode {.Region.}:
  raise newException(ValueError, "boom")
  box(widgetId("boom"), width = 10'px, height = 10'px)

static:
  var guiProbe: Gui
  doAssert compiles(block:
    discard guiProbe.build:
      box("x"))
  doAssert not compiles(block:
    discard guiProbe.build:
      box("a")
      box("b"))
  doAssert not compiles(block:
    discard guiProbe.build:
      ## only a comment, no root node
    )

suite "ambient ui":
  test "auto-wrapped widget matches explicit-build legacy widget":
    var ui = fresh()
    ui.theme = darkWidgets()
    discard ui.frame(proc(): WidgetNode = AmbientBox("a"))
    let ambientBounds = ui.gui.widgetBounds(widgetId("ambient/a"))
    discard ui.frame(proc(): WidgetNode = LegacyBox(ui, "a"))
    let legacyBounds = ui.gui.widgetBounds(widgetId("legacy/a"))
    check ambientBounds.isSome and legacyBounds.isSome
    check ambientBounds.get == legacyBounds.get

  test "nested builds restore the previous ambient ui":
    var outer = fresh()
    var inner = fresh()
    outer.theme = darkWidgets()
    outer.theme.accent = color(1, 0, 0)
    inner.theme = darkWidgets()
    inner.theme.accent = color(0, 0, 1)
    probeAccents = @[]
    inner.beginWidgets(View, View, idle())
    outer.beginWidgets(View, View, idle())
    discard outer.build:
      block:
        discard Probe("a")
        discard inner.build:
          Probe("b")
        Probe("c")
    check probeAccents == @[color(1, 0, 0), color(0, 0, 1), color(1, 0, 0)]

  test "exception in a build restores the ambient ui":
    var ui = fresh()
    ui.theme = darkWidgets()
    ui.beginWidgets(View, View, idle())
    try:
      discard ui.build:
        Boom()
    except ValueError:
      discard
    check currentUi() == ui
    check theme.panel == ui.theme.panel

  test "widget outside a frame gets a named error":
    let prev = pushActiveUi(nil)
    defer: popActiveUi(prev)
    expect ValueError:
      discard AmbientBox("outside")

type ThreadResult = ref object
  ok: bool
  accent: Color

proc threadMain(arg: ptr ThreadResult) {.thread.} =
  let r = cast[ThreadResult](arg)
  {.cast(gcsafe).}:
    var ui = newWidgetUi()
    ui.theme = darkWidgets()
    ui.theme.accent = color(0, 1, 0)
    ui.beginWidgets(View, View, WidgetInput(pointer: vec2(-1, -1)))
    let tree = ui.build:
      AmbientBox("thread")
    ui.gui.resolveOnly(tree)
    r.accent = theme.accent
    r.ok = ui.gui.widgetBounds(widgetId("ambient/thread")).isSome

test "ambient ui is isolated per thread":
  var ui = fresh()
  ui.theme = darkWidgets()
  ui.theme.accent = color(1, 0, 0)
  let result = ThreadResult()
  var thread: Thread[ptr ThreadResult]
  createThread(thread, threadMain, cast[ptr ThreadResult](result))
  discard ui.frame(proc(): WidgetNode = AmbientBox("main"))
  joinThread(thread)
  check result.ok
  check result.accent == color(0, 1, 0)
  check ui.gui.widgetBounds(widgetId("ambient/main")).isSome
  check currentUi() == ui
