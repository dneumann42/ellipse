import std/[math, options, os, osproc, strutils, tables, unittest]
import sdl3
import ellipse/overlays/[host, native, wire]
import ellipse/ui/widgets
import ellipse/guiPlugin
import ellipse/platform/video
when defined(linux):
  import std/json
  import ellipse/platform/wayland/swayGeometry

const Viewport = rect(0, 0, 640, 480)

proc fixed(state: var LayoutState; name: string; w, h: float32): LayoutNode[string] =
  state.box(name, width = px(w), height = px(h), id = widgetId(name))

suite "external overlay placement":
  when defined(linux):
    test "Sway uses the parent content origin on its own output":
      let tree = parseJson("""
        {"type":"root","nodes":[
          {"type":"output","name":"left","nodes":[]},
          {"type":"output","name":"right","floating_nodes":[
            {"pid":42,"name":"Gallery","visible":true,"shell":"xdg_shell",
             "rect":{"x":1280,"y":100},"window_rect":{"x":4,"y":30,"width":900,"height":600}}
          ]}
        ]}
      """)
      let parent = swayGeometryOf(tree, 42, "Gallery")
      check parent.monitor == "right"
      check (parent.x, parent.y, parent.width, parent.height) ==
        (1284'i32, 130'i32, 900'i32, 600'i32)
      check swayGeometryOf(tree, 43, "Gallery").monitor == ""

  test "wire spec/status decode tolerates missing and extra keys":
    ## a stale helper (pre-resizable spec, no status size) must not fail
    ## placement: unknown keys ignored, missing keys default
    let oldSpec = WireMessage(kind: MessageKind.Configure, payload: encodeText(
      """{"monitor":"DP-1","title":"Canvas","x":10,"y":20,"width":300,"height":200,"windowed":true,"futureKey":1}"""))
    let spec = decodeSpec(oldSpec)
    check spec.monitor == "DP-1"
    check spec.width == 300'i32
    check spec.height == 200'i32
    check spec.windowed
    check not spec.resizable
    let oldStatus = WireMessage(kind: MessageKind.Configure, payload: encodeText(
      """{"placement":4,"detail":"ok"}"""))
    let st = decodeStatus(oldStatus)
    check st.placement == OverlayPlacement.CompositorPlaced
    check st.detail == "ok"
    check st.width == 0'i32
    let newStatus = WireMessage(kind: MessageKind.Configure, payload: encodeText(
      """{"placement":2,"detail":"","width":640,"height":480,"monitor":"DP-2"}"""))
    check decodeStatus(newStatus).width == 640'i32
    check decodeStatus(newStatus).height == 480'i32
    check decodeStatus(newStatus).monitor == "DP-2"

  test "monitor units and exact bounds on a secondary scaled display":
    let monitor = OverlayMonitor(id: "secondary", x: -1920, width: 1920, height: 1080,
      units: OverlayMonitorUnits.PhysicalPixels, scale: 1.5)
    var spec = OverlayWindowSpec(x: 1770, y: 930, width: 150, height: 150)
    check monitor.nativeSize(100, 100) == (150'i32, 150'i32)
    check selectMonitor([monitor], "secondary").x == -1920
    check selectMonitor([monitor], "other").id.len == 0
    check monitor.overlayFits(spec)
    inc spec.x
    check not monitor.overlayFits(spec)
    spec.x = high(int32)
    check not monitor.overlayFits(spec)
    let wayland = OverlayMonitor(units: OverlayMonitorUnits.LogicalCoordinates, scale: 1.5)
    check wayland.nativeSize(100, 100) == (100'i32, 100'i32)

  test "a native panel is independent of the parent size and owns nested floaters":
    var state: LayoutState
    state.beginFrame(Viewport)
    let owner = widgetId("external")
    let popup = widgetId("nested")
    let anchor = widgetId("inner")
    let primary = state.fixed("main", 90, 30)
    let contents = column([state.fixed("inner", 80, 50), state.fixed("bottom", 80, 150)])
    let nativeLayer = LayerSpec[string](key: owner, panelId: widgetId("panel"),
      node: contents, modal: true, presentation: externalOverlay("secondary", 100, 90))
    let childLayer = LayerSpec[string](key: popup, node: state.fixed("choice", 40, 40),
      anchor: anchor, anchorPoint: AttachBottomLeft, point: AttachTopLeft, z: 1)
    let placed = state.resolve(primary, [nativeLayer, childLayer])
    let panel = state.layerPanel(owner).get
    check panel.x < 0
    check panel.h == 200
    check state.layerPanel(popup).get.x == panel.x
    check state.surfaceOf(widgetId("choice")) == owner
    check state.surfaceOf(widgetId("main")) == WidgetId()
    check state.occluded(widgetId("main"), 10, 10)
    check not state.occluded(anchor, panel.x + 10, 10)
    check placed[anchor].bounds.x == panel.x
    check state.externalLayers[0].presentation.x == 100

  test "window configuration and pixels cross the versioned transport":
    let spec = OverlayWindowSpec(monitor: "DP-2", title: "External popover",
      x: 123, y: 456, width: 2, height: 2, requireExact: true,
      drag: OverlayDragArea(left: 6, top: 6, right: 60, height: 30))
    var decoder: FrameDecoder
    let packet = command(spec)
    decoder.feed(packet.toOpenArray(0, 5))
    check decoder.tryTake().isNone
    decoder.feed(packet.toOpenArray(6, packet.high))
    check decoder.tryTake().get.decodeSpec() == spec
    let pixels = [255'u8, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 1, 2, 3, 255]
    decoder.feed(framePacket(2, 2, pixels))
    check decoder.tryTake().get.decodePixels().pixels == @pixels
    decoder.feed(framePacket(3, 2, pixels))
    expect StreamError: discard decoder.tryTake().get.decodePixels()
    let flat = newSeq[byte](640 * 480 * 4)
    let compressed = framePacket(640, 480, flat)
    check compressed.len < 1024
    decoder.feed(compressed)
    check decoder.tryTake().get.decodePixels().pixels == flat

  test "native dock chrome leaves toolbar buttons clickable beside the drag area":
    var spec = OverlayWindowSpec(resizable: true,
      drag: OverlayDragArea(left: 6, top: 6, right: 134, height: 30))
    check spec.overlayHitTest(20, 20, 430, 310) == HITTEST_DRAGGABLE
    check spec.overlayHitTest(390, 20, 430, 310) == HITTEST_NORMAL
    check spec.overlayHitTest(428, 308, 430, 310) == HITTEST_RESIZE_BOTTOMRIGHT
    check spec.overlayHitTest(25, 309, 430, 310) == HITTEST_RESIZE_BOTTOM
    check spec.overlayHitTest(20, 20, 110, 90) == HITTEST_NORMAL
    spec.fullscreen = true
    check spec.overlayHitTest(20, 20, 430, 310) == HITTEST_NORMAL
    check spec.overlayHitTest(428, 308, 430, 310) == HITTEST_NORMAL

  test "native window actions cross the versioned transport":
    var decoder: FrameDecoder
    for action in ["minimize", "fullscreen"]:
      decoder.feed(windowActionPacket(action))
      let message = decoder.tryTake().get
      check message.kind == MessageKind.WindowAction
      check decodeWindowAction(message) == action

  test "child pointer and keyboard activate only the child widget":
    var widgets: WidgetUi = newWidgetUi()
    widgets.theme = darkWidgets()
    let key = widgetId("separate-popover")
    let child = widgetId("child-choice")
    let parent = widgetId("parent-choice")
    var childHits, parentHits: int
    proc body(): WidgetNode =
      let content = Button(child, "Child"):
        event Pressed: inc childHits
      widgets.popover(key, WidgetId(), content,
        presentation = externalOverlay("DP-1", 80, 90))
      result = Button(parent, "Parent"):
        event Pressed: inc parentHits
    proc frame(input: WidgetInput; surface = WidgetId()) =
      widgets.externalOverlays.inputSurface = surface
      widgets.externalOverlays.keyboardSurface = surface
      widgets.routeInput(input)
      widgets.beginWidgets(Viewport, Viewport, input)
      let root = widgets.gui.build: body()
      widgets.gui.resolveOnly(root)

    frame(WidgetInput())
    let bounds = widgets.gui.widgetBounds(child).get
    let point = vec2(bounds.x + 3, bounds.y + 3)
    frame(WidgetInput(pointer: point, pressed: some(point), pressedButton: PointerButton.Left, held: true), key)
    frame(WidgetInput(pointer: point, pointerReleased: some(point), releasedButton: PointerButton.Left), key)
    check childHits == 1
    check parentHits == 0
    check widgets.gui.focusedId == child
    frame(WidgetInput(pointer: point, keys: @[Enter()]), key)
    check childHits == 2
    check parentHits == 0

  test "a popover anchored in an external surface is its own external layer":
    var state: LayoutState
    state.beginFrame(Viewport)
    let owner = widgetId("external")
    let popup = widgetId("nested-pop")
    let anchor = widgetId("inner")
    let primary = state.fixed("main", 90, 30)
    let contents = column([state.fixed("inner", 80, 50), state.fixed("bottom", 80, 150)])
    let nativeLayer = LayerSpec[string](key: owner, panelId: widgetId("panel"),
      node: contents, modal: true, presentation: externalOverlay("secondary", 100, 90))
    let popLayer = LayerSpec[string](key: popup, node: state.fixed("choice", 40, 40),
      anchor: anchor, anchorPoint: AttachBottomLeft, point: AttachTopLeft,
      offsetY: 4, z: 200, presentation: externalOverlay())
    discard state.resolve(primary, [nativeLayer, popLayer])
    check state.externalLayers.len == 2
    let entry = state.externalLayers[1]
    check entry.key == popup
    check entry.surface == owner
    # anchor bottom (50) + offset (4), relative to the surface panel origin
    check entry.parentPosition == vec2(0, 54)
    check entry.panel.x < -8192

  test "an external form dialog yields its values to the parent on submit":
    var widgets: WidgetUi = newWidgetUi()
    widgets.theme = darkWidgets()
    widgets.externalOverlays.enabled = true
    let key = widgetId("form-dialog")
    let field = widgetId("form/name")
    let combo = widgetId("form/combo")
    let popKey = childId("form/combo", "pop")
    let option = childId("form/combo", "1")
    let submit = widgetId("form/submit")
    var name = watched("")
    var choice = 0
    var submitHits, seenSubmit = 0
    var submitted = ""
    proc body(): WidgetNode =
      let text = name.bound(v): TextField(widgetId("form/name"), v,
        "Name", width = 160)
      let comboNode = ComboBox(combo, "form/combo",
        ["Alpha", "Beta", "Gamma"], choice, width = 160)
      let submitBtn = Button(submit, "Submit"):
        event Pressed: inc submitHits
      if submitHits > seenSubmit:
        seenSubmit = submitHits
        submitted = name.value & "/" & ["Alpha", "Beta", "Gamma"][choice]
      widgets.popover(key, WidgetId(),
        column([text, comboNode, submitBtn], gap = 6'px),
        presentation = externalOverlay("DP-1", 80, 90), title = "Form")
      result = Label("parent")
    proc frame(input: WidgetInput; surface = WidgetId()) =
      widgets.externalOverlays.inputSurface = surface
      widgets.externalOverlays.keyboardSurface = surface
      widgets.routeInput(input)
      widgets.beginWidgets(Viewport, Viewport, input)
      let root = widgets.gui.build: body()
      widgets.gui.resolveOnly(root)
    proc click(id: WidgetId; surface: WidgetId) =
      let b = widgets.gui.widgetBounds(id).get
      let point = vec2(b.x + 3, b.y + 3)
      frame(WidgetInput(pointer: point, pressed: some(point),
        pressedButton: PointerButton.Left, held: true), surface)
      frame(WidgetInput(pointer: point, pointerReleased: some(point),
        releasedButton: PointerButton.Left), surface)

    frame(WidgetInput(), key)
    # type into the field; the watched value lives in the parent
    click(field, key)
    for ch in "Ada":
      frame(WidgetInput(keys: @[Text(text: $ch)]), key)
    frame(WidgetInput(), key)
    check name.value == "Ada"
    # open the ComboBox: its dropdown becomes its own external layer
    click(combo, key)
    frame(WidgetInput(), popKey)
    var nestedFound = false
    var popEntry: ExternalLayer
    for layer in widgets.gui.runtime.layout.externalLayers:
      if layer.key == popKey and layer.surface == key and
          layer.presentation.external and layer.presentation.relative:
        nestedFound = true
        popEntry = layer
    check nestedFound
    # dropdown sits below the combo, at the combo's left edge, in
    # dialog-panel-local coordinates
    let dialogPanel = widgets.gui.layerPanel(key).get
    let comboBounds = widgets.gui.widgetBounds(combo).get
    check abs(popEntry.parentPosition.x - (comboBounds.x - dialogPanel.x)) < 0.5
    check abs(popEntry.parentPosition.y -
      (comboBounds.y - dialogPanel.y + comboBounds.h + 4)) < 0.5
    # pick "Beta" in the dropdown window; choice yields to the parent var
    click(option, popKey)
    check choice == 1
    check submitted == ""
    # submitting in the dialog window yields both values to the parent
    click(submit, key)
    check submitted == "Ada/Beta"

  test "combo popover in an external modal sits below the combo":
    var widgets: WidgetUi = newWidgetUi()
    widgets.theme = darkWidgets()
    widgets.externalOverlays.enabled = true
    let dialogKey = widgetId("member-dialog")
    let combo = widgetId("form/role")
    let popKey = childId("form/role", "pop")
    var role = 0
    var dummy = 0
    proc body(): WidgetNode =
      let roleCombo = ComboBox(combo, "form/role",
        ["Engineer", "Designer", "Product manager", "Support", "Contractor"], role)
      let teamCombo = ComboBox(widgetId("form/team"), "form/team",
        ["Platform", "Renderer"], role)
      let okBtn = Button(widgetId("dlg/ok"), "OK"):
        event Pressed: inc dummy
      let bodyNodes = @[row([Labeled("Role", roleCombo),
                             Labeled("Team", teamCombo)], gap = 12'px, align = AlignStart)]
      handleEvents:
        event DialogDismissed(e): discard e.reason
        discard Modal("member-dialog", "Add team member", bodyNodes,
          [okBtn], width = 760, presentation = externalOverlay("DP-1", 80, 90))
      result = Label("parent")
    proc frame(input: WidgetInput; surface = WidgetId()) =
      widgets.externalOverlays.inputSurface = surface
      widgets.externalOverlays.keyboardSurface = surface
      widgets.routeInput(input)
      widgets.beginWidgets(Viewport, Viewport, input)
      let root = widgets.gui.build: body()
      widgets.gui.resolveOnly(root)
    proc click(id: WidgetId; surface: WidgetId) =
      let b = widgets.gui.widgetBounds(id).get
      let point = vec2(b.x + 3, b.y + 3)
      frame(WidgetInput(pointer: point, pressed: some(point),
        pressedButton: PointerButton.Left, held: true), surface)
      frame(WidgetInput(pointer: point, pointerReleased: some(point),
        releasedButton: PointerButton.Left), surface)

    frame(WidgetInput(), dialogKey)
    click(combo, dialogKey)
    frame(WidgetInput(), popKey)
    var popEntry: ExternalLayer
    var found = false
    for layer in widgets.gui.runtime.layout.externalLayers:
      if layer.key == popKey:
        popEntry = layer
        found = true
    let dialogPanel = widgets.gui.layerPanel(dialogKey).get
    let comboBounds = widgets.gui.widgetBounds(combo).get
    check found
    check popEntry.surface == dialogKey
    check abs(popEntry.parentPosition.x - (comboBounds.x - dialogPanel.x)) < 0.5
    check abs(popEntry.parentPosition.y -
      (comboBounds.y - dialogPanel.y + comboBounds.h + 4)) < 0.5

  test "backdrop dismissal is ignored when focus returned to anchor surface":
    proc scenario(keyboardBack: bool): tuple[entry: ExternalOverlayEntry, dismissed: string, placement: OverlayPlacement] =
      var widgets: WidgetUi = newWidgetUi()
      widgets.theme = darkWidgets()
      widgets.externalOverlays.enabled = true
      let dialogKey = widgetId("member-dialog")
      let popKey = widgetId("form/role/pop")
      widgets.gui.runtime.layout.externalLayers = @[
        ExternalLayer(key: popKey, surface: dialogKey)]
      let dead = OverlayProcess(status: OverlayStatus(placement: OverlayPlacement.Closed),
        dismissReason: "backdrop")
      let entry = ExternalOverlayEntry(process: dead,
        status: OverlayStatus(placement: OverlayPlacement.Pending))
      widgets.externalOverlays.entries[popKey] = entry
      widgets.externalOverlays.keyboardSurface =
        if keyboardBack: dialogKey else: WidgetId()
      var input: WidgetInput
      discard widgets.pollExternalOverlays(input)
      result = (entry, entry.dismissed, entry.status.placement)
    let kept = scenario(true)
    check kept.dismissed == ""
    check kept.entry.process == nil
    check kept.placement == OverlayPlacement.Pending
    let gone = scenario(false)
    check gone.dismissed == "backdrop"
    check gone.placement == OverlayPlacement.Closed
  when defined(linux):
    test "dock zone menu spec docks below the docktab button in an undocked pane":
      let monitors = overlayMonitors()
      block skipNoMonitors:
        if monitors.len == 0: break skipNoMonitors
        doAssert initEllipseVideo(), $getError()
        defer: sdl3.quit()
        let logPath = "/tmp/fake-overlay-spec.log"
        removeFile(logPath)
        let helperPath = currentSourcePath.parentDir / "fakeOverlayHelper.py"
        discard execCmdEx("chmod +x " & helperPath)
        putEnv("ELLIPSE_OVERLAY_HELPER", helperPath)
        putEnv("FAKE_OVERLAY_LOG", logPath)
        var widgets: WidgetUi = newWidgetUi()
        widgets.theme = darkWidgets()
        widgets.externalOverlays.enabled = true
        let parentWindow = createWindow("zone-menu parent", 1280, 720, WINDOW_HIDDEN)
        doAssert parentWindow != nil, $getError()
        defer: destroyWindow(parentWindow)
        widgets.externalOverlays.parentWindow = parentWindow
        let artist = createArtist2D(nil, vec2(1280, 720))
        defer: artist.close()
        let assets = currentSourcePath.parentDir.parentDir / "assets" / "fonts"
        widgets.font = artist.loadWidgetFontData(
          readFile(assets / "inter" / "Inter-Regular.ttf"),
          [readFile(assets / "dejavu" / "DejaVuSans-Symbols.ttf")],
          icons = [readFile(assets / "lucide" / "lucide.ttf")])
        let view = rect(0, 0, 1280, 720)
        proc body(): WidgetNode =
          var dockNode: WidgetNode
          handleEvents:
            event DockPaneClosed(e): discard e.id
            dockNode = Dock("main", gap = 8'px, radius = 12'f32):
              left "explorer", "Explorer", 280'px:
                Label("Explorer body")
              center "canvas", "Canvas":
                Label("Canvas body")
          result = dockNode
        proc frame(input: WidgetInput; surface = WidgetId()) =
          var inp = input
          discard widgets.pollExternalOverlays(inp)
          widgets.externalOverlays.inputSurface = surface
          widgets.externalOverlays.keyboardSurface = surface
          widgets.routeInput(input)
          widgets.beginWidgets(view, view, input)
          let root = widgets.gui.build: body()
          widgets.gui.resolveOnly(root)
          widgets.renderExternalOverlays(artist, parentWindow)
          sleep(3)  # fake-helper pipes flush asynchronously
        proc click(id: WidgetId; surface: WidgetId) =
          let b = widgets.gui.widgetBounds(id).get
          let point = vec2(b.x + 3, b.y + 3)
          frame(WidgetInput(pointer: point, pressed: some(point),
            pressedButton: PointerButton.Left, held: true), surface)
          frame(WidgetInput(pointer: point, pointerReleased: some(point),
            releasedButton: PointerButton.Left), surface)
        frame(WidgetInput())
        frame(WidgetInput())
        click(widgetId("main/undock/explorer"), WidgetId())
        let floatKey = widgetId("main/float/explorer")
        for i in 0 ..< 60:
          frame(WidgetInput(pointer: vec2(-1, -1)), floatKey)
          if widgets.gui.layerPanel(floatKey).get.wh == vec2(430, 310): break
        let resized = widgets.gui.layerPanel(floatKey).get
        check resized.wh == vec2(430, 310)
        # Simulate the user having dragged the Explorer window to
        # (700, 300) on its monitor: the menu must dock to the button's
        # actual window position, not the requested spec position.
        let floatPid = widgets.externalOverlays.entries[floatKey].process.pid
        check floatPid > 0
        let mon = widgets.externalOverlays.entries[floatKey].monitor
        widgets.externalOverlays.swayTree = %* {"type": "root", "nodes": [{"type": "output", "name": mon.id, "nodes": [], "floating_nodes": [{"pid": floatPid, "name": "Explorer", "visible": true, "shell": "xdg_shell", "rect": {"x": mon.x + 700, "y": mon.y + 300, "width": 352, "height": 252}, "window_rect": {"x": 0, "y": 0, "width": 352, "height": 252}}]}]}
        widgets.externalOverlays.swayTreeFrame = widgets.gui.frameIndex + 1
        click(widgetId("main/docktab/explorer"), floatKey)
        let menuKey = widgetId("main/zonemenu/explorer")
        for i in 0 ..< 24:
          frame(WidgetInput(pointer: vec2(-1, -1)), menuKey)
        var parentPos: Vec2
        var menuPanelW = 0'f32
        var haveParentPos = false
        for layer in widgets.gui.runtime.layout.externalLayers:
          if layer.key == menuKey:
            parentPos = layer.parentPosition
            menuPanelW = layer.panel.w
            haveParentPos = true
            check layer.surface == floatKey
        check haveParentPos
        var floatSpecs, menuSpecs: seq[JsonNode]
        for line in readFile(logPath).splitLines():
          if line.len == 0: continue
          let spec = parseJson(line)
          if not spec.hasKey("monitor"): continue
          if spec{"windowed"}.getBool: floatSpecs.add spec
          elif spec{"title"}.getStr.len == 0: menuSpecs.add spec
        widgets.externalOverlays.closeOverlays(artist)
        require floatSpecs.len > 0
        require menuSpecs.len > 0
        for spec in floatSpecs:
          check spec{"x"}.getInt == floatSpecs[0]{"x"}.getInt
          check spec{"y"}.getInt == floatSpecs[0]{"y"}.getInt
          check spec{"width"}.getInt == floatSpecs[0]{"width"}.getInt
          check spec{"height"}.getInt == floatSpecs[0]{"height"}.getInt
        let floatSpec = floatSpecs[^1]
        for menuSpec in menuSpecs:
          # every spec docks below the docktab button: either at the
          # requested spec origin or at the surface window's actual
          # (dragged) geometry
          let viaSpec = abs(menuSpec{"x"}.getInt -
            (floatSpec{"x"}.getInt + int32(parentPos.x))) <= 1 and
            abs(menuSpec{"y"}.getInt -
            (floatSpec{"y"}.getInt + int32(parentPos.y))) <= 1
          let viaGeo = abs(menuSpec{"x"}.getInt - (700 + int32(parentPos.x))) <= 1 and
            abs(menuSpec{"y"}.getInt - (300 + int32(parentPos.y))) <= 1
          check viaSpec or viaGeo
        var sawGeoSpec = false
        for menuSpec in menuSpecs:
          if abs(menuSpec{"x"}.getInt - (700 + int32(parentPos.x))) <= 1 and
              abs(menuSpec{"y"}.getInt - (300 + int32(parentPos.y))) <= 1:
            sawGeoSpec = true
        check sawGeoSpec
        check abs(menuSpecs[^1]{"width"}.getInt - int32(menuPanelW)) <= 1
    test "external dialog keeps its placed position instead of following the parent":
      let monitors = overlayMonitors()
      block skipNoMonitors:
        if monitors.len == 0: break skipNoMonitors
        doAssert initEllipseVideo(offscreen = true), $getError()
        defer: sdl3.quit()
        let logPath = "/tmp/fake-overlay-spec.log"
        removeFile(logPath)
        let helperPath = currentSourcePath.parentDir / "fakeOverlayHelper.py"
        discard execCmdEx("chmod +x " & helperPath)
        putEnv("ELLIPSE_OVERLAY_HELPER", helperPath)
        putEnv("FAKE_OVERLAY_LOG", logPath)
        var widgets: WidgetUi = newWidgetUi()
        widgets.theme = darkWidgets()
        widgets.externalOverlays.enabled = true
        let artist = createArtist2D(nil, vec2(1280, 720))
        defer: artist.close()
        let assets = currentSourcePath.parentDir.parentDir / "assets" / "fonts"
        widgets.font = artist.loadWidgetFontData(
          readFile(assets / "inter" / "Inter-Regular.ttf"),
          [readFile(assets / "dejavu" / "DejaVuSans-Symbols.ttf")],
          icons = [readFile(assets / "lucide" / "lucide.ttf")])
        let view = rect(0, 0, 1280, 720)
        let dialogKey = widgetId("member-dialog")
        let combo = widgetId("form/role")
        let popKey = childId("form/role", "pop")
        var role = 0
        var dummy = 0
        proc body(): WidgetNode =
          let roleCombo = ComboBox(combo, "form/role",
            ["Engineer", "Designer"], role)
          let okBtn = Button(widgetId("dlg/ok"), "OK"):
            event Pressed: inc dummy
          let bodyNodes = @[Labeled("Role", roleCombo)]
          handleEvents:
            event DialogDismissed(e): discard e.reason
            discard Modal("member-dialog", "Add team member", bodyNodes,
              [okBtn], width = 760, presentation = externalOverlay())
          result = Label("parent")
        proc frame(input: WidgetInput; surface = WidgetId()) =
          widgets.externalOverlays.inputSurface = surface
          widgets.externalOverlays.keyboardSurface = surface
          widgets.routeInput(input)
          widgets.beginWidgets(view, view, input)
          let root = widgets.gui.build: body()
          widgets.gui.resolveOnly(root)
          var inp = input
          discard widgets.pollExternalOverlays(inp)
          widgets.renderExternalOverlays(artist, nil)
          sleep(3)  # fake-helper pipes flush asynchronously
        proc click(id: WidgetId; surface: WidgetId) =
          let b = widgets.gui.widgetBounds(id).get
          let point = vec2(b.x + 3, b.y + 3)
          frame(WidgetInput(pointer: point, pressed: some(point),
            pressedButton: PointerButton.Left, held: true), surface)
          frame(WidgetInput(pointer: point, pointerReleased: some(point),
            releasedButton: PointerButton.Left), surface)
        let centeredX = (monitors[0].width - 760) div 2
        if centeredX == 100: break skipNoMonitors
        widgets.externalOverlays.entries[dialogKey] = ExternalOverlayEntry(
          status: OverlayStatus(placement: OverlayPlacement.Positioned),
          monitor: monitors[0],
          spec: OverlayWindowSpec(monitor: monitors[0].id,
            title: "Add team member", x: 100, y: 400, width: 760,
            height: 201, modal: true),
          configured: true)
        for i in 0 ..< 6:
          frame(WidgetInput())
        click(combo, dialogKey)
        for i in 0 ..< 24:
          frame(WidgetInput(pointer: vec2(-1, -1)), popKey)
        var parentPos: Vec2
        var haveParentPos = false
        for layer in widgets.gui.runtime.layout.externalLayers:
          if layer.key == popKey:
            parentPos = layer.parentPosition
            haveParentPos = true
        check haveParentPos
        var dialogSpecs, popSpecs: seq[JsonNode]
        for line in readFile(logPath).splitLines():
          if line.len == 0: continue
          let spec = parseJson(line)
          if not spec.hasKey("monitor"): continue
          if spec{"modal"}.getBool: dialogSpecs.add spec
          else: popSpecs.add spec
        widgets.externalOverlays.closeOverlays(artist)
        require dialogSpecs.len > 0
        for spec in dialogSpecs:
          check spec{"x"}.getInt == 100
          check spec{"y"}.getInt == 400
        require popSpecs.len > 0
        for popSpec in popSpecs:
          check abs(popSpec{"x"}.getInt - (100 + int32(parentPos.x))) <= 1
          check abs(popSpec{"y"}.getInt - (400 + int32(parentPos.y))) <= 1
    test "combo popover window spec docks below the combo in an external dialog":
      let monitors = overlayMonitors()
      block skipNoMonitors:
        if monitors.len == 0: break skipNoMonitors
        doAssert initEllipseVideo(offscreen = true), $getError()
        defer: sdl3.quit()
        let logPath = "/tmp/fake-overlay-spec.log"
        removeFile(logPath)
        let helperPath = currentSourcePath.parentDir / "fakeOverlayHelper.py"
        discard execCmdEx("chmod +x " & helperPath)
        putEnv("ELLIPSE_OVERLAY_HELPER", helperPath)
        putEnv("FAKE_OVERLAY_LOG", logPath)
        var widgets: WidgetUi = newWidgetUi()
        widgets.theme = darkWidgets()
        widgets.externalOverlays.enabled = true
        let artist = createArtist2D(nil, vec2(1280, 720))
        defer: artist.close()
        let assets = currentSourcePath.parentDir.parentDir / "assets" / "fonts"
        widgets.font = artist.loadWidgetFontData(
          readFile(assets / "inter" / "Inter-Regular.ttf"),
          [readFile(assets / "dejavu" / "DejaVuSans-Symbols.ttf")],
          icons = [readFile(assets / "lucide" / "lucide.ttf")])
        let view = rect(0, 0, 1280, 720)
        let dialogKey = widgetId("member-dialog")
        let combo = widgetId("form/role")
        let popKey = childId("form/role", "pop")
        var role = 0
        var dummy = 0
        let monitorId = monitors[0].id
        proc body(): WidgetNode =
          let roleCombo = ComboBox(combo, "form/role",
            ["Engineer", "Designer", "Product manager"], role)
          let okBtn = Button(widgetId("dlg/ok"), "OK"):
            event Pressed: inc dummy
          let bodyNodes = @[Labeled("Role", roleCombo)]
          handleEvents:
            event DialogDismissed(e): discard e.reason
            discard Modal("member-dialog", "Add team member", bodyNodes,
              [okBtn], header = DialogHeader(enabled: true, fullscreen: true),
              width = 760, presentation = externalOverlay(monitorId, 80, 90))
          result = Label("parent")
        proc frame(input: WidgetInput; surface = WidgetId()) =
          widgets.externalOverlays.inputSurface = surface
          widgets.externalOverlays.keyboardSurface = surface
          widgets.routeInput(input)
          widgets.beginWidgets(view, view, input)
          let root = widgets.gui.build: body()
          widgets.gui.resolveOnly(root)
          var inp = input
          discard widgets.pollExternalOverlays(inp)
          widgets.renderExternalOverlays(artist, nil)
          sleep(3)  # fake-helper pipes flush asynchronously
        proc click(id: WidgetId; surface: WidgetId) =
          let b = widgets.gui.widgetBounds(id).get
          let point = vec2(b.x + 3, b.y + 3)
          frame(WidgetInput(pointer: point, pressed: some(point),
            pressedButton: PointerButton.Left, held: true), surface)
          frame(WidgetInput(pointer: point, pointerReleased: some(point),
            releasedButton: PointerButton.Left), surface)
        frame(WidgetInput())
        frame(WidgetInput())
        click(combo, dialogKey)
        for i in 0 ..< 24:
          frame(WidgetInput(pointer: vec2(-1, -1)), popKey)
        var parentPos: Vec2
        var haveParentPos = false
        for layer in widgets.gui.runtime.layout.externalLayers:
          if layer.key == popKey:
            parentPos = layer.parentPosition
            haveParentPos = true
        check haveParentPos
        var dialogSpecs, popSpecs: seq[JsonNode]
        for line in readFile(logPath).splitLines():
          if line.len == 0: continue
          let spec = parseJson(line)
          if not spec.hasKey("monitor"): continue
          if spec{"modal"}.getBool: dialogSpecs.add spec
          else: popSpecs.add spec
        let comboW = widgets.gui.widgetBounds(combo).get.w
        require dialogSpecs.len > 0
        require popSpecs.len > 0
        let dialogSpec = dialogSpecs[^1]
        check dialogSpec{"x"}.getInt == 80
        check dialogSpec{"y"}.getInt == 90
        for popSpec in popSpecs:
          check abs(popSpec{"x"}.getInt - (dialogSpec{"x"}.getInt + int32(parentPos.x))) <= 1
          check abs(popSpec{"y"}.getInt - (dialogSpec{"y"}.getInt + int32(parentPos.y))) <= 1
          check abs(popSpec{"width"}.getInt - int32(comboW)) <= 1
        # Fullscreen: the dialog window resizes to the full monitor and the
        # panel re-lays out at that size (no SDL fullscreen texture stretch)
        removeFile(logPath)
        click(widgetId("member-dialog/fullscreen"), dialogKey)
        for i in 0 ..< 8:
          frame(WidgetInput(pointer: vec2(-1, -1)), dialogKey)
        check widgets.dialogs[dialogKey].full
        click(combo, dialogKey)
        for i in 0 ..< 24:
          frame(WidgetInput(pointer: vec2(-1, -1)), popKey)
        var parentPos2: Vec2
        var haveParentPos2 = false
        for layer in widgets.gui.runtime.layout.externalLayers:
          if layer.key == popKey:
            parentPos2 = layer.parentPosition
            haveParentPos2 = true
        check haveParentPos2
        let comboW2 = widgets.gui.widgetBounds(combo).get.w
        var dialogSpecs2, popSpecs2: seq[JsonNode]
        var sawWindowAction = false
        for line in readFile(logPath).splitLines():
          if line.len == 0: continue
          let spec = parseJson(line)
          if spec.hasKey("windowAction"):
            sawWindowAction = true
            continue
          if not spec.hasKey("monitor"): continue
          if spec{"modal"}.getBool: dialogSpecs2.add spec
          else: popSpecs2.add spec
        widgets.externalOverlays.closeOverlays(artist)
        check dialogSpec{"drag", "height"}.getInt > 0
        check not sawWindowAction
        require dialogSpecs2.len > 0
        require popSpecs2.len > 0
        let dialogSpec2 = dialogSpecs2[^1]
        check dialogSpec2{"fullscreen"}.getBool
        let area = monitors[0].workArea()
        check dialogSpec2{"x"}.getInt == area.x
        check dialogSpec2{"y"}.getInt == area.y
        check dialogSpec2{"width"}.getInt == area.w
        check dialogSpec2{"height"}.getInt == area.h
        for popSpec in popSpecs2:
          check abs(popSpec{"x"}.getInt - (area.x + int32(parentPos2.x))) <= 1
          check abs(popSpec{"y"}.getInt - (area.y + int32(parentPos2.y))) <= 1
          check abs(popSpec{"width"}.getInt - int32(comboW2)) <= 1
