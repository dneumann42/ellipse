import std/[math, options, strutils, tables]
import bumpy
import ./state
import ./builders
import ../../ui/widgets

proc ellipse_label*(app: pointer; key: cstring; text: cstring;
                    size: cfloat; height: cfloat; muted: cint): pointer {.exportc, dynlib.} =
  guarded(app):
    discard key
    let h = hostOf(app)
    checkBuild(h)
    result = h.addNode(Label(h.ui, cs(text), size = float32(size),
      height = float32(height), muted = muted != 0))

proc ellipse_badge*(app: pointer; key: cstring; text: cstring): pointer {.exportc, dynlib.} =
  guarded(app):
    discard key
    let h = hostOf(app)
    checkBuild(h)
    result = h.addNode(Badge(h.ui, cs(text)))

proc ellipse_stat_card*(app: pointer; key: cstring; label: cstring;
                        value: cstring; hint: cstring): pointer {.exportc, dynlib.} =
  guarded(app):
    discard key
    let h = hostOf(app)
    checkBuild(h)
    result = h.addNode(StatCard(h.ui, cs(label), cs(value), cs(hint)))

proc ellipse_button*(app: pointer; key: cstring; label: cstring;
                     selected: cint; enabled: cint;
                     widthU: cint; widthA: cfloat;
                     heightU: cint; heightA: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let wLen = if widthU == 0 and widthA == 0: Length() else: abiLen(widthU, widthA)
    let hLen = if heightU == 0 and heightA == 0: px(36'f32) else: abiLen(heightU, heightA)
    result = h.addNode(Button(widgetId(cs(key)), h.ui, cs(label),
      selected = selected != 0, width = wLen, height = hLen,
      enabled = enabled != 0))

proc ellipse_icon_button*(app: pointer; key: cstring; codepoint: cint;
                          selected: cint; enabled: cint;
                          padding: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    result = h.addNode(IconButton(widgetId(cs(key)), h.ui,
      IconGlyph(Rune(uint32(codepoint))), selected = selected != 0,
      enabled = enabled != 0, padding = float32(padding)))

proc ellipse_icon*(app: pointer; key: cstring; codepoint: cint;
                   size: cfloat; muted: cint): pointer {.exportc, dynlib.} =
  guarded(app):
    discard key
    let h = hostOf(app)
    checkBuild(h)
    result = h.addNode(Icon(h.ui, IconGlyph(Rune(uint32(codepoint))),
      size = float32(size), muted = muted != 0))

proc ellipse_text_link*(app: pointer; key: cstring; label: cstring): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    result = h.addNode(TextLink(widgetId(cs(key)), h.ui, cs(label)))

proc ellipse_checkbox*(app: pointer; key: cstring; label: cstring;
                       value: cint): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = value != 0
    let before = v
    let node = Checkbox(widgetId(k), h.ui, cs(label), v)
    s.bools[k] = v
    s.boolChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_switch*(app: pointer; key: cstring; label: cstring;
                     value: cint): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = value != 0
    let before = v
    let node = Switch(widgetId(k), h.ui, cs(label), v)
    s.bools[k] = v
    s.boolChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_text_field*(app: pointer; key: cstring; value: cstring;
                         placeholder: cstring; width: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = cs(value)
    let before = v
    s.textCommitted[k] = false
    var node: WidgetNode
    handleEvents:
      event TextCommitted:
        s.textCommitted[k] = true
      node = TextField(widgetId(k), h.ui, v, cs(placeholder),
        width = float32(width))
    s.texts[k] = v
    s.textChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_multiline_field*(app: pointer; key: cstring; value: cstring;
                              placeholder: cstring; width: cfloat;
                              rows: cint; maxLines: cint;
                              grow: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = cs(value)
    let before = v
    s.textCommitted[k] = false
    var node: WidgetNode
    handleEvents:
      event TextCommitted:
        s.textCommitted[k] = true
      node = MultilineField(widgetId(k), h.ui, v, cs(placeholder),
        width = float32(width), rows = int(rows),
        maxLines = int(maxLines), grow = float32(grow))
    s.texts[k] = v
    s.textChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_number_field*(app: pointer; key: cstring; value: cdouble;
                           step: cdouble; minimum: cdouble; maximum: cdouble;
                           decimals: cint; width: cfloat;
                           stepper: cint): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = float64(value)
    let before = v
    let node = NumberField(widgetId(k), h.ui, k, v, float64(step),
      float64(minimum), float64(maximum), decimals = int(decimals),
      width = float32(width), stepper = stepper != 0)
    s.floats[k] = v
    s.floatChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_int_number_field*(app: pointer; key: cstring; value: int64;
                               step: int64; minimum: int64;
                               maximum: int64): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = int(value)
    let before = v
    let node = IntNumberField(h.ui, k, v, int(step), int(minimum), int(maximum))
    s.ints[k] = int64(v)
    s.intChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_slider*(app: pointer; key: cstring; value: cdouble;
                     minimum: cdouble; maximum: cdouble; step: cdouble;
                     width: cfloat; enabled: cint;
                     stops: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = float64(value)
    let before = v
    let wLen = if width == 0: Length() else: px(float32(width))
    let node = Slider(widgetId(k), h.ui, k, v, float64(minimum),
      float64(maximum), float64(step), width = wLen,
      enabled = enabled != 0, stops = h.colorsOf(stops))
    s.floats[k] = v
    s.floatChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_bool_value*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).bools.getOrDefault(cs(key), false): 1 else: 0

proc ellipse_bool_set*(app: pointer; key: cstring; value: cint) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).bools[cs(key)] = value != 0

proc ellipse_bool_changed*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).boolChanged.getOrDefault(cs(key), false): 1 else: 0

proc ellipse_text_value*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).texts.getOrDefault(cs(key), ""))

proc ellipse_text_set*(app: pointer; key: cstring; value: cstring) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).texts[cs(key)] = cs(value)

proc ellipse_text_changed*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).textChanged.getOrDefault(cs(key), false): 1 else: 0

proc ellipse_text_committed*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).textCommitted.getOrDefault(cs(key), false): 1 else: 0

proc ellipse_float_value*(app: pointer; key: cstring): cdouble {.exportc, dynlib.} =
  guarded(app):
    result = cdouble(stateOf(hostOf(app)).floats.getOrDefault(cs(key), 0.0))

proc ellipse_float_set*(app: pointer; key: cstring; value: cdouble) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).floats[cs(key)] = float64(value)

proc ellipse_float_changed*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).floatChanged.getOrDefault(cs(key), false): 1 else: 0

proc ellipse_int_value*(app: pointer; key: cstring): int64 {.exportc, dynlib.} =
  guarded(app):
    result = stateOf(hostOf(app)).ints.getOrDefault(cs(key), 0)

proc ellipse_int_set*(app: pointer; key: cstring; value: int64) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).ints[cs(key)] = value

proc ellipse_int_changed*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).intChanged.getOrDefault(cs(key), false): 1 else: 0

proc ellipse_picked_index*(app: pointer; key: cstring): int64 {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    result = if s.pickFlag.getOrDefault(cs(key), false):
               s.pickIndex.getOrDefault(cs(key), -1)
             else: -1

proc ellipse_picked*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).pickFlag.getOrDefault(cs(key), false): 1 else: 0

proc ellipse_scroll_begin*(app: pointer; key: cstring; width: cfloat;
                           height: cfloat): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let id = widgetId(cs(key))
    h.ui.flushReads()
    h.ui.gui.paint(id, fill(h.ui.theme.panel, 0'f32))
    let entry = h.ui.gui.enterRegion(id, onChange(), Hash(0), false)
    h.ui.gui.runtime.setViewport(entry.slot, (float32(width), float32(height)))
    h.pushFrame(Frame(kind: FrameKind.ScrollArea, key: cs(key),
      scrollW: float32(width), scrollH: float32(height),
      entry: entry, entryRun: entry.run, hasEntry: true))
    result = 1

proc ellipse_scroll_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let f = h.popFrame()
    if f.entryRun:
      h.ui.gui.leaveRegion(f.entry, h.singleOrColumn(f.nodes))
    else:
      h.ui.gui.abortRegion(f.entry)
    let view = h.ui.gui.placeholder(f.entry)
    var pos = s.scrolls.getOrDefault(f.key)
    let track = ScrollTrack(h.ui, f.key, pos, f.scrollH)
    s.scrolls[f.key] = pos
    result = h.addNode(row([view, track], gap = 4'px))

proc ellipse_canvas_begin*(app: pointer; key: cstring;
                           widthU: cint; widthA: cfloat;
                           heightU: cint; heightA: cfloat;
                           grow: cfloat; backdrop: cint): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let id = widgetId(cs(key))
    discard h.ui.viewport()
    if backdrop != 0:
      h.ui.gui.paint(id, fill(h.ui.theme.panel, 0'f32))
      h.ui.gui.paint(id, outline(h.ui.theme.border))
    let bounds = h.ui.gui.widgetBounds(id).get(rect(0'f32, 0'f32, 0'f32, 0'f32))
    h.ui.flushReads()
    let entry = h.ui.gui.enterRegion(id, onChange(),
      hash((bounds.x, bounds.y, bounds.w, bounds.h)), true)
    h.ui.gui.runtime.setHostViewport(entry.slot, bounds,
      abiLen(widthU, widthA), abiLen(heightU, heightA),
      float32(grow), 1'f32, SizeLimits())
    h.pushFrame(Frame(kind: FrameKind.SceneCanvas, key: cs(key),
      entry: entry, entryRun: entry.run, hasEntry: true))
    result = 1

proc ellipse_canvas_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    if f.entryRun:
      h.ui.gui.leaveRegion(f.entry, h.singleOrColumn(f.nodes))
    else:
      h.ui.gui.abortRegion(f.entry)
    result = h.addNode(h.ui.gui.placeholder(f.entry))

proc ellipse_scroll_offset*(app: pointer; key: cstring): cfloat {.exportc, dynlib.} =
  guarded(app):
    result = cfloat(stateOf(hostOf(app)).scrolls.getOrDefault(cs(key)).offset)

proc ellipse_scroll_set*(app: pointer; key: cstring; offset: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    var pos = s.scrolls.getOrDefault(cs(key))
    pos.offset = float32(offset)
    s.scrolls[cs(key)] = pos

proc ellipse_combo_box*(app: pointer; key: cstring; labelsB: pointer;
                        value: int64; placeholder: cstring;
                        width: cfloat; heightU: cint;
                        heightA: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = int(value)
    let before = v
    s.pickFlag[k] = false
    s.pickIndex[k] = -1
    let hLen = if heightU == 0 and heightA == 0: px(36'f32) else: abiLen(heightU, heightA)
    var node: WidgetNode
    handleEvents:
      event Picked(e):
        s.pickFlag[k] = true
        s.pickIndex[k] = int64(e.index)
      node = ComboBox(widgetId(k), h.ui, k, h.listOf(labelsB), v,
        cs(placeholder), width = float32(width), height = hLen)
    s.ints[k] = int64(v)
    s.intChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_multi_select*(app: pointer; key: cstring; labelsB: pointer;
                           selection: uint64; placeholder: cstring;
                           width: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var sel: Selection
    for i in 0 .. 63:
      if ((selection shr uint32(i)) and 1'u64) == 1:
        sel.incl i
    s.pickFlag[k] = false
    s.pickIndex[k] = -1
    var node: WidgetNode
    handleEvents:
      event Picked(e):
        s.pickFlag[k] = true
        s.pickIndex[k] = int64(e.index)
      node = MultiSelect(widgetId(k), h.ui, k, h.listOf(labelsB), sel,
        cs(placeholder), width = float32(width))
    var mask: uint64 = 0
    for i in sel:
      mask = mask or (1'u64 shl uint32(i))
    s.selections[k] = mask
    result = h.addNode(node)

proc ellipse_selection_value*(app: pointer; key: cstring): uint64 {.exportc, dynlib.} =
  guarded(app):
    result = stateOf(hostOf(app)).selections.getOrDefault(cs(key), 0'u64)

proc ellipse_selection_set*(app: pointer; key: cstring; mask: uint64) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).selections[cs(key)] = mask

proc ellipse_palette_new*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    inc s.nextPalette
    s.palettes[s.nextPalette] = Palette()
    result = cast[pointer](s.nextPalette)

proc ellipse_palette_pico8*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    inc s.nextPalette
    s.palettes[s.nextPalette] = pico8Palette()
    result = cast[pointer](s.nextPalette)

proc paletteOf(h: OwlHost; p: pointer): var Palette =
  let s = stateOf(h)
  let id = cast[int](p)
  if id notin s.palettes:
    s.palettes[id] = pico8Palette()
  result = s.palettes[id]

proc ellipse_palette_add*(app: pointer; p: pointer; packed: uint32): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    result = if h.paletteOf(p).addColor(packedColor(packed)): 1 else: 0

proc ellipse_palette_count*(app: pointer; p: pointer): int64 {.exportc, dynlib.} =
  guarded(app):
    result = int64(hostOf(app).paletteOf(p).colors.len)

proc ellipse_palette_get*(app: pointer; p: pointer; index: int64): uint32 {.exportc, dynlib.} =
  guarded(app):
    let pal = hostOf(app).paletteOf(p)
    if index >= 0 and index < pal.colors.len:
      result = packColor(pal.colors[int(index)])

proc ellipse_palette_name*(app: pointer; p: pointer): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(hostOf(app).paletteOf(p).name)

proc ellipse_palette_set_name*(app: pointer; p: pointer; name: cstring) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).paletteOf(p).name = cs(name)

proc ellipse_palette_free*(app: pointer; p: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).palettes.del(cast[int](p))

proc ellipse_palette_parse*(app: pointer; text: cstring): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let parsed = parsePaletteText(cs(text))
    inc s.nextPalette
    s.palettes[s.nextPalette] = parsed.palette
    if parsed.errors.len > 0:
      abiLastError = parsed.errors.join("; ")
    result = cast[pointer](s.nextPalette)

proc ellipse_palette_format*(app: pointer; p: pointer): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(formatPalette(hostOf(app).paletteOf(p)))

proc ellipse_palette_save*(app: pointer; p: pointer; path: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(savePaletteToFile(hostOf(app).paletteOf(p), cs(path)))

proc ellipse_palette_load*(app: pointer; path: cstring): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let loaded = tryLoadPalette(cs(path))
    if not loaded.ok:
      abiLastError = loaded.error
      result = nil
    else:
      inc s.nextPalette
      s.palettes[s.nextPalette] = loaded.palette
      result = cast[pointer](s.nextPalette)

proc ellipse_color_picker*(app: pointer; key: cstring; colorPacked: uint32;
                           palette: pointer; pickerWidth: cfloat;
                           showAlpha: cint; showNumbers: cint): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var col = packedColor(colorPacked)
    let pid = if palette.isNil:
                s.paletteByKey.getOrDefault(k, 0)
              else:
                cast[int](palette)
    var pal =
      if pid == 0:
        let fresh = pico8Palette()
        inc s.nextPalette
        s.paletteByKey[k] = s.nextPalette
        s.palettes[s.nextPalette] = fresh
        s.palettes[s.nextPalette]
      else:
        s.palettes.getOrDefault(pid, pico8Palette())
    let node = ColorPicker(h.ui, k, col, pal,
      pickerWidth = float32(pickerWidth), showAlpha = showAlpha != 0,
      showNumbers = showNumbers != 0)
    if palette.isNil:
      s.palettes[s.paletteByKey[k]] = pal
    else:
      s.palettes[pid] = pal
    s.colors[k] = packColor(col)
    s.colorChanged[k] = packColor(col) != colorPacked
    result = h.addNode(node)

proc ellipse_color_value*(app: pointer; key: cstring): uint32 {.exportc, dynlib.} =
  guarded(app):
    result = stateOf(hostOf(app)).colors.getOrDefault(cs(key), 0'u32)

proc ellipse_color_set*(app: pointer; key: cstring; packed: uint32) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).colors[cs(key)] = packed

proc ellipse_color_changed*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).colorChanged.getOrDefault(cs(key), false): 1 else: 0

proc ellipse_tab_strip*(app: pointer; key: cstring; tabsB: pointer;
                        value: int64): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var v = int(value)
    let before = v
    s.pickFlag[k] = false
    s.pickIndex[k] = -1
    var node: WidgetNode
    handleEvents:
      event Picked(e):
        s.pickFlag[k] = true
        s.pickIndex[k] = int64(e.index)
      node = TabStrip(h.ui, k, h.listOf(tabsB), v)
    s.ints[k] = int64(v)
    s.intChanged[k] = v != before
    result = h.addNode(node)

proc ellipse_tabbed_begin*(app: pointer; key: cstring; tabsB: pointer;
                           selected: int64): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let k = cs(key)
    stateOf(h).ints[k] = selected
    h.pushFrame(Frame(kind: FrameKind.Tabbed, key: k, tabs: h.listOf(tabsB)))
    result = 1

proc ellipse_tabbed_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let f = h.popFrame()
    var v = int(s.ints.getOrDefault(f.key, 0))
    let before = v
    s.pickFlag[f.key] = false
    s.pickIndex[f.key] = -1
    var node: WidgetNode
    handleEvents:
      event Picked(e):
        s.pickFlag[f.key] = true
        s.pickIndex[f.key] = int64(e.index)
      node = TabbedView(h.ui, f.key, f.tabs, v, h.singleOrColumn(f.nodes))
    s.ints[f.key] = int64(v)
    s.intChanged[f.key] = v != before
    result = h.addNode(node)

proc treeStateOf(h: OwlHost; key: string): TreeStateH =
  let s = stateOf(h)
  if key notin s.trees:
    s.trees[key] = TreeStateH()
  result = s.trees[key]

proc ellipse_tree*(app: pointer; key: cstring; itemsB: pointer;
                   visibleRows: cint; width: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    let ts = h.treeStateOf(k)
    s.treePickId[k] = ""
    s.treePickLabel[k] = ""
    s.reorderId[k] = ""
    var node: WidgetNode
    handleEvents:
      event TreePicked(e):
        s.treePickId[k] = e.nodeId
        s.treePickLabel[k] = e.label
      event TreeReordered(e):
        s.reorderId[k] = e.nodeId
        s.reorderFrom[k] = int64(e.fromIndex)
        s.reorderTo[k] = int64(e.toIndex)
      node = Tree(widgetId(k), h.ui, k, h.treeItemsOf(itemsB), ts.expanded, ts.selected,
        ts.scroll, TreeDragPredicate(nil), ts.drag,
        visibleRows = int(visibleRows), width = float32(width))
    result = h.addNode(node)

proc ellipse_tree_state_expanded*(app: pointer; key: cstring;
                                  nodeId: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let ts = hostOf(app).treeStateOf(cs(key))
    result = if cs(nodeId) in ts.expanded: 1 else: 0

proc ellipse_tree_state_expand*(app: pointer; key: cstring;
                                nodeId: cstring) {.exportc, dynlib.} =
  guarded(app):
    let ts = hostOf(app).treeStateOf(cs(key))
    if cs(nodeId) notin ts.expanded:
      ts.expanded.add(cs(nodeId))

proc ellipse_tree_state_collapse*(app: pointer; key: cstring;
                                  nodeId: cstring) {.exportc, dynlib.} =
  guarded(app):
    let ts = hostOf(app).treeStateOf(cs(key))
    ts.expanded.delete(ts.expanded.find(cs(nodeId)))

proc ellipse_tree_selected*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(hostOf(app).treeStateOf(cs(key)).selected)

proc ellipse_tree_set_selected*(app: pointer; key: cstring;
                                nodeId: cstring) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).treeStateOf(cs(key)).selected = cs(nodeId)

proc ellipse_tree_expanded_count*(app: pointer; key: cstring): int64 {.exportc, dynlib.} =
  guarded(app):
    result = int64(hostOf(app).treeStateOf(cs(key)).expanded.len)

proc ellipse_tree_expanded_at*(app: pointer; key: cstring;
                               index: int64): cstring {.exportc, dynlib.} =
  guarded(app):
    let ts = hostOf(app).treeStateOf(cs(key))
    result = if index >= 0 and index < ts.expanded.len:
               retText(ts.expanded[int(index)])
             else:
               retText("")

proc ellipse_tree_pick_id*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).treePickId.getOrDefault(cs(key), ""))

proc ellipse_tree_pick_label*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).treePickLabel.getOrDefault(cs(key), ""))

proc ellipse_tree_reordered*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).reorderId.getOrDefault(cs(key), "").len > 0: 1 else: 0

proc ellipse_tree_reorder_id*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).reorderId.getOrDefault(cs(key), ""))

proc ellipse_tree_reorder_from*(app: pointer; key: cstring): int64 {.exportc, dynlib.} =
  guarded(app):
    result = stateOf(hostOf(app)).reorderFrom.getOrDefault(cs(key), -1)

proc ellipse_tree_reorder_to*(app: pointer; key: cstring): int64 {.exportc, dynlib.} =
  guarded(app):
    result = stateOf(hostOf(app)).reorderTo.getOrDefault(cs(key), -1)

proc tableStateOf(h: OwlHost; key: string): TableStateH =
  let s = stateOf(h)
  if key notin s.tables:
    s.tables[key] = TableStateH(selected: -1)
  result = s.tables[key]

proc ellipse_data_table*(app: pointer; key: cstring; tableB: pointer;
                         visibleRows: cint): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    let tb = h.tableBuilderOf(tableB)
    let ts = h.tableStateOf(k)
    s.pickFlag[k] = false
    s.pickIndex[k] = -1
    ## the primitives compose the table; the host owns sort/selection state
    var ws: seq[float32]
    for col in tb.cols: ws.add col.width
    let order = sortedTableOrder(tb.rows, ts.sort)
    var selectedPos = -1
    for pos, idx in order:
      if idx == ts.selected: selectedPos = pos
    let headBody: TableHeaderBody =
      proc(u: var WidgetUi; col: int;
           shift, width: float32): WidgetNode {.closure.} =
        var w = width
        let headerId = childId(k, "header" & $col)
        if tb.cols[col].sortable:
          var pressed = false
          var cell: WidgetNode
          handleEvents:
            event Pressed:
              pressed = true
            cell = TableHeaderCell(headerId, u, tb.cols[col].title, w,
              active = ts.sort.active and ts.sort.column == col,
              descending = ts.sort.descending, shift = shift,
              leading = TableAdornerBody(nil),
              trailing = TableAdornerBody(nil))
          if pressed:
            toggleTableSort(ts.sort, col)
            ts.scroll.offset = 0
          result = cell
        else:
          result = TableHeaderCell(headerId, u, tb.cols[col].title, w,
            sortable = false, shift = shift,
            leading = TableAdornerBody(nil),
            trailing = TableAdornerBody(nil))
    let cellBody: TableCellBody =
      proc(u: var WidgetUi; row, col: int;
           shift, width: float32): WidgetNode {.closure.} =
        let idx = order[row]
        let text = if col < tb.rows[idx].len: tb.rows[idx][col] else: ""
        TableCell(u, width, text, selected = idx == ts.selected,
                  shift = shift)
    var pickedPos = -1
    var node: WidgetNode
    handleEvents:
      event Picked(e):
        pickedPos = e.index
      node = Table(h.ui, k, ws, tb.rows.len, ts.scrollX, ts.scroll,
        selected = selectedPos, visibleRows = int(visibleRows),
        headerCell = headBody, cell = cellBody)
    if pickedPos in 0 ..< order.len and ts.selected != order[pickedPos]:
      ts.selected = order[pickedPos]
      s.pickFlag[k] = true
      s.pickIndex[k] = int64(ts.selected)
    result = h.addNode(node)

proc ellipse_table_selected*(app: pointer; key: cstring): int64 {.exportc, dynlib.} =
  guarded(app):
    result = int64(hostOf(app).tableStateOf(cs(key)).selected)

proc ellipse_table_set_selected*(app: pointer; key: cstring; value: int64) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).tableStateOf(cs(key)).selected = int(value)

proc ellipse_table_sort_column*(app: pointer; key: cstring): int64 {.exportc, dynlib.} =
  guarded(app):
    result = int64(hostOf(app).tableStateOf(cs(key)).sort.column)

proc ellipse_table_sort_active*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).tableStateOf(cs(key)).sort.active: 1 else: 0

proc ellipse_table_sort_descending*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if hostOf(app).tableStateOf(cs(key)).sort.descending: 1 else: 0

proc ellipse_table_set_sort*(app: pointer; key: cstring; column: int64;
                             active: cint; descending: cint) {.exportc, dynlib.} =
  guarded(app):
    let ts = hostOf(app).tableStateOf(cs(key))
    ts.sort = TableSort(column: int(column), active: active != 0,
                        descending: descending != 0)

proc ellipse_scroll_panel*(app: pointer; key: cstring; itemsB: pointer;
                           visible: cint; horizontal: cint): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var pos = s.scrolls.getOrDefault(k)
    let node = ScrollPanel(h.ui, k, h.listOf(itemsB), pos,
      visible = int(visible), horizontal = horizontal != 0)
    s.scrolls[k] = pos
    result = h.addNode(node)

proc ellipse_scroll_track*(app: pointer; key: cstring; height: cfloat;
                           step: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var pos = s.scrolls.getOrDefault(k)
    let stepF = if step == 0: 48'f32 else: float32(step)
    let node = ScrollTrack(h.ui, k, pos, float32(height), stepF)
    s.scrolls[k] = pos
    result = h.addNode(node)

proc ellipse_labeled*(app: pointer; label: cstring;
                      control: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    defer: h.detachNode(control)
    result = h.addNode(Labeled(h.ui, cs(label), h.nodeOf(control)))

proc ellipse_menu*(app: pointer; key: cstring; title: cstring;
                   labelsB: pointer; heightU: cint;
                   heightA: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    s.menuPick[k] = ""
    let hLen = if heightU == 0 and heightA == 0: px(36'f32) else: abiLen(heightU, heightA)
    var node: WidgetNode
    handleEvents:
      event MenuPicked(e):
        s.menuPick[k] = e.label
      node = Menu(h.ui, k, cs(title), h.listOf(labelsB), height = hLen)
    result = h.addNode(node)

proc ellipse_menu_tree*(app: pointer; key: cstring; title: cstring;
                        menuB: pointer; heightU: cint;
                        heightA: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    s.menuPick[k] = ""
    let hLen = if heightU == 0 and heightA == 0: px(36'f32) else: abiLen(heightU, heightA)
    var node: WidgetNode
    handleEvents:
      event MenuPicked(e):
        s.menuPick[k] = e.label
      node = MenuTree(h.ui, k, cs(title), h.menuBuilderOf(menuB).items,
        height = hLen)
    result = h.addNode(node)

proc ellipse_menu_picked*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = if stateOf(hostOf(app)).menuPick.getOrDefault(cs(key), "").len > 0: 1 else: 0

proc ellipse_menu_pick*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).menuPick.getOrDefault(cs(key), ""))
