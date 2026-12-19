import std/[options, os, strutils, unittest]
import sdl3
import nifkit
import niftree
import ellipse/ui/widgets
import ellipse/drivers
import ellipse/platform/video

registerVendoredDrivers()

const view = rect(0, 0, 1280, 720)

type Harness = object
  ui: WidgetUi
  state: TreeEditorState
  artist: Artist2D
  canvas: Canvas

proc frame(h: var Harness; input: WidgetInput) =
  h.ui.beginWidgets(view, view, input)
  let tree = h.ui.build:
    TreeEditor(widgetId("tree"), h.state, width = 640, height = 260)
  if h.artist != nil:
    h.artist.beginFrame()
    discard h.ui.gui.renderDamage(h.artist, h.canvas, tree,
      some(h.ui.theme.background))
    h.artist.endFrame()
  else:
    h.ui.gui.resolveOnly(tree)

proc idle(h: var Harness) =
  h.frame(WidgetInput(pointer: vec2(-1, -1)))

proc settle(h: var Harness) =
  for i in 0 ..< 4:
    if not h.ui.gui.frameWanted(): break
    h.idle()

proc start(path, source: string): Harness =
  let d = driverForPath(path)
  let r = tryTreeEditor(d, path, source, defaultCodecLimits())
  doAssert r.ok, r.message
  result.ui = newWidgetUi()
  result.state = r.state
  result.idle()
  result.settle()

proc clickCenter(h: var Harness) =
  let bounds = h.ui.gui.widgetBounds(widgetId("tree"))
  doAssert bounds.isSome, "no bounds for tree"
  let point = bounds.get.xy + bounds.get.wh * 0.5'f32
  h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
  h.frame(WidgetInput(pointer: point))

proc keys(h: var Harness; evs: openArray[KeyEvent]) =
  h.frame(WidgetInput(pointer: vec2(-1, -1), keys: @evs))
  h.settle()

proc key(h: var Harness; kind: KeyEventKind; ch = '\0'; ctrl = false;
         alt = false) =
  h.keys([KeyEvent(kind: kind, ch: ch, ctrl: ctrl, alt: alt)])

proc ctrlKey(h: var Harness; ch: char) =
  h.key(Letter, ch, ctrl = true)

proc typeText(h: var Harness; text: string) =
  h.keys([KeyEvent(kind: Text, text: text)])

proc vecLenT(a, b: Vec2): float32

proc segCross(a, b, c, d: Vec2): bool =
  ## True when segments ab and cd properly cross.
  proc cr(o, x, y: Vec2): float32 =
    (x.x - o.x) * (y.y - o.y) - (x.y - o.y) * (y.x - o.x)
  let d1 = cr(c, d, a)
  let d2 = cr(c, d, b)
  let d3 = cr(a, b, c)
  let d4 = cr(a, b, d)
  result = d1 != 0 and d2 != 0 and d3 != 0 and d4 != 0 and
    (d1 > 0) != (d2 > 0) and (d3 > 0) != (d4 > 0)

proc checkSimpleOutline(pts: seq[Vec2]) =
  ## No duplicate points and no self-crossings: the properties the
  ## polygon triangulator (earcut) requires of the pill outline.
  let n = pts.len
  if n < 3: return
  for i in 0 ..< n:
    let a = pts[i]
    let b = pts[(i + 1) mod n]
    check vecLenT(a, b) > 0.01'f32
    for j in i + 2 ..< n:
      if i == 0 and j == n - 1: continue
      check vecLenT(a, pts[j]) > 0.01'f32
      check not segCross(a, b, pts[j], pts[(j + 1) mod n])

proc vecLenT(a, b: Vec2): float32 =
  let dx = a.x - b.x
  let dy = a.y - b.y
  sqrt(dx * dx + dy * dy)

proc nodeAt(h: Harness; idx: seq[int]): Node =
  result = h.state.cursor.rootNode
  for i in idx:
    result = result.children[i]

proc caretText(h: Harness): string =
  h.nodeAt(h.state.caretState.idx).text

proc caretOffset(h: Harness): int =
  h.state.caretState.offset

suite "tree editor widget":
  test "caret navigation moves through text like a regular editor":
    var h = start("a.md", "# Title\n\nHello world\n\n- one\n")
    h.clickCenter()
    #into the paragraph text at its start
    check h.state.gotoRenderedPoint(2, 0)
    check caretText(h) == "Hello world"
    check caretOffset(h) == 0
    h.key(Right)
    h.key(Right)
    check caretOffset(h) == 2
    h.ctrlKey('e')            # end of line
    check caretOffset(h) == "Hello world".len
    h.ctrlKey('a')            # start of line
    check caretOffset(h) == 0
    h.key(Down)               # next line: blank, lands in the item text
    check caretText(h) == "one"
    h.key(Up)                 # back up to the paragraph
    check caretText(h) == "Hello world"
    h.ctrlKey('a')
    h.ctrlKey('f')            # char forward, Emacs-style
    check caretOffset(h) == 1

  test "typing edits the caret leaf and invalid text is rejected":
    var h = start("a.json", "{\"a\": 1}")
    h.clickCenter()
    # rendered: {\n  "a": 1\n}  — the number is on line 1 (0-based 1? no:
    # gotoRenderedPoint takes 0-based rendered lines: line 1, col 7)
    check h.state.gotoRenderedPoint(0, 6)
    check caretText(h) == "1"
    h.typeText("x")           # at offset 0: "x1" is not an integer
    check caretText(h) == "1"
    check h.state.message.len > 0
    h.key(Right)
    h.typeText("2")           # appends: "12"
    check caretText(h) == "12"
    check h.state.editorText() == "{\"a\": 12}"

  test "structural edits that would break the schema are rejected":
    var h = start("a.json", "{\"a\": 1}")
    h.clickCenter()
    check h.state.gotoRenderedPoint(0, 0)   # the "{" leaf
    h.key(Up, alt = true)                   # expand selection to the root
    check h.state.caretState.selected
    h.key(Backspace)                        # deleting the root is invalid
    check h.state.editorText() == "{\"a\": 1}"
    check h.state.message.len > 0
    h.keys([KeyEvent(kind: Letter, ch: 'd', ctrl: true, alt: true)])
    check caretText(h) == "{" or h.state.caretState.selected
    check h.state.editorText() == "{\"a\": 1}"

  test "Ctrl+Alt+U/D/N/P are Emacs list motions":
    var h = start("a.md", "# Title\n\nHello\n\n- one\n")
    h.clickCenter()
    check h.state.gotoRenderedPoint(2, 0)
    check caretText(h) == "Hello"
    h.keys([KeyEvent(kind: Letter, ch: 'u', ctrl: true, alt: true)])
    check h.state.caretState.selected
    check cursorSummary(h.state).find(":paragraph") >= 0
    h.keys([KeyEvent(kind: Letter, ch: 'u', ctrl: true, alt: true)])
    check cursorSummary(h.state).startsWith("/document")
    h.keys([KeyEvent(kind: Letter, ch: 'd', ctrl: true, alt: true)])
    check cursorSummary(h.state).find(":heading") >= 0
    h.keys([KeyEvent(kind: Letter, ch: 'n', ctrl: true, alt: true)])
    check cursorSummary(h.state).find("paragraph") >= 0
    check caretText(h) == "Hello"
    h.keys([KeyEvent(kind: Letter, ch: 'p', ctrl: true, alt: true)])
    check cursorSummary(h.state).find("heading") >= 0
    check caretText(h) == "1"
    h.keys([KeyEvent(kind: Letter, ch: 'f', ctrl: true, alt: true)])
    check h.state.caretState.selected
    check caretText(h) == "Hello"
    h.keys([KeyEvent(kind: Letter, ch: 'b', ctrl: true, alt: true)])
    check h.state.caretState.selected
    check caretText(h) == "1"
    h.keys([KeyEvent(kind: Letter, ch: 'd', ctrl: true, alt: true)])
    check not h.state.caretState.selected
    # Shift variant duplicates the selection (paragraph here).
    h.keys([KeyEvent(kind: Letter, ch: 'n', ctrl: true, alt: true)])
    h.keys([KeyEvent(kind: Letter, ch: 'd', ctrl: true, alt: true,
      shift: true)])
    let once = h.state.editorText().find("Hello")
    check once >= 0
    check h.state.editorText().find("Hello", once + 1) >= 0

  test "Ctrl+Alt+F selects the whole next sibling subtree":
    var h = start("a.nim", "## header\n\nimport std/os\nimport ellipse\n")
    h.clickCenter()
    check h.state.gotoRenderedPoint(0, 2)   # caret in the comment
    # C-M-F selects the whole import node.
    h.keys([KeyEvent(kind: Letter, ch: 'f', ctrl: true, alt: true)])
    check h.state.caretState.selected
    check cursorSummary(h.state).find(":import  ") >= 0
    h.keys([KeyEvent(kind: Letter, ch: 'b', ctrl: true, alt: true)])
    check cursorSummary(h.state).find(":comment  ") >= 0

  test "valid structural edits apply":
    var h = start("a.json", "{\"a\": 1, \"b\": 2}")
    h.clickCenter()
    check h.state.gotoRenderedPoint(1, 2)   # the "a" key string
    h.key(Up, alt = true)                   # expand to the pair
    check h.state.caretState.selected
    h.key(Backspace)                        # delete the pair
    check h.state.editorText().find("\"b\"") >= 0
    check h.state.editorText().find("\"a\"") < 0

  test "markdown text edit round-trips through render":
    var h = start("a.md", "# Title\n\nHello\n")
    h.clickCenter()
    check h.state.gotoRenderedPoint(2, 0)
    check caretText(h) == "Hello"
    h.key(End)
    h.typeText("!")
    check caretText(h) == "Hello!"
    check h.state.editorText() == "# Title\n\nHello!\n"

  test "nim splice mode preserves source, comments and formatting":
    let src = "## header comment\n\nimport std/os\n\nproc main() =\n  echo \"hi\"  # trailing\n"
    var h = start("a.nim", src)
    check h.state.editorText() == src
    h.clickCenter()
    check h.state.gotoRenderedPoint(5, 9)   # inside the "hi" string
    check caretText(h) == "hi"
    h.key(End)
    h.typeText("!")
    check caretText(h) == "hi!"
    check h.state.editorText().find("## header comment") >= 0
    check h.state.editorText().find("# trailing") >= 0
    check h.state.editorText().find("echo \"hi!\"") >= 0
    # Delete the import statement via structural selection.
    # (Col 8 is the std leaf; col 2 is on the import keyword tag.)
    check h.state.gotoRenderedPoint(2, 8)
    for _ in 0 ..< 6:
      if h.state.caretState.selected and
          cursorSummary(h.state).find(":import  ") >= 0:
        break
      h.key(Up, alt = true)
    check h.state.caretState.selected
    h.key(Backspace)
    check h.state.editorText().find("import std/os") < 0
    check h.state.editorText().find("## header comment") >= 0
    check h.state.editorText().find("# trailing") >= 0
    # An invalid identifier edit is rejected, text unchanged.
    check h.state.gotoRenderedPoint(4, 0)   # echo line (shifted up by the deletion)
    check caretText(h) == "echo"
    h.typeText("9")
    check caretText(h) == "echo"
    check h.state.message.len > 0
  test "Ctrl+O opens a pending line above, typing materializes it":
    var h = start("a.md", "# T\n\nHello world\n")
    h.clickCenter()
    check h.state.gotoRenderedPoint(2, 5)
    check caretText(h) == "Hello world"
    h.ctrlKey('o')
    # Pending line inserted above the paragraph, caret on it.
    check h.state.editorText() == "# T\n\n\nHello world\n"
    check cursorSummary(h.state).find("pending") >= 0
    h.typeText("big")
    h.key(Down)
    check cursorSummary(h.state).find("pending") < 0
    check h.state.editorText() == "# T\n\nbig\nHello world\n"
    check caretText(h) == "big Hello world"   # joined paragraph
    var n = start("a.nim", "proc main() =\n  echo \"one\"\n  echo \"two\"\n")
    n.clickCenter()
    check n.state.gotoRenderedPoint(1, 4)
    n.key(End)
    n.ctrlKey('o')
    check n.state.editorText() ==
      "proc main() =\n  \n  echo \"one\"\n  echo \"two\"\n"
    check cursorSummary(n.state).find("pending") >= 0
    n.typeText("echo \"mid\"")
    n.key(Down)
    check cursorSummary(n.state).find("pending") < 0
    check n.state.editorText().find("  echo \"mid\"\n  echo \"one\"") >= 0
    # Move the new line down across the original.
    check n.state.gotoRenderedPoint(1, 2)
    n.keys([KeyEvent(kind: Down, alt: true, shift: true)])
    let moved = n.state.editorText()
    check moved.find("echo \"one\"") < moved.find("echo \"mid\"")
    check caretText(n) == "echo"
    n.keys([KeyEvent(kind: Up, alt: true, shift: true)])
    let back = n.state.editorText()
    check back.find("echo \"mid\"") < back.find("echo \"one\"")
  test "Ctrl+K kills the subtree, Ctrl+Y yanks it back":
    var h = start("a.md", "# T\n\nHello\n")
    h.clickCenter()
    check h.state.gotoRenderedPoint(2, 0)
    h.key(Up, alt = true)
    check h.state.caretState.selected
    h.ctrlKey('k')
    check h.state.editorText().find("Hello") < 0
    h.ctrlKey('y')
    check h.state.editorText().find("Hello") >= 0
  test "nim comments are editable text":
    let src = "## header comment\n\nimport std/os\n\nproc main() =\n  echo \"hi\"  # trailing\n"
    var h = start("a.nim", src)
    h.clickCenter()
    check h.state.gotoRenderedPoint(0, 3)
    check caretText(h) == "## header comment"
    h.key(End)
    h.typeText("!")
    check caretText(h) == "## header comment!"
    check h.state.editorText().find("## header comment!") >= 0
    h.key(Enter)
    h.typeText("# second line")
    check h.state.editorText().find("# second line") >= 0
    check h.state.editorText().find("import std/os") >= 0

  test "pill outline geometry":
    let one = pillOutline([PillSeg(line: 0, x0: 10, x1: 60)], 22'f32)
    check one.len >= 8
    var minX = high(float32)
    var maxX = low(float32)
    var minY = high(float32)
    var maxY = low(float32)
    for p in one:
      minX = min(minX, p.x); maxX = max(maxX, p.x)
      minY = min(minY, p.y); maxY = max(maxY, p.y)
    check abs(minX - 4'f32) < 0.01'f32
    check abs(maxX - 66'f32) < 0.01'f32
    check abs(minY + 2'f32) < 0.01'f32
    check abs(maxY - 24'f32) < 0.01'f32
    let two = pillOutline([PillSeg(line: 0, x0: 10, x1: 100),
                           PillSeg(line: 1, x0: 10, x1: 40)], 22'f32)
    var mx2 = low(float32)
    var my2 = low(float32)
    for p in two:
      mx2 = max(mx2, p.x); my2 = max(my2, p.y)
    check abs(mx2 - 106'f32) < 0.01'f32
    check abs(my2 - 46'f32) < 0.01'f32
    check pillOutline([], 22'f32).len == 0

  test "pill outlines are simple polygons (earcut-safe)":
    # Tight steps: neighbouring lines differing by a few pixels make
    # short outline edges whose rounded corners used to meet at exact
    # duplicate midpoints.
    var tight: seq[PillSeg] = @[]
    for i in 0 ..< 12:
      let w = if i mod 2 == 0: 100'f32 else: 92'f32
      tight.add PillSeg(line: i, x0: 10, x1: 10 + w)
    checkSimpleOutline(pillOutline(tight, 22'f32))
    # Blank (zero-width) lines between wide ones.
    checkSimpleOutline(pillOutline([
      PillSeg(line: 0, x0: 10, x1: 210), PillSeg(line: 1, x0: 10, x1: 10),
      PillSeg(line: 2, x0: 10, x1: 210), PillSeg(line: 3, x0: 10, x1: 10),
      PillSeg(line: 4, x0: 10, x1: 60)], 22'f32))
    # Indent steps in and back out.
    checkSimpleOutline(pillOutline([
      PillSeg(line: 0, x0: 10, x1: 200), PillSeg(line: 1, x0: 26, x1: 180),
      PillSeg(line: 2, x0: 42, x1: 160), PillSeg(line: 3, x0: 26, x1: 180),
      PillSeg(line: 4, x0: 10, x1: 200)], 22'f32))
    # The whole of duck.nim as one root-node outline (fake 8px measure).
    let duckSrc = readFile(currentSourcePath.parentDir / ".." / ".." /
      "duck" / "src" / "duck.nim")
    var whole: seq[PillSeg] = @[]
    let duckLines = duckSrc.splitLines()
    for i in 0 ..< duckLines.len:
      let line = duckLines[i]
      var first = 0
      while first < line.len and line[first] in {' ', '\t'}: inc first
      var last = line.len
      while last > first and line[last - 1] in {' ', '\t'}: dec last
      if first >= last:
        whole.add PillSeg(line: i, x0: 10, x1: 10)
      else:
        whole.add PillSeg(line: i, x0: 10 + first.float32 * 8,
          x1: 10 + last.float32 * 8)
    checkSimpleOutline(pillOutline(whole, 22'f32))
  test "pill rubber band bridges blanks and never crosses itself":
    # A zero-width blank line between indented lines must not pinch
    # the band into a tab at the left margin: the band bridges the
    # blank at the neighbours' extent.
    let blanked = pillOutline([
      PillSeg(line: 0, x0: 50, x1: 210), PillSeg(line: 1, x0: 10, x1: 10),
      PillSeg(line: 2, x0: 50, x1: 210)], 22'f32)
    checkSimpleOutline(blanked)
    var mnX = high(float32)
    for p in blanked: mnX = min(mnX, p.x)
    check abs(mnX - 44'f32) < 0.01'f32
    # Neighbouring lines with disjoint x ranges.
    checkSimpleOutline(pillOutline([
      PillSeg(line: 0, x0: 100, x1: 200),
      PillSeg(line: 1, x0: 10, x1: 20)], 22'f32))
    # A gap of missing lines between segments.
    checkSimpleOutline(pillOutline([
      PillSeg(line: 0, x0: 10, x1: 100),
      PillSeg(line: 3, x0: 10, x1: 40)], 22'f32))
    # Unsorted input with a duplicated line still yields one loop.
    let shuffled = pillOutline([
      PillSeg(line: 1, x0: 10, x1: 40), PillSeg(line: 0, x0: 50, x1: 100),
      PillSeg(line: 0, x0: 10, x1: 20)], 22'f32)
    checkSimpleOutline(shuffled)
    var mxX2 = low(float32)
    var mxY2 = low(float32)
    for p in shuffled:
      mxX2 = max(mxX2, p.x); mxY2 = max(mxY2, p.y)
    check abs(mxX2 - 106'f32) < 0.01'f32
    check abs(mxY2 - 46'f32) < 0.01'f32
    # Deterministic fuzz over indents, widths (incl. zero), line
    # gaps and tiny steps.
    var rng = 0x2545F491'u32
    proc rnd(modulus: int): int =
      rng = rng * 1664525'u32 + 1013904223'u32
      int((rng shr 16) mod uint32(modulus))
    for trial in 0 ..< 300:
      var segs: seq[PillSeg] = @[]
      let n = 1 + rnd(12)
      var line = 0
      for i in 0 ..< n:
        if rnd(4) == 0: inc line   # occasionally skip a line
        let ind = [0'f32, 9, 18, 27, 40][rnd(5)]
        let w = [0'f32, 4, 11, 30, 90, 260][rnd(6)]
        segs.add PillSeg(line: line, x0: 10 + ind, x1: 10 + ind + w)
        inc line
      checkSimpleOutline(pillOutline(segs, 22'f32))
proc pillSmoke() =
  ## Manual GPU check (run with --gpu-smoke): renders the editor with a
  ## real font and asserts the accent pill border reached the canvas.
  doAssert initEllipseVideo(offscreen = true), $getError()
  defer: sdl3.quit()
  var h: Harness
  h.artist = createArtist2D(nil, vec2(1280, 720))
  defer: h.artist.close()
  h.canvas = h.artist.createCanvas(1280, 720)
  h.ui.theme = darkWidgets()
  h.ui.font = h.artist.loadWidgetFontData(
    readFile(currentSourcePath.parentDir / ".." / "assets/fonts/inter/Inter-Regular.ttf"),
    [readFile(currentSourcePath.parentDir / ".." / "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")])
  let d = driverForPath("a.md")
  let r = tryTreeEditor(d, "a.md",
    "# Title\n\nHello world, this is a paragraph.\n\n- one\n- two\n",
    defaultCodecLimits())
  doAssert r.ok, r.message
  h.state = r.state
  h.idle()
  h.settle()
  h.ui.gui.damageAll()
  h.idle()
  let pixels = h.artist.readPixels(h.canvas)
  var accent = 0
  var raw = newString(pixels.len * 4)
  for i, p in pixels:
    raw[i * 4] = char(p.r)
    raw[i * 4 + 1] = char(p.g)
    raw[i * 4 + 2] = char(p.b)
    raw[i * 4 + 3] = char(p.a)
    if int(p.b) > 150 and int(p.b) > int(p.r) + 30 and int(p.g) > int(p.r) + 20:
      inc accent
  writeFile("/tmp/tree-pill-smoke.rgba", raw)
  echo "accent pixels: ", accent
  doAssert accent > 50, "pill border did not paint"
  # Paint every node of the markdown sample too.
  for nd4 in h.state.cursor.rootNode.descendants:
    discard h.state.cursor.gotoNode(nd4)
    h.ui.gui.damageAll()
    h.idle()
  echo "painted all markdown nodes without crashing"
  doAssert h.state.gotoRenderedPoint(2, 5)   # caret mid-paragraph
  h.ui.gui.damageAll()
  h.idle()
  # Nim splice mode on the real duck.nim: cursor on the first proc.
  let nimSrc = readFile(currentSourcePath.parentDir / ".." / ".." /
    "duck" / "src" / "duck.nim")
  let nd = driverForPath("duck.nim")
  let nr = tryTreeEditor(nd, "duck.nim", nimSrc, defaultCodecLimits())
  doAssert nr.ok, nr.message
  var h2: Harness
  h2.artist = h.artist
  h2.canvas = h.canvas
  h2.ui.theme = darkWidgets()
  h2.ui.font = h.ui.font
  h2.state = nr.state
  let procs = h2.state.cursor.rootNode.findAll(proc(n: Node): bool =
    n.nodeType == "proc")
  doAssert procs.len > 0
  doAssert h2.state.gotoRenderedPoint(17, 12)   # caret inside proc load
  h2.idle()
  h2.settle()
  h2.ui.gui.damageAll()
  h2.idle()
  let nimPixels = h2.artist.readPixels(h2.canvas)
  var nimRaw = newString(nimPixels.len * 4)
  var nimAccent = 0
  for i, p in nimPixels:
    nimRaw[i * 4] = char(p.r)
    nimRaw[i * 4 + 1] = char(p.g)
    nimRaw[i * 4 + 2] = char(p.b)
    nimRaw[i * 4 + 3] = char(p.a)
    if int(p.b) > 150 and int(p.b) > int(p.r) + 30 and
        int(p.g) > int(p.r) + 20:
      inc nimAccent
  # Root cursor on duck.nim (the open-file path) must also paint.
  var h3: Harness
  h3.artist = h.artist
  h3.canvas = h.canvas
  h3.ui.theme = darkWidgets()
  h3.ui.font = h.ui.font
  let rr = tryTreeEditor(nd, "duck.nim", nimSrc, defaultCodecLimits())
  doAssert rr.ok, rr.message
  h3.state = rr.state
  h3.idle()
  h3.settle()
  h3.ui.gui.damageAll()
  h3.idle()
  echo "root nim frame painted without crashing"
  # Painting must survive every selectable node, not just proc/root.
  let allNimNodes = h3.state.cursor.rootNode.descendants
  for nd3 in allNimNodes:
    discard h3.state.cursor.gotoNode(nd3)
    h3.ui.gui.damageAll()
    h3.idle()
  echo "painted all ", allNimNodes.len, " nim nodes without crashing"
  discard h3.state.gotoRenderedPoint(17, 12)
  h3.frame(WidgetInput(pointer: vec2(-1, -1),
    keys: @[KeyEvent(kind: Letter, ch: 'o', ctrl: true)]))
  h3.ui.gui.damageAll()
  h3.idle()
  echo "painted pending line without crashing: ",
    h3.state.editorText().splitLines()[17 ..< 20].join("|")
  writeFile("/tmp/tree-nim-smoke.rgba", nimRaw)
  echo "nim accent pixels: ", nimAccent
  doAssert nimAccent > 50, "nim pill border did not paint"

if commandLineParams().contains("--gpu-smoke"):
  pillSmoke()
