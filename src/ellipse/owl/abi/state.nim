## Threadvar registries keyed by the opaque handle; abiHosts holds strong
## refs so handles stay alive (the void* alone wouldn't).

import std/[math, tables]
import chroma
import ../host
import ../../ui/widgets

export host

const AbiVersion* = (1 shl 16) or 1

var abiLastError* {.threadvar.}: string
var abiTextBuf {.threadvar.}: string
const EmptyTextArr: array[1, char] = ['\0']

proc cs*(s: cstring): string =
  if s.isNil: "" else: $s

proc retText*(s: string): cstring =
  abiTextBuf = s
  if s.len == 0:
    result = cast[cstring](unsafeAddr EmptyTextArr[0])
  else:
    result = cast[cstring](unsafeAddr abiTextBuf[0])

proc packedColor*(p: uint32): Color =
  color(float32((p shr 24) and 0xff) / 255'f32,
        float32((p shr 16) and 0xff) / 255'f32,
        float32((p shr 8) and 0xff) / 255'f32,
        float32(p and 0xff) / 255'f32)

proc packColor*(c: Color): uint32 =
  proc ch(v: float32): uint32 =
    uint32(clamp(v, 0'f32, 1'f32) * 255'f32 + 0.5'f32)
  (ch(c.r) shl 24) or (ch(c.g) shl 16) or (ch(c.b) shl 8) or ch(c.a)

proc abiLen*(unit: cint; amount: cfloat): Length =
  lengthOf(int(unit), float32(amount))

proc abiJustify*(v: cint): Justify =
  if v < 0 or v > 5: JustifyStart else: cast[Justify](int(v))

proc abiAlign*(v: cint): Align =
  if v < 0 or v > 3: AlignStretch else: cast[Align](int(v))

type
  FrameKind* {.pure.} = enum
    Root, Row, Column, Box, Section, Toolbar, CardRow,
    Card, Dialog, Modal, Tabbed, ScrollArea, SceneCanvas, Capture, Dock, DockPane

  Frame* = object
    kind*: FrameKind
    nodes*: seq[int]
    footer*: seq[int]
    inFooter*: bool
    hasFooter*: bool
    nodeId*: int
    key*: string
    title*: string
    gap*: Length
    width*, height*: Length
    justify*: Justify
    align*: Align
    padding*: Insets
    modalWidth*: float32
    dismissable*: bool
    headerFlags*: cint
    presentation*: OverlayPresentation
    tabs*: seq[string]
    zone*: DockZone
    radiusF*: float32
    decls*: seq[DockPaneDecl]
    scrollW*, scrollH*: float32
    entry*: RegionEntry
    entryRun*: bool
    hasEntry*: bool

  TreeStateH* = ref object
    expanded*: seq[string]
    selected*: string
    scroll*: ScrollPosition
    drag*: TreeDragState

  TableColH* = object
    title*: string
    width*: float32
    sortable*: bool

  TableStateH* = ref object
    sort*: TableSort
    selected*: int
    scroll*: ScrollPosition
    scrollX*: ScrollPosition

  MenuBuilder* = ref object
    items*: seq[MenuItem]
    stack*: seq[seq[MenuItem]]
    headers*: seq[tuple[label, shortcut: string; enabled: bool]]

  TreeBuilder* = ref object
    rows*: seq[tuple[id, label, tip: string; depth: int]]

  TableBuilder* = ref object
    cols*: seq[TableColH]
    rows*: seq[seq[string]]
    cur*: seq[string]
    inRow*: bool

  AbiState* = ref object
    frames*: seq[Frame]
    nodes*: Table[int, WidgetNode]
    nextNode*: int
    spacerCount*: int
    menus*: Table[int, MenuBuilder]
    nextMenu*: int
    stringLists*: Table[int, seq[string]]
    nextStringList*: int
    colorLists*: Table[int, seq[Color]]
    nextColorList*: int
    points*: Table[int, seq[Vec2]]
    nextPoints*: int
    treeBuilders*: Table[int, TreeBuilder]
    nextTreeBuilder*: int
    tableBuilders*: Table[int, TableBuilder]
    nextTableBuilder*: int
    palettes*: Table[int, Palette]
    nextPalette*: int
    editors*: Table[int, TreeEditorState]
    nextEditor*: int
    textures*: Table[int, Texture2D]
    nextTexture*: int
    texts*: Table[string, string]
    bools*: Table[string, bool]
    floats*: Table[string, float64]
    ints*: Table[string, int64]
    colors*: Table[string, uint32]
    selections*: Table[string, uint64]
    scrolls*: Table[string, ScrollPosition]
    trees*: Table[string, TreeStateH]
    tables*: Table[string, TableStateH]
    textChanged*: Table[string, bool]
    textCommitted*: Table[string, bool]
    boolChanged*: Table[string, bool]
    floatChanged*: Table[string, bool]
    intChanged*: Table[string, bool]
    colorChanged*: Table[string, bool]
    pickFlag*: Table[string, bool]
    pickIndex*: Table[string, int64]
    menuPick*: Table[string, string]
    dismissReason*: Table[string, string]
    dockEvents*: Table[string, string] ## last dock event per dock key
    treePickId*: Table[string, string]
    treePickLabel*: Table[string, string]
    reorderId*: Table[string, string]
    reorderFrom*: Table[string, int64]
    reorderTo*: Table[string, int64]
    editRejected*: Table[string, string]
    msgAnswers*: Table[int64, tuple[index: int64; text: string]]
    pressHas*: bool
    pressX*, pressY*: float32
    captureHas*: bool
    captureX*, captureY*: float32
    wheelX*, wheelY*: float32
    fdPaths*: seq[string]
    fdFilter*: int64
    fdOutcome*: int64 # 0 none, 1 picked, 2 cancelled, 3 failed
    fdMessage*: string
    tipNodes*: Table[string, WidgetNode]
    paletteByKey*: Table[string, int]
    msgIndex*: int64
    msgText*: string

var abiStates {.threadvar.}: Table[system.pointer, AbiState]
var abiHosts {.threadvar.}: Table[system.pointer, OwlHost]  ## strong refs: the void* handed to embedders does not keep the host alive

proc hostOf*(app: pointer): OwlHost =
  cast[OwlHost](app)

proc stateOf*(h: OwlHost): AbiState =
  result = abiStates.getOrDefault(cast[system.pointer](h))
  if result.isNil:
    raise newException(ValueError,
      "ellipse: no app - call ellipse_app_new before other ellipse_* calls")

proc stateOf*(app: pointer): AbiState =
  if app.isNil: nil else: stateOf(hostOf(app))

template guarded*(app: pointer; body: untyped) =
  try:
    body
  except CatchableError as e:
    abiLastError = e.msg

proc checkBuild*(h: OwlHost) =
  if not h.building:
    raise newException(ValueError,
      "ellipse: widget calls are only valid between ellipse_app_poll " &
      "and ellipse_app_present")

proc addNode*(h: OwlHost; node: WidgetNode; attach = true): pointer =
  let s = stateOf(h)
  inc s.nextNode
  s.nodes[s.nextNode] = node
  result = cast[pointer](s.nextNode)
  if attach and s.frames.len > 0:
    if s.frames[^1].inFooter:
      s.frames[^1].footer.add(s.nextNode)
    else:
      s.frames[^1].nodes.add(s.nextNode)

proc nodeOf*(h: OwlHost; handle: pointer): WidgetNode =
  if handle.isNil: return WidgetNode()
  stateOf(h).nodes.getOrDefault(cast[int](handle))

proc detachNode*(h: OwlHost; handle: pointer) =
  ## Detach handle from its frame: child-arg constructors (labeled, popover)
  ## consume it instead of also leaving it in the layout.
  let s = stateOf(h)
  let id = cast[int](handle)
  for f in s.frames.mitems:
    let ni = f.nodes.find(id)
    if ni >= 0: f.nodes.delete(ni)
    let fi = f.footer.find(id)
    if fi >= 0: f.footer.delete(fi)

proc childSeq*(h: OwlHost; ids: seq[int]): seq[WidgetNode] =
  let s = stateOf(h)
  for id in ids:
    result.add s.nodes.getOrDefault(id)

proc popFrame*(h: OwlHost): Frame =
  let s = stateOf(h)
  if s.frames.len == 0:
    raise newException(ValueError, "ellipse: unbalanced container end")
  result = s.frames[^1]
  s.frames.setLen(s.frames.len - 1)

proc topFrame*(h: OwlHost): var Frame =
  let s = stateOf(h)
  if s.frames.len == 0:
    raise newException(ValueError, "ellipse: no open container")
  result = s.frames[^1]

proc pushFrame*(h: OwlHost; frame: Frame) =
  stateOf(h).frames.add(frame)

proc singleOrColumn*(h: OwlHost; ids: seq[int]): WidgetNode =
  let nodes = h.childSeq(ids)
  if nodes.len == 0:
    WidgetNode()
  elif nodes.len == 1:
    nodes[0]
  else:
    column(nodes)

proc registerHost*(h: OwlHost): pointer =
  abiStates[cast[system.pointer](h)] = AbiState()
  abiHosts[cast[system.pointer](h)] = h
  cast[pointer](h)

proc unregisterHost*(h: OwlHost) =
  abiStates.del(cast[pointer](h))
  abiHosts.del(cast[pointer](h))

proc lightThemeAbi*(): WidgetTheme =
  WidgetTheme(background: color(0.91, 0.93, 0.96), panel: color(0.82, 0.86, 0.92),
    field: color(0.97, 0.98, 1), border: color(0.65, 0.72, 0.80),
    text: color(0.12, 0.17, 0.25), muted: color(0.33, 0.40, 0.49),
    accent: color(0.08, 0.32, 0.72), onAccent: color(1, 1, 1),
    danger: color(0.69, 0.13, 0.16),
    syntax: SyntaxPalette(
      string: color(0.62, 0.42, 0.08), number: color(0.1, 0.5, 0.25),
      constant: color(0.45, 0.3, 0.7), keyword: color(0.08, 0.32, 0.72),
      property: color(0.75, 0.35, 0.15), function: color(0.35, 0.3, 0.8),
      variable: color(0.2, 0.3, 0.45), typ: color(0.05, 0.5, 0.5),
      comment: color(0.45, 0.5, 0.55),
      punctuation: color(0.45, 0.48, 0.55), operator: color(0.5, 0.4, 0.2)))
