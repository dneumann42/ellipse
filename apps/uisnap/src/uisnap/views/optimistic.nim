## optimistic canvas renderer: interpret the patched doc (NIF ->
## UiElem tree) with the same widget library the real preview app
## uses, so an edit paints immediately while nim rebuilds the
## preview. Render-only: event handlers are stripped, project
## widget definitions are never expanded (a def change suppresses
## optimistic mode in controller/runtime instead). Core catalog
## widgets dispatch to their real procs (exact layout/paint);
## everything else renders as a labelled placeholder box.

import std/[strutils, tables]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ../model/[types, lookup, catalog, properties, selection]
import ../controller/runtime

proc displayId(el: UiElem; path: seq[int]): WidgetId =
  ## shared with the selection map and preview injection
  ## (lookup.elemMapId) so both renderers address the same box
  widgetId(elemMapId(el, path))

proc poolKeyOf(node: NifNode; fallback: string): string =
  let head = isCallShaped(node)
  if head.len > 0 and head.startsWith("uisnapVar") and
      node.children.len >= 2 and node.children[1].tag == "intlit":
    return head & "(" & node.children[1].atom & ")"
  fallback

proc stringPool(rt: var HotloadRuntime; key, initial: string): var string =
  if not rt.poolStrings.hasKey(key):
    var r: ref string
    new(r)
    r[] = initial
    rt.poolStrings[key] = r
  let r = rt.poolStrings[key]
  r[]

proc boolPool(rt: var HotloadRuntime; key: string; initial: bool): var bool =
  if not rt.poolBools.hasKey(key):
    var r: ref bool
    new(r)
    r[] = initial
    rt.poolBools[key] = r
  let r = rt.poolBools[key]
  r[]

proc floatPool(rt: var HotloadRuntime; key: string; initial: float): var float =
  if not rt.poolFloats.hasKey(key):
    var r: ref float
    new(r)
    r[] = initial
    rt.poolFloats[key] = r
  let r = rt.poolFloats[key]
  r[]

proc unwrapNumeric(node: NifNode): tuple[ok: bool, text: string] =
  ## plain decimal text when the node is a number-shaped expression
  case node.tag
  of "intlit", "uintlit", "floatlit", "float64lit", "float32lit":
    (true, nifToNim(node))
  of "dot":
    if node.children.len == 2: (true, node.children[0].atom) else: (false, "")
  of "callstrlit":
    if node.children.len == 2: (true, node.children[1].atom) else: (false, "")
  of "prefix":
    if node.children.len == 2 and node.children[0].tag == "ident" and
        node.children[0].atom in ["-", "+"]:
      let inner = unwrapNumeric(node.children[1])
      if inner.ok:
        (true, (if node.children[0].atom == "-": "-" else: "") & inner.text)
      else:
        (false, "")
    else:
      (false, "")
  else:
    if node.tag == "call" and isCallShaped(node).len > 0 and
        node.children.len == 2:
      unwrapNumeric(node.children[1])
    else:
      (false, "")

proc floatOr(node: NifNode; fallback: float32): float32 =
  let unwrapped = unwrapNumeric(node)
  if not unwrapped.ok:
    return fallback
  var t = unwrapped.text.strip()
  for suf in ["'f32", "'f64", "'f"]:
    if t.endsWith(suf):
      t = t[0 ..< t.len - suf.len]
  try:
    parseFloat(t).float32
  except ValueError:
    fallback

proc lengthOr(node: NifNode; fallback: Length): Length =
  let parsed = lengthFromNode(node)
  if not parsed.ok or parsed.value.isAutomatic:
    return fallback
  if not parsed.value.isSet:
    ## px(0) from a non-numeric amount (px(ControlHeight)) is a
    ## failed parse, not a real zero — only a literal zero counts
    let unwrapped = unwrapNumeric(node)
    if not unwrapped.ok:
      return fallback
    try:
      if parseFloat(unwrapped.text.strip()) != 0.0:
        return fallback
    except ValueError:
      return fallback
  parsed.value

proc insetsOr(node: NifNode; fallback: Insets): Insets =
  let parsed = insetsFromNode(node)
  if parsed.ok: parsed.value else: fallback

proc stringOr(node: NifNode; fallback = ""): string =
  if node.tag in ["strlit", "rstrlit", "tristrlit"]:
    node.atom
  else:
    fallback

proc boolOr(node: NifNode; fallback = false): bool =
  if node.tag == "ident":
    if node.atom == "true": return true
    if node.atom == "false": return false
  if node.tag in ["intlit", "uintlit"]:
    try:
      return parseInt(node.atom) != 0
    except ValueError:
      discard
  fallback

proc boolVar(rt: var HotloadRuntime; node: NifNode; fallbackKey: string): var bool =
  let pool = poolBoolCall(node)
  let key = poolKeyOf(node, fallbackKey)
  let initial = if pool.ok: pool.initial else: boolOr(node)
  boolPool(rt, key, initial)

proc stringVar(rt: var HotloadRuntime; node: NifNode;
               fallbackKey: string): var string =
  stringPool(rt, poolKeyOf(node, fallbackKey), stringOr(node))

proc catalogFloat(name, param: string; fallback: float32): float32 =
  ## numeric default from the widget's catalog spec (the same
  ## defaultText the editor forms fill from), so optimistic
  ## fallbacks cannot drift from the real widget defaults.
  ## Non-numeric defaults (px(ControlHeight), Length(), ...) keep
  ## the caller's fallback, which names the same shared constant
  ## the real widget signature uses.
  let (found, entry) = findWidget(name)
  if not found:
    return fallback
  for p in entry.params:
    if p.name == param and p.defaultText.len > 0:
      var s = p.defaultText.strip()
      for suf in ["'f32", "'f64", "'f"]:
        if s.endsWith(suf):
          s = s[0 ..< s.len - suf.len]
      try:
        return parseFloat(s).float32
      except ValueError:
        return fallback
  fallback

proc floatVar(rt: var HotloadRuntime; node: NifNode;
              fallbackKey: string): var float =
  floatPool(rt, poolKeyOf(node, fallbackKey), floatOr(node, 0).float64)

const JustifyValues = [JustifyStart, JustifyCenter, JustifyEnd,
  SpaceBetween, SpaceAround, SpaceEvenly]
const AlignValues = [AlignStretch, AlignStart, AlignCenter, AlignEnd]
const OverflowValues = [OverflowMode.Visible, OverflowMode.Hidden, OverflowMode.Clip, OverflowMode.Scroll,
  OverflowMode.Auto, OverflowMode.Inherit]

proc justifyOr(node: NifNode; fallback: Justify): Justify =
  if node.tag == "ident":
    let i = JustifyNames.find(node.atom)
    if i >= 0:
      return JustifyValues[i]
  fallback

proc alignOr(node: NifNode; fallback: Align): Align =
  if node.tag == "ident":
    let i = AlignNames.find(node.atom)
    if i >= 0:
      return AlignValues[i]
  fallback

proc overflowOr(node: NifNode; fallback: OverflowMode): OverflowMode =
  if node.tag == "ident":
    let i = OverflowNames.find(node.atom)
    if i >= 0:
      return OverflowValues[i]
  fallback

proc glyphOr(node: NifNode; fallback: IconGlyph): IconGlyph =
  if node.tag == "ident":
    for entry in AllIcons:
      if glyphIdentFor(entry.name) == node.atom:
        return entry.glyph
  fallback

proc argOf(props: seq[Property]; name: string): NifNode =
  for p in props:
    if p.spec.name == name:
      return p.value
  emptyNode()

proc placeholderNode(m: EditorModel; el: UiElem; wid: WidgetId;
                     props: seq[Property]): WidgetNode =
  var text = el.callNameOf
  for cand in ["label", "text", "title", "caption"]:
    let v = argOf(props, cand)
    if v.tag in ["strlit", "rstrlit", "tristrlit"] and v.atom.len > 0:
      text = v.atom
      break
  let wlen = lengthOr(argOf(props, "width"),
    px(max(56'f32, textWidth(text, 14) + 24)))
  let hlen = lengthOr(argOf(props, "height"), px(28))
  currentUi().gui.build:
    box(wid, id = wid, width = wlen, height = hlen):
      fill(theme.field)
      outline(theme.muted)
      textPaint(text, 14, theme.muted)

proc renderElems(m: EditorModel; rt: var HotloadRuntime;
                 elems: seq[UiElem]; path: seq[int]): seq[WidgetNode]

proc renderElem(m: EditorModel; rt: var HotloadRuntime; el: UiElem;
                path: seq[int]): seq[WidgetNode]

proc linearNode(kids: seq[WidgetNode]; isRow: bool; wid: WidgetId;
                gap: Length; padding: Insets; justify: Justify;
                align: Align; width, height: Length;
                overflow: OverflowMode): WidgetNode

proc renderChildren(m: EditorModel; rt: var HotloadRuntime; el: UiElem;
                      path: seq[int]): seq[WidgetNode] =
  case el:
  of Call(_, children, _):
    for i, ch in children:
      result.add renderElem(m, rt, ch, path & i)
  else:
    discard

proc blockInsertsChildren(n: NifNode; childParam: string;
                          bound: seq[string]): bool =
  ## true when the stmt tree only inserts the children param
  ## (directly, or via a for loop over it) into the layout block —
  ## the generated BaseContainer shape. Anything else (lets,
  ## conditionals, other widgets) rejects expansion.
  case n.tag
  of "stmts":
    for c in n.children:
      if not blockInsertsChildren(c, childParam, bound):
        return false
    true
  of "for":
    if n.children.len < 3 or n.children[0].tag != "ident" or
        n.children[1].tag != "ident" or
        n.children[1].atom != childParam:
      return false
    for i in 2 ..< n.children.len:
      if not blockInsertsChildren(n.children[i], childParam,
          bound & n.children[0].atom):
        return false
    true
  of "cmd", "call":
    if n.children.len >= 2 and isCallShaped(n) == "insert" and
        n.children[1].tag == "ident" and
        (n.children[1].atom == childParam or n.children[1].atom in bound):
      true
    else:
      false
  of "discard":
    true
  else:
    false

proc expandWrapperDef(m: EditorModel; rt: var HotloadRuntime; el: UiElem;
                      path: seq[int]): tuple[ok: bool, nodes: seq[WidgetNode]] =
  ## single-layout-wrapper container defs (the generated
  ## BaseContainer: gui.build Column(gap, padding): for child in
  ## children: insert child) render through their own layout node
  ## with the call-site children, so padding/gap match the real
  ## frame exactly instead of splicing children through bare
  let fileIdx = m.defFileOf.getOrDefault(el.callNameOf, -1)
  if fileIdx < 0 or fileIdx >= m.files.len:
    return
  let d = if fileIdx == m.activeFile: m.doc else: m.files[fileIdx].doc
  for i, t in d.tops:
    if not (t.isWidget and t.widgetName == el.callNameOf):
      continue
    let w = widgetView(d, i, m.knownWidgets)
    var childParam = ""
    for p in w.params:
      if p.typeText == "openArray[WidgetNode]":
        childParam = p.name
        break
    if childParam.len == 0 or w.body.len != 1:
      return
    let lay = w.body[0]
    if not lay.isCall or
        lay.callNameOf.toLowerAscii() notin ["column", "row"]:
      return
    var blk: NifNode
    var foundBlock = false
    for c in lay.nif.children:
      if c.tag == "stmts":
        blk = c
        foundBlock = true
    if not foundBlock or not blockInsertsChildren(blk, childParam, @[]):
      return
    let props = callProperties(m, lay)
    return (true, @[linearNode(renderChildren(m, rt, el, path),
      lay.callNameOf.toLowerAscii() == "row", displayId(el, path),
      lengthOr(argOf(props, "gap"), px(0)),
      insetsOr(argOf(props, "padding"), Insets()),
      justifyOr(argOf(props, "justify"), JustifyStart),
      alignOr(argOf(props, "align"), AlignStretch),
      lengthOr(argOf(props, "width"), autoLength()),
      lengthOr(argOf(props, "height"), autoLength()),
      overflowOr(argOf(props, "overflow"), OverflowMode.Visible))])
  (false, @[])

proc renderElem(m: EditorModel; rt: var HotloadRuntime; el: UiElem;
                path: seq[int]): seq[WidgetNode] =
  if not el.isCall:
    return
  let name = el.callNameOf
  let wid = displayId(el, path)
  let props = callProperties(m, el)
  let key = wid.widgetIdLabel
  template children(): seq[WidgetNode] =
    renderChildren(m, rt, el, path)
  let lname = name.toLowerAscii()
  ## project widgets: single-layout-wrapper defs (BaseContainer)
  ## expand through their own layout node so padding/gap match
  ## the real frame; other containers splice children through
  ## (chrome approximated away); leaves become placeholders. Def
  ## body edits wait for a full reload (defsHash gate).
  if name in m.defFileOf:
    let (expanded, nodes) = expandWrapperDef(m, rt, el, path)
    if expanded:
      return nodes
    if isContainerName(m, name):
      return children()
    return @[placeholderNode(m, el, wid, props)]
  case lname
  of "row":
    return @[linearNode(children(), true, wid,
      lengthOr(argOf(props, "gap"), px(0)),
      insetsOr(argOf(props, "padding"), Insets()),
      justifyOr(argOf(props, "justify"), JustifyStart),
      alignOr(argOf(props, "align"), AlignStretch),
      lengthOr(argOf(props, "width"), autoLength()),
      lengthOr(argOf(props, "height"), autoLength()),
      overflowOr(argOf(props, "overflow"), OverflowMode.Visible))]
  of "column", "stack", "island":
    return @[linearNode(children(), false, wid,
      lengthOr(argOf(props, "gap"), px(0)),
      insetsOr(argOf(props, "padding"), Insets()),
      justifyOr(argOf(props, "justify"), JustifyStart),
      alignOr(argOf(props, "align"), AlignStretch),
      lengthOr(argOf(props, "width"), autoLength()),
      lengthOr(argOf(props, "height"), autoLength()),
      overflowOr(argOf(props, "overflow"), OverflowMode.Visible))]
  of "button":
    return @[Button(id = wid,
      label = stringOr(argOf(props, "label"), "Button"),
      selected = boolOr(argOf(props, "selected")),
      width = lengthOr(argOf(props, "width"), autoLength()),
      height = lengthOr(argOf(props, "height"), px(ControlHeight)),
      enabled = boolOr(argOf(props, "enabled"), true),
      flat = boolOr(argOf(props, "flat")))]
  of "label":
    return @[Label(
      id = wid,
      label = stringOr(argOf(props, "label"), "Label"),
      size = floatOr(argOf(props, "size"), catalogFloat("Label", "size", 16)),
      height = floatOr(argOf(props, "height"),
        catalogFloat("Label", "height", 28)),
      muted = boolOr(argOf(props, "muted")))]
  of "icon":
    return @[Icon(
      glyph = glyphOr(argOf(props, "glyph"), IconCircle),
      size = floatOr(argOf(props, "size"), catalogFloat("Icon", "size", 16)),
      muted = boolOr(argOf(props, "muted")))]
  of "iconbutton":
    return @[IconButton(id = wid,
      glyph = glyphOr(argOf(props, "glyph"), IconCircle),
      selected = boolOr(argOf(props, "selected")),
      enabled = boolOr(argOf(props, "enabled"), true),
      width = lengthOr(argOf(props, "width"), px(ControlHeight)),
      height = lengthOr(argOf(props, "height"), px(ControlHeight)),
      padding = floatOr(argOf(props, "padding"),
        catalogFloat("IconButton", "padding", 7)),
      flat = boolOr(argOf(props, "flat")))]
  of "textfield":
    return @[TextField(id = wid,
      value = stringVar(rt, argOf(props, "value"), key),
      placeholder = stringOr(argOf(props, "placeholder")),
      width = floatOr(argOf(props, "width"),
        catalogFloat("TextField", "width", 300)))]
  of "checkbox":
    return @[Checkbox(id = wid,
      label = stringOr(argOf(props, "label"), "Checkbox"),
      checked = boolVar(rt, argOf(props, "checked"), key))]
  of "switch":
    return @[Switch(id = wid,
      label = stringOr(argOf(props, "label"), "Switch"),
      on = boolVar(rt, argOf(props, "on"), key))]
  of "slider":
    return @[Slider(id = wid,
      key = stringOr(argOf(props, "key"), key),
      value = floatVar(rt, argOf(props, "value"), key),
      minimum = floatOr(argOf(props, "minimum"),
        catalogFloat("Slider", "minimum", 0)).float64,
      maximum = floatOr(argOf(props, "maximum"),
        catalogFloat("Slider", "maximum", 1)).float64,
      step = floatOr(argOf(props, "step"),
        catalogFloat("Slider", "step", 0)).float64,
      width = lengthOr(argOf(props, "width"), autoLength()),
      enabled = boolOr(argOf(props, "enabled"), true))]
  of "badge":
    return @[Badge(label = stringOr(argOf(props, "label"), "Badge"))]
  of "textlink":
    return @[TextLink(id = wid,
      label = stringOr(argOf(props, "label"), "Link"))]
  of "card":
    let kids = children()
    let body = if kids.len == 1: kids[0]
      elif kids.len > 1: linearNode(kids, false, widgetId("uisnap-opt/card-body"),
        px(0), Insets(), JustifyStart, AlignStretch, autoLength(),
        autoLength(), OverflowMode.Visible)
      else: Label(label = "")
    return @[Card(
      title = stringOr(argOf(props, "title"), "Card"),
      body = body)]
  of "box", "grid", "layer", "spacer":
    var hasKids = false
    case el:
    of Call(_, ch, _):
      hasKids = ch.len > 0
    else:
      discard
    if hasKids and lname != "spacer":
      return @[linearNode(children(), false, wid, px(0), Insets(),
        JustifyStart, AlignStretch, autoLength(), autoLength(), OverflowMode.Visible)]
    return @[placeholderNode(m, el, wid, props)]
  else:
    discard
  ## unknown catalog containers splice children through; anything
  ## else is a placeholder (layout approximates until the real frame)
  let (found, entry) = findWidget(name)
  if found and "Container" in entry.features:
    return children()
  if isContainerName(m, name):
    return children()
  @[placeholderNode(m, el, wid, props)]

proc renderElems(m: EditorModel; rt: var HotloadRuntime;
                 elems: seq[UiElem]; path: seq[int]): seq[WidgetNode] =
  for i, el in elems:
    result.add renderElem(m, rt, el, path & i)

proc linearNode(kids: seq[WidgetNode]; isRow: bool; wid: WidgetId;
                gap: Length; padding: Insets; justify: Justify;
                align: Align; width, height: Length;
                overflow: OverflowMode): WidgetNode =
  ## prebuilt kids must enter the container segment via the build
  ## DSL insert (BaseContainer pattern): handing the seq to the
  ## Row/Column widget proc registers layout but drops the kids'
  ## paint segments, leaving the canvas blank where they belong
  if isRow:
    currentUi().gui.build:
      Row(id = wid, gap = gap, padding = padding, justify = justify,
          align = align, width = width, height = height,
          overflow = overflow):
        for k in kids:
          insert k
  else:
    currentUi().gui.build:
      Column(id = wid, gap = gap, padding = padding, justify = justify,
             align = align, width = width, height = height,
             overflow = overflow):
        for k in kids:
          insert k

widget OptimisticBody(m: var EditorModel,
                      rt: var HotloadRuntime) -> WidgetNode {.Region.}:
  ## body of the hosted canvas region: building the kids here (not
  ## in CanvasPane's own run) links their paint segments under the
  ## canvas slot, which is what replay walks — building them in the
  ## pane region registered layout but dropped their paints
  watches m.version, rt.stageRev
  ## doc edits migrate kid boxes between container slots; forget
  ## the previous placements first or placeBoxes trips its
  ## duplicate-owner check on the stale records
  currentUi().gui.forgetBoxes(widgetId(CanvasKey))
  let (ok, w) = previewWidgetView(m)
  var kids: seq[WidgetNode]
  if ok:
    kids = renderElems(m, rt, w.body, @[])
  if kids.len == 1:
    ## single root: return it directly, placed at the canvas rect
    ## exactly like the server root placement (rootBounds), so
    ## stretch-aligned children fill the canvas width in both
    ## renderers
    kids[0]
  elif kids.len > 1:
    ## multi-statement bodies follow the generated app's widget
    ## semantics (the widget macro returns the last statement;
    ## earlier ones build and discard): place only the last kid.
    ## Wrapping all kids in a Column would stack them at natural
    ## width where the real app shows the last one full-width.
    kids[^1]
  else:
    currentUi().gui.build:
      Column(grow = 1, limits = SizeLimits(min: px(0))):
        for k in kids:
          insert k

proc optimisticNode*(m: var EditorModel; rt: var HotloadRuntime;
                     canvasId: WidgetId): WidgetNode =
  ## the whole canvas content, built from the preview widget's body
  ## (the same root the server harness renders), hosted exactly
  ## like the dumb-client region it replaces. Backdrop fill is the
  ## server's clear color (theme.background, serverHost paintFrame),
  ## not panel — the remote texture covers it in real mode, so it
  ## only shows here, and it must match to avoid a visible flash.
  currentUi().gui.paint(canvasId, fill(currentUi().theme.background, 0'f32))
  currentUi().gui.paint(canvasId, outline(currentUi().theme.border))
  SceneCanvas(currentUi(), CanvasKey, backdrop = false,
    limits = SizeLimits(min: px(0)), body = OptimisticBody(m, rt))

proc optimisticSelectAt*(m: var EditorModel; st: var EditorUiState;
                         point: Vec2): bool =
  ## click-to-select against the local tree (same explicit ids and
  ## paths as the server map); only valid when the edited widget is
  ## the one on the canvas
  let (okw, w) = selectedWidget(m)
  let (okp, pw) = previewWidgetView(m)
  if not okw or not okp or w.name != pw.name:
    return false
  var best: seq[int]
  var bestDepth = -1
  for entry in canvasMapEntries(m):
    if entry.widgetId.len == 0:
      continue
    let bounds = currentUi().gui.widgetBounds(widgetId(entry.widgetId))
    if bounds.isSome and bounds.get.contains(point) and
        entry.path.len >= bestDepth:
      best = entry.path
      bestDepth = entry.path.len
  if best.len == 0:
    return false
  selectPath(m, st, best)
  true
