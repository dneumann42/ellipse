import std/[tables]
import ./state
import ../../ui/widgets
import ../../drawing/artist2d
import ../../appdata/applicationData

proc ellipse_owl_abi_version*(): cint {.exportc, dynlib.} =
  abiVersion

proc ellipse_last_error*(app: pointer): cstring {.exportc, dynlib.} =
  discard app
  retText(abiLastError)

proc ellipse_clear_error*(app: pointer) {.exportc, dynlib.} =
  discard app
  abiLastError = ""

proc ellipse_app_new*(appId: cstring; title: cstring; width: cint;
                      height: cint; flags: cint): pointer {.exportc, dynlib.} =
  try:
    let h = newOwlHost(cs(appId), cs(title), float32(width), float32(height))
    discard flags # bit0 (layer shell) reserved; plain window in v1
    result = registerHost(h)
  except CatchableError as e:
    abiLastError = e.msg
    result = nil

proc ellipse_app_new_full*(appId: cstring; title: cstring;
    width: cint; height: cint;
    layerEnabled: cint; edge: cint; level: cint;
    thickness: cint; length: cint; exclusive: cint;
    marginStart: cint; marginEnd: cint; anchorEnd: cint;
    keyboard: cint; namespace: cstring; output: cstring;
    transparent: cint;
    primaryFont: cstring; iconFont: cstring;
    boldFont: cstring; deferAttach: cint): pointer {.exportc, dynlib.} =
  ## Edge 0=top 1=bottom 2=left 3=right; level 0=bg 1=bottom 2=top 3=overlay;
  ## keyboard 0=none 1=exclusive 2=on-demand; exclusive -1 = thickness.
  try:
    let layer = LayerConfig(enabled: layerEnabled != 0,
      edge: cast[Edge](max(0, min(3, int(edge)))),
      level: cast[LayerLevel](max(0, min(3, int(level)))),
      thickness: thickness, length: length, exclusive: exclusive,
      margin: marginStart, marginEnd: marginEnd,
      anchorEnd: anchorEnd != 0,
      keyboard: cast[KeyboardMode](max(0, min(2, int(keyboard)))),
      namespace: cs(namespace), output: cs(output),
      transparent: transparent != 0, deferAttach: deferAttach != 0)
    let h = newOwlHost(cs(appId), cs(title), float32(width),
      float32(height), layer, cs(primaryFont), cs(iconFont),
      cs(boldFont))
    result = registerHost(h)
  except CatchableError as e:
    abiLastError = e.msg
    result = nil

proc ellipse_app_attach_layer*(app: pointer): cint {.exportc, dynlib.} =
  ## Call after the compositor binds its layer-shell global (river WM).
  guarded(app):
    result = if hostOf(app).app.attachPendingLayer(): 1 else: 0

proc ellipse_app_request_layer_size*(app: pointer; width: cint;
                                     height: cint): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).app.requestAppLayerSize(width, height): 1 else: 0

proc ellipse_texture_from_rgba*(app: pointer; width: cint; height: cint;
                                data: pointer;
                                count: int64): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    if h.headless:
      raise newException(ValueError, "ellipse: textures need a windowed app")
    if data.isNil or count != int64(int(width) * int(height) * 4):
      raise newException(ValueError,
        "ellipse: texture pixel count must be width*height*4")
    let src = cast[ptr UncheckedArray[uint8]](data)
    var pixels = newSeq[uint8](int(count))
    for i in 0 ..< int(count):
      pixels[i] = src[i]
    let tex = h.app.artist2D.createTexture(int(width), int(height), pixels)
    inc s.nextTexture
    s.textures[s.nextTexture] = tex
    result = cast[pointer](s.nextTexture)

proc ellipse_app_new_headless*(title: cstring; width: cint;
                               height: cint): pointer {.exportc, dynlib.} =
  discard title
  try:
    let h = newOwlHostHeadless(float32(width), float32(height))
    result = registerHost(h)
  except CatchableError as e:
    abiLastError = e.msg
    result = nil

proc ellipse_app_free*(app: pointer) {.exportc, dynlib.} =
  if app.isNil: return
  try:
    var h = hostOf(app)
    unregisterHost(h)
    h.destroyHost()
  except CatchableError as e:
    abiLastError = e.msg

proc ellipse_app_poll*(app: pointer; timeoutMs: cint): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    discard stateOf(h)
    if h.pollFrame(timeoutMs):
      let s = stateOf(h)
      ## Owl rebuilds every frame; cached regions must rerun or their
      ## placeholder loses preferred size when beginFrame clears it.
      h.ui.gui.invalidateAll()
      s.frames = @[Frame(kind: FrameKind.Root)]
      s.spacerCount = 0
      result = 1
    else:
      result = 0

proc ellipse_app_present*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    if not h.building:
      raise newException(ValueError, "ellipse: present without poll")
    if s.frames.len != 1:
      h.abortFrame()
      raise newException(ValueError,
        "ellipse: unbalanced containers at present (" &
        $s.frames.len & " frames open)")
    let root = h.singleOrColumn(s.frames[0].nodes)
    s.frames = @[]
    s.nodes.clear()
    h.presentFrame(root)
    result = 1

proc ellipse_app_abort_frame*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    stateOf(h).frames = @[]
    h.abortFrame()
    result = 1

proc ellipse_app_should_quit*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).quit or hostOf(app).simQuit: 1 else: 0

proc ellipse_app_request_quit*(app: pointer) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.quit = true
    h.simQuit = true

proc ellipse_app_set_title*(app: pointer; title: cstring) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    if not h.headless:
      discard setWindowTitle(h.app, cs(title))

proc ellipse_app_width*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(hostOf(app).viewportW)

proc ellipse_app_height*(app: pointer): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(hostOf(app).viewportH)

proc ellipse_app_invalidate_all*(app: pointer) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.ui.gui.invalidateAll()
    h.ui.gui.requestFrame()

proc ellipse_app_damage_all*(app: pointer) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).ui.gui.damageAll()

proc ellipse_app_request_frame*(app: pointer) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).ui.gui.requestFrame()

proc ellipse_app_frame_wanted*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).ui.gui.frameWanted(): 1 else: 0

proc ellipse_app_set_debug*(app: pointer; on: cint) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).ui.gui.debug = on != 0

proc ellipse_theme_color*(app: pointer; field: cint): uint32 {.exportc, dynlib.} =
  guarded(app):
    let t = hostOf(app).ui.theme
    let c = case int(field)
      of 1: t.panel
      of 2: t.field
      of 3: t.border
      of 4: t.text
      of 5: t.muted
      of 6: t.accent
      of 7: t.onAccent
      of 8: t.danger
      else: t.background
    result = packColor(c)

proc ellipse_theme_set*(app: pointer; mode: cint) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    case int(mode)
    of 1: h.ui.theme = lightThemeAbi()
    of 2:
      h.ui.theme = if systemThemeIsLight(): lightThemeAbi() else: darkWidgets()
    else:
      h.ui.theme = darkWidgets()
    h.ui.gui.invalidateAll()
    h.ui.gui.damageAll()
    h.ui.gui.requestFrame()

proc ellipse_theme_set_colors*(app: pointer;
    background: uint32; panel: uint32; field: uint32;
    border: uint32; text: uint32; muted: uint32;
    accent: uint32; onAccent: uint32; danger: uint32) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    discard stateOf(h)
    h.ui.theme.background = packedColor(background)
    h.ui.theme.panel = packedColor(panel)
    h.ui.theme.field = packedColor(field)
    h.ui.theme.border = packedColor(border)
    h.ui.theme.text = packedColor(text)
    h.ui.theme.muted = packedColor(muted)
    h.ui.theme.accent = packedColor(accent)
    h.ui.theme.onAccent = packedColor(onAccent)
    h.ui.theme.danger = packedColor(danger)
    h.ui.gui.invalidateAll()
    h.ui.gui.damageAll()
    h.ui.gui.requestFrame()

proc ellipse_system_theme_light*(): cint {.exportc, dynlib.} =
  if systemThemeIsLight(): 1 else: 0

proc ellipse_set_clipboard*(text: cstring): cint {.exportc, dynlib.} =
  try:
    result = if setClipboardText(cs(text)): 1 else: 0
  except CatchableError as e:
    abiLastError = e.msg
    result = 0

proc ellipse_get_clipboard*(): cstring {.exportc, dynlib.} =
  try:
    retText(getClipboardText())
  except CatchableError as e:
    abiLastError = e.msg
    retText("")

proc ellipse_parse_color*(text: cstring): uint32 {.exportc, dynlib.} =
  try:
    let parsed = parseHexColor(cs(text))
    result = if parsed.ok: packColor(parsed.value) else: 0
  except CatchableError as e:
    abiLastError = e.msg
    result = 0

proc ellipse_color_r*(packed: uint32): cint {.exportc, dynlib.} =
  cint((packed shr 24) and 0xff)

proc ellipse_color_g*(packed: uint32): cint {.exportc, dynlib.} =
  cint((packed shr 16) and 0xff)

proc ellipse_color_b*(packed: uint32): cint {.exportc, dynlib.} =
  cint((packed shr 8) and 0xff)

proc ellipse_color_a*(packed: uint32): cint {.exportc, dynlib.} =
  cint(packed and 0xff)

proc ellipse_text_width*(app: pointer; text: cstring; size: cfloat): cfloat {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    result = cfloat(h.ui.font.textWidth(cs(text), float32(size)))

proc ellipse_has_icon*(name: cstring): cint {.exportc, dynlib.} =
  if hasIcon(cs(name)): 1 else: 0

proc ellipse_icon_codepoint*(name: cstring): cint {.exportc, dynlib.} =
  cint(uint32(iconByName(cs(name)).ord))

proc ellipse_app_data_dir*(appId: cstring): cstring {.exportc, dynlib.} =
  try:
    retText(applicationDirectory(cs(appId)))
  except CatchableError as e:
    abiLastError = e.msg
    retText("")
