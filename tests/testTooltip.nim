import std/[options, os, times, unittest]
import ellipse/ui/testing
import ellipse/ui/widgets

let
  saveId = widgetId("test/save")
  chainId = widgetId("test/chain")

proc panelOf(sim: UiSim; anchor: WidgetId): Option[Rect] =
  sim.ui.gui.layerPanel(tipKey(anchor))

suite "tooltips":
  test "a passive anchor wakes the popup without rerunning its parent":
    var runs = 0
    let sim = newUiSim(proc(): WidgetNode =
      let pane = region(widgetId("test/pane")):
        inc runs
        currentUi().build:
          box(saveId, id = saveId, width = 80'px, height = 24'px).tip("A passive tooltip")
      currentUi().buildWidgetPopups()
      pane)
    discard sim.idle()
    let point = sim.bounds(saveId).xy + sim.bounds(saveId).wh * 0.5'f32
    sim.ui.routeInput(WidgetInput(pointer: point))
    check sim.ui.gui.frameWanted()
    discard sim.moveTo(point)
    check sim.panelOf(saveId).isSome
    check runs == 1

  test "text tip shows on hover and hides on leave":
    let sim = newUiSim(proc(): WidgetNode =
      let btn = Button(saveId, "Save")
      tooltip(saveId, "Save the world", shortcut = "Ctrl+S")
      tooltipLayer()
      currentUi().gui.build:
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
    let sim = newUiSim(proc(): WidgetNode =
      let btn = Button(saveId, "Save")
      tooltip(saveId, "Delayed tip")
      tooltipLayer()
      currentUi().gui.build:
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
    let sim = newUiSim(proc(): WidgetNode =
      let btn = Button(saveId, "Style")
      withTip(saveId):
        inc builds
        column([Label( "Fill colour"), Label( "#FF004D pink"),
                Label( "Click to pick")], gap = 4'px)
      tooltipLayer()
      currentUi().gui.build:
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
    let sim = newUiSim(proc(): WidgetNode =
      ## Plugin order: the scene builds (registering tips), then the
      ## layer flushes — exercised here with a chain inside gui.build.
      let tree = currentUi().gui.build:
        column([Button(chainId, "Undo").tip( "Undo the last edit",
                                                shortcut = "Ctrl+Z")],
               gap = 8'px)
      tooltipLayer()
      tree)
    discard sim.idle()
    discard sim.moveTo(sim.bounds(chainId).xy +
      sim.bounds(chainId).wh * 0.5'f32)
    check sim.panelOf(chainId).isSome

  test "a held pointer suppresses and forgets the tip":
    let sim = newUiSim(proc(): WidgetNode =
      let btn = Button(saveId, "Save")
      tooltip(saveId, "Save the world")
      tooltipLayer()
      currentUi().gui.build:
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
    let sim = newUiSim(proc(): WidgetNode =
      let pane = region(widgetId("test/pane")):
        let btn = Button(saveId, "Save")
        if registering:
          tooltip(saveId, "Save the world")
        currentUi().gui.build:
          column([btn], gap = 8'px)
      tooltipLayer()
      pane)
    discard sim.idle()
    discard sim.moveTo(sim.bounds(saveId).xy +
      sim.bounds(saveId).wh * 0.5'f32)
    check sim.panelOf(saveId).isSome
    registering = false  ## the owning region is cached this frame
    discard sim.idle()
    check sim.panelOf(saveId).isSome

  test "a tip whose owner reruns without registering is dropped while hovered":
    var registering = true
    let sim = newUiSim(proc(): WidgetNode =
      let pane = region(widgetId("test/pane")):
        let btn = Button(saveId, "Save")
        if registering:
          tooltip(saveId, "Save the world")
        currentUi().gui.build:
          column([btn], gap = 8'px)
      tooltipLayer()
      pane)
    discard sim.idle()
    registering = false
    discard sim.moveTo(sim.bounds(saveId).xy +
      sim.bounds(saveId).wh * 0.5'f32)
    discard sim.idle()
    discard sim.idle()
    check sim.panelOf(saveId).isNone

  test "tips inside a modal show; tips under it are occluded away":
    let okId = widgetId("test/modal-ok")
    let sim = newUiSim(proc(): WidgetNode =
      let ok = Button(okId, "OK")
      tooltip(okId, "Inside the modal")
      let under = Button(saveId, "Under")
      tooltip(saveId, "Under the modal")
      tooltipLayer()
      discard Modal( "test/modal", "Title", @[ok], @[])
      currentUi().gui.build:
        column([under], gap = 8'px))
    discard sim.idle()
    check sim.ui.gui.modalOpen()
    discard sim.moveTo(sim.bounds(okId).xy +
      sim.bounds(okId).wh * 0.5'f32)
    check sim.panelOf(okId).isSome
    check sim.panelOf(saveId).isNone

  test "a focused anchor shows its tip without hover":
    let sim = newUiSim(proc(): WidgetNode =
      let btn = Button(saveId, "Save")
      tooltip(saveId, "Save the world")
      setFocus(saveId)
      tooltipLayer()
      currentUi().gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    discard sim.moveTo(vec2(1100, 650))
    check sim.panelOf(saveId).isSome

  test "a rect tip shows only inside its zone":
    let zoneId = widgetId("test/zone")
    let sim = newUiSim(proc(): WidgetNode =
      let btn = Button(saveId, "Save")
      let b = widgetBounds(saveId)
      if b.isSome:
        tooltipRect(saveId, zoneId,
          rect(b.get.x + 10, b.get.y + 10, b.get.w - 20, b.get.h - 20),
          "Middle of the button")
      tooltipLayer()
      currentUi().gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    discard sim.idle()
    let bb = sim.bounds(saveId)
    discard sim.moveTo(vec2(bb.x + 3, bb.y + bb.h / 2))
    check sim.panelOf(zoneId).isNone
    discard sim.moveTo(bb.xy + bb.wh * 0.5'f32)
    check sim.panelOf(zoneId).isSome

  test "the smallest hovered anchor wins over a later-registered parent":
    let zoneId = widgetId("test/zone")
    let sim = newUiSim(proc(): WidgetNode =
      let btn = Button(saveId, "Save")
      let b = widgetBounds(saveId)
      if b.isSome:
        tooltipRect(saveId, zoneId,
          rect(b.get.x + 10, b.get.y + 10, b.get.w - 20, b.get.h - 20),
          "Middle of the button")
      tooltip(saveId, "Whole button")
      tooltipLayer()
      currentUi().gui.build:
        column([btn], gap = 8'px))
    discard sim.idle()
    discard sim.idle()
    let bb = sim.bounds(saveId)
    discard sim.moveTo(bb.xy + bb.wh * 0.5'f32)
    check sim.panelOf(zoneId).isSome
    check sim.panelOf(saveId).isNone
    discard sim.moveTo(vec2(bb.x + 3, bb.y + bb.h / 2))
    check sim.panelOf(zoneId).isNone
    check sim.panelOf(saveId).isSome

  test "menu item tips show while the menu is open, the trigger tip does not":
    let menuId = widgetId("test/menu")
    let rowId = childId("test/menu", "0")
    let sim = newUiSim(proc(): WidgetNode =
      let menu = MenuTree("test/menu", "File",
        [menuItem("Open", tip = "Open a project")])
      tooltip(menuId, "File menu")
      tooltipLayer()
      currentUi().gui.build:
        column([menu], gap = 8'px))
    discard sim.idle()
    discard sim.click(menuId)
    discard sim.idle()
    discard sim.moveTo(sim.bounds(rowId).xy +
      sim.bounds(rowId).wh * 0.5'f32)
    check sim.panelOf(rowId).isSome
    discard sim.moveTo(sim.bounds(menuId).xy +
      sim.bounds(menuId).wh * 0.5'f32)
    check sim.panelOf(menuId).isNone

  test "wrap honours explicit newlines":
    check wrapTipText(nil, "one\ntwo", 13, 300) == @["one", "two"]
