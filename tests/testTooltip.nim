import std/[options, os, times, unittest]
import ellipse/ui/testing
import ellipse/ui/widgets

const
  saveId = widgetId("test/save")
  chainId = widgetId("test/chain")

proc panelOf(sim: UiSim; anchor: WidgetId): Option[Rect] =
  sim.ui.gui.layerPanel(tipKey(anchor))

suite "tooltips":
  test "text tip shows on hover and hides on leave":
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      let btn = Button(saveId, ui, "Save")
      ui.tooltip(saveId, "Save the world", shortcut = "Ctrl+S")
      ui.tooltipLayer()
      ui.gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    check sim.panelOf(saveId).isNone
    discard sim.moveTo(sim.bounds(saveId).xy +
      sim.bounds(saveId).wh * 0.5'f32)
    let shown = sim.panelOf(saveId)
    check shown.isSome
    check shown.get.h > 30'f32  ## text line plus shortcut chip
    discard sim.moveTo(vec2(1100, 650))
    check sim.panelOf(saveId).isNone
    check not sim.ui.hasTooltips()

  test "the hover delay wakes the runtime once, then shows":
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      let btn = Button(saveId, ui, "Save")
      ui.tooltip(saveId, "Delayed tip")
      ui.tooltipLayer()
      ui.gui.build:
        column([btn], gap = 8'px))
    sim.ui.tipDelay = initDuration(milliseconds = 250)
    discard sim.idle()
    discard sim.moveTo(sim.bounds(saveId).xy +
      sim.bounds(saveId).wh * 0.5'f32)
    check sim.panelOf(saveId).isNone
    check sim.ui.gui.nextWake().isSome  ## scheduled, not busy-looping
    sleep(300)
    discard sim.idle()
    check sim.panelOf(saveId).isSome

  test "arbitrary widgets build lazily, only while shown":
    var builds = 0
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      let btn = Button(saveId, ui, "Style")
      ui.withTip(saveId):
        inc builds
        column([Label(ui, "Fill colour"), Label(ui, "#FF004D pink"),
                Label(ui, "Click to pick")], gap = 4'px)
      ui.tooltipLayer()
      ui.gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    check builds == 0
    discard sim.moveTo(sim.bounds(saveId).xy +
      sim.bounds(saveId).wh * 0.5'f32)
    check builds == 1
    let shown = sim.panelOf(saveId)
    check shown.isSome
    check shown.get.h > 60'f32  ## three arbitrary rows, not one line

  test "chained .tip anchors on the node's own id":
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      ## Plugin order: the scene builds (registering tips), then the
      ## layer flushes — exercised here with a chain inside gui.build.
      let tree = ui.gui.build:
        column([Button(chainId, ui, "Undo").tip(ui, "Undo the last edit",
                                                shortcut = "Ctrl+Z")],
               gap = 8'px)
      ui.tooltipLayer()
      tree)
    discard sim.idle()
    discard sim.moveTo(sim.bounds(chainId).xy +
      sim.bounds(chainId).wh * 0.5'f32)
    check sim.panelOf(chainId).isSome

  test "a held pointer suppresses and forgets the tip":
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      let btn = Button(saveId, ui, "Save")
      ui.tooltip(saveId, "Save the world")
      ui.tooltipLayer()
      ui.gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    let centre = sim.bounds(saveId).xy + sim.bounds(saveId).wh * 0.5'f32
    discard sim.moveTo(centre)
    check sim.panelOf(saveId).isSome
    sim.pointer = centre
    discard sim.frame(WidgetInput(pointer: centre, held: true))
    check sim.panelOf(saveId).isNone
    check not sim.ui.hasTooltips()

  test "a tip survives frames where its region does not re-register":
    var registering = true
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      let btn = Button(saveId, ui, "Save")
      if registering:
        ui.tooltip(saveId, "Save the world")
      ui.tooltipLayer()
      ui.gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    discard sim.moveTo(sim.bounds(saveId).xy +
      sim.bounds(saveId).wh * 0.5'f32)
    check sim.panelOf(saveId).isSome
    registering = false  ## the owning region is cached this frame
    discard sim.idle()
    check sim.panelOf(saveId).isSome

  test "tips inside a modal show; tips under it are occluded away":
    let okId = widgetId("test/modal-ok")
    let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      let ok = Button(okId, ui, "OK")
      ui.tooltip(okId, "Inside the modal")
      let under = Button(saveId, ui, "Under")
      ui.tooltip(saveId, "Under the modal")
      ui.tooltipLayer()
      discard Modal(ui, "test/modal", "Title", @[ok], @[])
      ui.gui.build:
        column([under], gap = 8'px))
    discard sim.idle()
    check sim.ui.gui.modalOpen()
    discard sim.moveTo(sim.bounds(okId).xy +
      sim.bounds(okId).wh * 0.5'f32)
    check sim.panelOf(okId).isSome
    check sim.panelOf(saveId).isNone

  test "wrap honours explicit newlines":
    check wrapTipText(nil, "one\ntwo", 13, 300) == @["one", "two"]
