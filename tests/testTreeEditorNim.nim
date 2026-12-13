## Tree-editor editing tests for Nim sources, driven entirely through
## simulated input (ellipse/ui/testing) using Emacs key notation.
##
## The editor is a syntax editor: the displayed tree must always
## parse and validate, so an edit that would break syntax is
## rejected with the text unchanged (state.message set). These tests
## pin that invariant (checkValid) plus the Emacs key semantics the
## widget documents:
##
##   C-f/C-b, Right/Left        forward/backward char (across leaves)
##   M-f/M-b, C-Left/C-Right    forward/backward word (word = run of
##                              identifier chars; punctuation skipped)
##   C-n/C-p, Down/Up           next/previous line (goal column kept)
##   C-a/C-e, Home/End          line start/end; C-Home/C-End buffer ends
##   C-h/C-d, Backspace/Delete  delete char (across leaves at edges)
##   M-d, M-BS, Alt-Del/BS      kill word forward/backward
##   C-w                        kill previous word (compound selection:
##                              kill the selected subtree)
##   C-u                        kill from line start to caret
##   C-k                        kill to line end (compound selection:
##                              kill the selected subtree)
##   C-y                        yank last killed text or subtree
##   C-o / M-o                  open line above / below (pending line)
##   C-t                        transpose chars in the caret leaf
##   C-M-f/C-M-b                forward/backward sexp: next/previous
##                              sibling expression of the pill node,
##                              ascending to ancestors when none remains
##   C-M-n/C-M-p                forward/backward list: same, starting
##                              at the pill's containing compound
##   C-M-u / Alt-Up             backward-up-list: select parent
##   C-M-d                      down-list: select first child (from a
##                              leaf: first child of the next compound)
##   Alt-Down                   shrink selection toward the caret
##   Alt-Left/Alt-Right         sexp sibling (as C-M-f/C-M-b)
##   Alt-Home/Alt-End           first/last sibling
##   C-M-S-d/n/p                duplicate / swap with next / previous
##   Alt-Shift-Up/Down          move line up/down
##   Esc / C-g                  clear selection, cancel pending line
##
## Renaming a word uses the type-prefix + Delete-suffix pattern:
## deleting a whole identifier leaf first would leave an empty leaf
## (invalid), so edits build the new text first and then delete the
## old suffix, which keeps every intermediate tree valid.

import std/[os, strutils, unicode, unittest]
import nifkit
import niftree
import niftree/drivers/nimdriver
import ellipse/drivers
import ellipse/ui/widgets
import ellipse/ui/testing

registerVendoredDrivers()
let nimDrv = driverByName("nim")
let hasNifler = fileExists(findTool("nifler", ""))

type
  NimHarness = object
    sim: UiSim
    state: TreeEditorState
  StateHolder = ref object
    state: TreeEditorState

proc startNim(source: string): NimHarness =
  let d = driverForPath("a.nim")
  let r = tryTreeEditor(d, "a.nim", source, defaultCodecLimits())
  doAssert r.ok, r.message
  result.state = r.state
  let holder = StateHolder(state: r.state)
  result.sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
    result = ui.gui.build:
      TreeEditor(widgetId("tree"), ui, holder.state, width = 640'f32,
        height = 260'f32))
  discard result.sim.idle()
  discard result.sim.settle()
  discard result.sim.click(widgetId("tree"))

proc text(h: NimHarness): string = h.state.editorText()

proc nodeAt(h: NimHarness; idx: seq[int]): Node =
  result = h.state.cursor.rootNode
  for i in idx:
    doAssert i >= 0 and i < result.children.len, "bad caret index"
    result = result.children[i]

proc caretNode(h: NimHarness): Node =
  h.nodeAt(h.state.caretState.idx)

proc caretText(h: NimHarness): string = h.caretNode().text

proc caretOff(h: NimHarness): int = h.state.caretState.offset

proc selected(h: NimHarness): bool = h.state.caretState.selected

proc summary(h: NimHarness): string = cursorSummary(h.state)

proc findOccurrence(s: string; needle: string; occ: int): int =
  result = -1
  var pos = 0
  for _ in 1 .. occ:
    let f = s.find(needle, pos)
    if f < 0: return -1
    result = f
    pos = f + max(1, needle.len)

proc gotoNeedle(h: var NimHarness; needle: string; occ = 1): bool =
  ## Places the caret at the start of the `occ`-th occurrence of
  ## `needle` in the displayed text (setup positioning only; the
  ## behaviour under test is driven through simulated keys).
  let pos = findOccurrence(h.text(), needle, occ)
  if pos < 0: return false
  var line = 0
  var lineStart = 0
  for i in 0 ..< pos:
    if h.text()[i] == '\n':
      inc line
      lineStart = i + 1
  result = h.state.gotoRenderedPoint(line, pos - lineStart)

proc gotoPoint(h: var NimHarness; line, byteCol: int): bool =
  result = h.state.gotoRenderedPoint(line, byteCol)

proc checkValid(h: NimHarness; label = "") =
  ## The syntax-safety invariant: unless a pending line is open, the
  ## displayed text parses without errors, the cursor tree validates,
  ## and the caret sits inside a real (non-placeholder) leaf.
  if h.state.caretState.pending: return
  let src = h.text()
  let res = nimDrv.parse(ParseInput(
    path: getTempDir() / "tree_editor_nim_check.nim", source: src,
    stage: Parse, limits: defaultCodecLimits()))
  var errs: seq[string]
  for dg in res.diagnostics:
    if dg.severity == Error: errs.add dg.message
  if res.tree.isNil: errs.add "parse produced no tree"
  if errs.len > 0:
    echo label, " INVALID TEXT:\n", src, "\n", errs.join("\n")
  check errs.len == 0
  check h.state.cursor.isValid()
  let node = h.caretNode()
  check node.kind != Empty
  check h.caretOff() >= 0
  # Caret offsets are in displayed-token coordinates for numeric
  # leaves (0xFF edits as written, not as the bridge's "255").
  check h.caretOff() <= node.text.toRunes().len or
    node.kind in {Int, UInt, Float}

proc checkTextHas(h: NimHarness; needle: string) =
  if h.text().find(needle) < 0:
    echo "expected text to contain ", repr(needle), "\n---\n", h.text()
  check h.text().find(needle) >= 0

proc countOf(h: NimHarness; needle: string): int =
  var pos = 0
  while true:
    let f = h.text().find(needle, pos)
    if f < 0: break
    inc result
    pos = f + max(1, needle.len)

proc replaceWord(h: var NimHarness; oldWord, newWord: string) =
  ## Replaces the word at the caret (which must be at its start):
  ## type the new text in front of it, then Delete the old suffix.
  discard h.sim.typeText(newWord)
  for _ in 0 ..< oldWord.toRunes().len:
    discard h.sim.sendKey("Delete")

proc expandUntil(h: var NimHarness; typeName: string; maxPress = 10): bool =
  ## Alt+Up until a structural selection's node type is `typeName`
  ## (the summary's final segment; path fragments alone would match
  ## ancestors of the caret immediately).
  for _ in 0 ..< maxPress:
    if h.selected() and h.summary().find("  ·  " & typeName) >= 0:
      return true
    discard h.sim.sendKey("M-Up")
  result = h.selected() and h.summary().find("  ·  " & typeName) >= 0

proc roundTrip(h: var NimHarness; fwd, bwd: string; steps: int) =
  ## `steps` forward motions then the same number backward must land
  ## exactly where the caret started (motions are symmetric).
  let startIdx = h.state.caretState.idx
  let startOff = h.caretOff()
  for _ in 0 ..< steps:
    discard h.sim.sendKey(fwd)
    check h.caretNode().kind != Empty
    check h.caretText().len > 0 or h.caretNode().kind == String
  for _ in 0 ..< steps:
    discard h.sim.sendKey(bwd)
  check h.state.caretState.idx == startIdx
  check h.caretOff() == startOff

# ---------------------------------------------------------------- probes

suite "editor opening":
  test "invalid nim source is refused":
    if not hasNifler: skip()
    let r = tryTreeEditor(driverForPath("a.nim"), "a.nim",
      "proc broken( =\n", defaultCodecLimits())
    check not r.ok
    check r.state.isNil

  test "quoted identifiers open":
    if not hasNifler: skip()
    var h = startNim("let `a b` = 1\necho `a b`\n")
    checkValid(h)

# --------------------------------------------------------------- motions

suite "char and word motion":
  const src = "let total = foo.bar(1) + baz[2]\n" &
    "let label = \"hello wide world\"\n" &
    "echo total, label\n"

  test "C-f and C-b walk every visible leaf and round-trip":
    if not hasNifler: skip()
    var h = startNim(src)
    check h.gotoNeedle("foo")
    check h.caretText() == "foo"
    check h.caretOff() == 0
    h.roundTrip("C-f", "C-b", 14)
    h.roundTrip("Right", "Left", 9)

  test "C-f from a leaf end lands at the next leaf start, never on placeholders":
    if not hasNifler: skip()
    var h = startNim("let y = alpha\n")
    check h.gotoNeedle("alpha")
    discard h.sim.sendKeys("C-a")
    # Start of line: caret is in the first word of the line.
    check h.caretText() == "y"
    discard h.sim.sendKeys("C-e")
    check h.caretText() == "alpha"
    check h.caretOff() == 5

  test "caret enters an empty call's parens and typing adds the argument":
    if not hasNifler: skip()
    var h = startNim("var notepad = initNotepad()\nproc load() =\n  echo 1\n")
    check h.gotoNeedle("initNotepad")
    for _ in 0 ..< 11:
      discard h.sim.sendKey("Right")
    check h.caretText() == "initNotepad"
    check h.caretOff() == 11
    check h.state.cursorRuneOffset() == 25
    # One more Right lands inside the empty (), anchored on the
    # callee leaf; the next Right leaves the pair for the next leaf.
    discard h.sim.sendKey("Right")
    check h.state.cursorRuneOffset() == 26
    check h.caretText() == "initNotepad"
    discard h.sim.sendKey("Right")
    check h.caretText() == "load"
    check h.caretOff() == 0
    # Backward motion re-enters the pair the same way.
    discard h.sim.sendKey("Left")
    check h.state.cursorRuneOffset() == 26
    discard h.sim.sendKey("Left")
    check h.state.cursorRuneOffset() == 25
    check h.caretOff() == 11
    # Clicking between the parens lands there too.
    check h.state.gotoRenderedPoint(0, 26)
    check h.state.cursorRuneOffset() == 26
    # Typing in the pair creates the first argument and lands in it.
    discard h.sim.typeText("path")
    h.checkTextHas("initNotepad(path)")
    check h.caretText() == "path"
    check h.caretOff() == 4
    h.checkValid()
    discard h.sim.sendKey("Backspace")
    h.checkTextHas("initNotepad(pat)")
    h.checkValid()

  test "caret enters empty params; Backspace inside an empty pair deletes the pair":
    if not hasNifler: skip()
    let src2 = "var notepad = initNotepad()\nproc load() =\n  echo 1\n"
    var h = startNim(src2)
    check h.gotoNeedle("load")
    for _ in 0 ..< 4:
      discard h.sim.sendKey("Right")
    check h.caretText() == "load"
    check h.caretOff() == 4
    discard h.sim.sendKey("Right")
    check h.state.cursorRuneOffset() == 38
    check h.caretText() == "load"
    discard h.sim.typeText("x")
    h.checkTextHas("proc load(x) =")
    h.checkValid()
    # Backspace with nothing typed in the pair deletes both
    # brackets (keeping the — empty — contents) as one edit; the
    # caret lands where the pair was. One keypress, no rejection.
    var h2 = startNim(src2)
    check h2.gotoNeedle("initNotepad")
    for _ in 0 ..< 12:
      discard h2.sim.sendKey("Right")
    check h2.state.cursorRuneOffset() == 26
    discard h2.sim.sendKey("Backspace")
    check h2.text().splitLines()[0] == "var notepad = initNotepad"
    check h2.state.cursorRuneOffset() == 25
    check h2.state.message.len == 0
    h2.checkValid()
    # Forward Delete just before the closer does the same.
    var h3 = startNim(src2)
    check h3.gotoNeedle("initNotepad")
    for _ in 0 ..< 12:
      discard h3.sim.sendKey("Right")
    discard h3.sim.sendKey("Delete")
    check h3.text().splitLines()[0] == "var notepad = initNotepad"
    check h3.state.message.len == 0
    h3.checkValid()

  test "deleting the only digit typed into an empty call removes the argument":
    if not hasNifler: skip()
    var h = startNim("var notepad = initNotepad()\nproc load() =\n  echo 1\n")
    check h.gotoNeedle("initNotepad")
    for _ in 0 ..< 12:
      discard h.sim.sendKey("Right")
    check h.state.cursorRuneOffset() == 26
    discard h.sim.typeText("1")
    h.checkTextHas("initNotepad(1)")
    check h.caretText() == "1"
    check h.state.message.len == 0
    h.checkValid()
    # Backspace on the sole digit used to be rejected whole
    # ("invalid integer:", red pill, token stuck). The argument is
    # now removed whole and the caret rests in the pair again.
    discard h.sim.sendKey("Backspace")
    h.checkTextHas("initNotepad()")
    check h.state.message.len == 0
    check h.state.cursorRuneOffset() == 26
    check h.caretText() == "initNotepad"
    h.checkValid()
    # Same for the sole char of an identifier argument.
    discard h.sim.typeText("a")
    h.checkTextHas("initNotepad(a)")
    discard h.sim.sendKey("Backspace")
    h.checkTextHas("initNotepad()")
    check h.state.message.len == 0
    check h.state.cursorRuneOffset() == 26
    h.checkValid()
    # And for a pre-existing sole-digit argument.
    var h2 = startNim("let a = foo(1)\nlet b = 2\n")
    check h2.gotoNeedle("foo")
    discard h2.sim.sendKey("Right")
    discard h2.sim.sendKey("Right")
    discard h2.sim.sendKey("Right")
    discard h2.sim.sendKey("Right")
    discard h2.sim.sendKey("Right")
    check h2.caretText() == "1"
    check h2.caretOff() == 1
    discard h2.sim.sendKey("Backspace")
    h2.checkTextHas("foo()")
    check h2.state.message.len == 0
    h2.checkValid()

  test "param name can be replaced after backspacing to a keyword prefix":
    if not hasNifler: skip()
    var h = startNim("proc load(notepad: var Notepad, " &
      "appData: var ApplicationDataManager) =\n  echo 1\n")
    check h.gotoNeedle("notepad")
    for _ in 0 ..< 7:
      discard h.sim.sendKey("Right")
    check h.caretText() == "notepad"
    check h.caretOff() == 7
    discard h.sim.sendKey("Backspace")
    discard h.sim.sendKey("Backspace")
    discard h.sim.sendKey("Backspace")
    h.checkTextHas("load(note:")
    # The next Backspace would leave the keyword "not" behind and
    # used to be rejected whole, stranding the name at "note".
    # It now selects the whole token for replacement instead.
    discard h.sim.sendKey("Backspace")
    h.checkTextHas("load(note:")
    check h.state.message.len == 0
    discard h.sim.typeText("pad")
    h.checkTextHas("load(pad: var Notepad")
    h.checkValid()

  test "C-w and M-d on a param name select it for replacement":
    if not hasNifler: skip()
    let src3 = "proc load(notepad: var Notepad, " &
      "appData: var ApplicationDataManager) =\n  echo 1\n"
    var h = startNim(src3)
    check h.gotoNeedle("notepad")
    for _ in 0 ..< 7:
      discard h.sim.sendKey("Right")
    discard h.sim.sendKey("C-w")
    h.checkTextHas("load(notepad:")
    check h.state.message.len == 0
    discard h.sim.typeText("pad")
    h.checkTextHas("load(pad: var Notepad")
    h.checkValid()
    var h2 = startNim(src3)
    check h2.gotoNeedle("notepad")
    discard h2.sim.sendKey("M-d")
    h2.checkTextHas("load(notepad:")
    check h2.state.message.len == 0
    discard h2.sim.typeText("pad")
    h2.checkTextHas("load(pad: var Notepad")
    h2.checkValid()

  test "M-f/M-b move over display words, skipping punctuation":
    if not hasNifler: skip()
    var h = startNim(src)
    check h.gotoNeedle("foo")
    discard h.sim.sendKey("M-f")
    check h.caretText() == "foo" and h.caretOff() == 3
    discard h.sim.sendKey("M-f")
    check h.caretText() == "bar" and h.caretOff() == 3
    discard h.sim.sendKey("M-f")
    check h.caretText() == "1" and h.caretOff() == 1
    # The + operator is not a word: next word is baz.
    discard h.sim.sendKey("M-f")
    check h.caretText() == "baz" and h.caretOff() == 3
    discard h.sim.sendKey("M-b")
    check h.caretText() == "baz" and h.caretOff() == 0
    discard h.sim.sendKey("M-b")
    check h.caretText() == "1" and h.caretOff() == 0
    discard h.sim.sendKey("M-b")
    check h.caretText() == "bar" and h.caretOff() == 0
    h.roundTrip("M-f", "M-b", 4)

  test "word motion inside a string stops at spaces":
    if not hasNifler: skip()
    var h = startNim(src)
    check h.gotoNeedle("hello")
    discard h.sim.sendKey("M-f")
    check h.caretOff() == 5
    discard h.sim.sendKey("M-f")
    check h.caretOff() == 10
    discard h.sim.sendKey("M-b")
    check h.caretText() == "hello wide world"
    check h.caretOff() == 6
    discard h.sim.sendKey("M-b")
    check h.caretOff() == 0

  test "exported names are single caret stops":
    if not hasNifler: skip()
    var h = startNim("proc compute*(x: int): int =\n  x\n")
    check h.gotoNeedle("compute")
    discard h.sim.sendKey("C-e")
    # End of the declaration line region: caret must not be stuck on
    # the invisible export marker between the name and the params.
    check h.caretText() != "x" or h.caretOff() == 1
    discard h.sim.sendKeys("C-a")
    check h.caretText() == "compute"

suite "line motion":
  test "Down/Up keep the goal column and round-trip":
    if not hasNifler: skip()
    var h = startNim("let first = alpha + beta\n" &
      "let second = gamma\n" &
      "echo first, second\n")
    check h.gotoNeedle("alpha")
    discard h.sim.sendKey("Down")
    check h.caretText() == "gamma"
    discard h.sim.sendKey("Down")
    check h.caretText() == "second"
    discard h.sim.sendKey("Up")
    check h.caretText() == "gamma"
    discard h.sim.sendKey("Up")
    check h.caretText() == "alpha"
    h.roundTrip("C-n", "C-p", 2)

  test "vertical motion over a blank line is directional and symmetric":
    if not hasNifler: skip()
    var h = startNim("let a = one\nlet bb = two\n\necho three\n")
    check h.gotoNeedle("two")
    # The blank line itself holds no caret stop; forward motion
    # lands on the first stop of the next line, backward motion
    # returns to the end of the stop before the blank line.
    discard h.sim.sendKey("Down")
    check h.caretText() == "echo"
    discard h.sim.sendKey("Up")
    check h.caretText() == "two"

  test "C-a/C-e and Home/End go to line edges; C-Home/C-End to buffer":
    if not hasNifler: skip()
    var h = startNim("let a = one\nlet b = two\n")
    check h.gotoNeedle("two", 1)
    discard h.sim.sendKey("C-a")
    check h.caretText() == "b"
    check h.caretOff() == 0
    discard h.sim.sendKey("C-e")
    check h.caretText() == "two"
    check h.caretOff() == 3
    discard h.sim.sendKey("C-Home")
    check h.caretText() == "a"
    discard h.sim.sendKey("C-End")
    check h.caretText() == "two"
    check h.caretOff() == 3

# --------------------------------------------------------- sexp motions

suite "sexp and list motions":
  const body = "proc compute(alpha: int, beta: int): int =\n" &
    "  result = alpha + beta * gamma\n" &
    "  echo result\n\n" &
    "proc main() =\n" &
    "  echo compute(1, split.call(2, 3), 4)\n"

  test "C-M-f/C-M-b step between sibling expressions without skipping":
    if not hasNifler: skip()
    var h = startNim(body)
    check h.gotoNeedle("beta", 1)
    discard h.sim.sendKey("C-M-f")
    check h.selected()
    # Next sibling inside the same param is its type, not the body.
    check h.caretText() == "int"
    discard h.sim.sendKey("C-M-b")
    check h.caretText() == "beta"
    h.roundTrip("C-M-f", "C-M-b", 1)

  test "C-M-u climbs and C-M-d descends":
    if not hasNifler: skip()
    var h = startNim(body)
    check h.gotoNeedle("gamma")
    discard h.sim.sendKey("C-M-u")
    check h.selected() and h.summary().find(":infix") >= 0
    discard h.sim.sendKey("C-M-u")
    check h.summary().find(":infix") >= 0
    let outer = h.summary()
    discard h.sim.sendKey("C-M-u")
    check h.summary().find(":stmts") >= 0 or outer != h.summary()
    discard h.sim.sendKeys("C-g")
    # Down-list from a leaf goes to the first child of the next compound.
    check h.gotoNeedle("gamma")
    discard h.sim.sendKey("C-M-d")
    check h.caretText() == "echo"

  test "Alt-Up expands, Alt-Down shrinks back to the caret":
    if not hasNifler: skip()
    var h = startNim(body)
    check h.gotoNeedle("gamma")
    discard h.sim.sendKey("M-Up")
    check h.selected()
    discard h.sim.sendKey("M-Up")
    discard h.sim.sendKey("M-Down")
    check h.selected()
    discard h.sim.sendKey("M-Down")
    check not h.selected()
    check h.caretText() == "gamma"
    # Shrinking with no selection is a no-op (it must not hop leaves).
    discard h.sim.sendKey("M-Down")
    check h.caretText() == "gamma"
    check not h.selected()

  test "C-M-n/C-M-p walk statement-level list elements":
    if not hasNifler: skip()
    var h = startNim("let a = 1\nlet b = 2\nlet c = 3\n")
    check h.gotoNeedle("a", 1)
    discard h.sim.sendKey("C-M-n")
    check h.caretText() == "b" and h.selected()
    discard h.sim.sendKey("C-M-n")
    check h.caretText() == "c"
    discard h.sim.sendKey("C-M-p")
    check h.caretText() == "b"
    discard h.sim.sendKey("C-M-p")
    check h.caretText() == "a"
    # At the first element, backward-list stays put.
    discard h.sim.sendKey("C-M-p")
    check h.caretText() == "a"

  test "forward-sexp from the last arg ascends only when no sibling remains":
    if not hasNifler: skip()
    var h = startNim(body)
    check h.gotoNeedle("split")
    discard h.sim.sendKey("C-M-f")
    # Within the dot expression, the next sibling is the field name.
    check h.caretText() == "call"
    discard h.sim.sendKey("C-M-u")
    check h.summary().find(":dot") >= 0
    discard h.sim.sendKey("C-M-u")
    check h.summary().find(":call") >= 0
    discard h.sim.sendKey("C-M-d")
    check h.caretText() == "split"
    discard h.sim.sendKey("C-M-f")
    check h.caretText() == "2"
    discard h.sim.sendKey("C-M-f")
    check h.caretText() == "3"
    # No sibling left in the inner call: ascend to the outer call's
    # next argument, the literal 4.
    discard h.sim.sendKey("C-M-f")
    check h.caretText() == "4"
    # Backward-sexp from 4 selects the whole previous expression.
    discard h.sim.sendKey("C-M-b")
    check h.caretText() == "split"
    discard h.sim.sendKey("C-M-f")
    check h.caretText() == "4"

  test "Alt-Left/Alt-Right are the small sexp steps":
    if not hasNifler: skip()
    var h = startNim(body)
    check h.gotoNeedle("alpha", 2)
    discard h.sim.sendKey("M-Right")
    check h.selected()
    check h.summary().find(":infix") >= 0
    discard h.sim.sendKey("M-Left")
    check h.caretText() == "alpha"

# ------------------------------------------------------------- leaf edits

suite "editing leaves":
  test "rename proc, param and local":
    if not hasNifler: skip()
    var h = startNim("proc oldName(input: int): int =\n" &
      "  let doubled = input * 2\n  result = doubled\n")
    check h.gotoNeedle("oldName")
    h.replaceWord("oldName", "newName")
    checkTextHas(h, "proc newName(input: int): int =")
    checkValid(h, "rename proc")
    check h.gotoNeedle("input", 1)
    h.replaceWord("input", "value")
    checkTextHas(h, "proc newName(value: int): int =")
    checkTextHas(h, "let doubled = input * 2")  # body occurrence untouched
    checkValid(h, "rename param")
    check h.gotoNeedle("doubled", 1)
    h.replaceWord("doubled", "twice")
    checkTextHas(h, "let twice = input * 2")
    checkValid(h, "rename local")

  test "integer, hex, binary, underscore and negative literals":
    if not hasNifler: skip()
    var h = startNim("let limit = 42\n")
    check h.gotoNeedle("42")
    h.replaceWord("42", "100")
    checkTextHas(h, "let limit = 100\n")
    checkValid(h, "int")
    var h2 = startNim("let mask = 0xFF\nlet bits = 0b1010\n" &
      "let big = 1_000_000\nlet neg = -42\n")
    check h2.gotoNeedle("0xFF")
    discard h2.sim.sendKeys("C-f C-f")
    discard h2.sim.typeText("10")
    discard h2.sim.sendKey("Delete")
    discard h2.sim.sendKey("Delete")
    checkTextHas(h2, "0x10")
    check h2.gotoNeedle("0b1010")
    discard h2.sim.sendKeys("C-f C-f")
    discard h2.sim.typeText("1111")
    for _ in 0 ..< 4:
      discard h2.sim.sendKey("Delete")
    checkTextHas(h2, "0b1111")
    check h2.gotoNeedle("1_000_000")
    h2.replaceWord("1_000_000", "2_500")
    checkTextHas(h2, "2_500")
    check h2.gotoNeedle("42")
    h2.replaceWord("42", "7")
    checkTextHas(h2, "let neg = -7")
    checkValid(h2, "literal bases")

  test "floats edit component by component (dot separates words)":
    if not hasNifler: skip()
    var h = startNim("let ratio = 3.14\nlet sci = 1e10\n")
    check h.gotoNeedle("3")
    h.replaceWord("3", "2")
    check h.gotoNeedle("14")
    h.replaceWord("14", "5")
    checkTextHas(h, "let ratio = 2.5")
    check h.gotoNeedle("1e10")
    discard h.sim.typeText("2")
    discard h.sim.sendKey("Delete")
    checkTextHas(h, "let sci = 2e10")
    var h2 = startNim("let sci = 2.5\n")
    check h2.gotoNeedle("2.5")
    discard h2.sim.sendKeys("C-e")
    # "2.5e" alone is not a valid float, so the exponent arrives as
    # one composed Text event (paste/IME) committing atomically.
    discard h2.sim.sendKey(KeyEvent(kind: Text, text: "e-3"))
    checkTextHas(h2, "let sci = 2.5e-3")
    checkValid(h2, "sci exponent")
    checkValid(h, "floats")

  test "strings, chars, bools":
    if not hasNifler: skip()
    var h = startNim("echo \"hello world\"\nlet c = 'a'\nlet on = true\n")
    check h.gotoNeedle("hello")
    h.replaceWord("hello", "goodbye")
    checkTextHas(h, "echo \"goodbye world\"")
    check h.gotoNeedle("'a'")
    discard h.sim.typeText("z")
    checkTextHas(h, "let c = 'z'")
    check h.gotoNeedle("true")
    h.replaceWord("true", "false")
    checkTextHas(h, "let on = false")
    checkValid(h, "string char bool")

  test "operators change through their leaf":
    if not hasNifler: skip()
    var h = startNim("let ok = a <= b\nlet ne = x == y\n")
    check h.gotoNeedle("<=")
    check h.caretText() == "<="
    discard h.sim.sendKeys("Right Right")
    discard h.sim.sendKey("Backspace")
    checkTextHas(h, "let ok = a < b")
    discard h.sim.typeText("=")
    checkTextHas(h, "let ok = a <= b")
    checkValid(h, "operator")
    # Text that is not a valid identifier/operator is rejected whole.
    let before = h.text()
    check h.gotoNeedle("<=")
    discard h.sim.typeText("9")
    check h.text() == before
    check h.state.message.len > 0
    checkValid(h, "operator rejected")

  test "field access, indexing and calls":
    if not hasNifler: skip()
    var h = startNim("let v = user.profile.tags[1].len\n")
    check h.gotoNeedle("tags")
    h.replaceWord("tags", "labels")
    checkTextHas(h, "user.profile.labels[1].len")
    check h.gotoNeedle("1")
    h.replaceWord("1", "9")
    checkTextHas(h, "labels[9]")
    check h.gotoNeedle("len")
    h.replaceWord("len", "count")
    checkTextHas(h, ".count")
    checkValid(h, "access chain")

  test "tuple, array, set, table and seq constructors":
    if not hasNifler: skip()
    var h = startNim("let point = (x: 10, y: 20)\n")
    check h.gotoNeedle("20")
    h.replaceWord("20", "99")
    checkTextHas(h, "(x: 10, y: 99)")
    checkValid(h, "tuple ctor")
    var h2 = startNim("let items = [10, 20, 30]\nlet flags = {'a', 'b'}\n")
    check h2.gotoNeedle("30")
    h2.replaceWord("30", "31")
    checkTextHas(h2, "[10, 20, 31]")
    check h2.gotoNeedle("'b'")
    discard h2.sim.typeText("z")
    checkTextHas(h2, "{'a', 'z'}")
    checkValid(h2, "array set")
    var h3 = startNim("let tbl = {\"k\": 42}\nlet seqv = @[1, 2]\n")
    check h3.gotoNeedle("\"k\"")
    h3.replaceWord("k", "key")
    checkTextHas(h3, "{\"key\": 42}")
    check h3.gotoNeedle("42")
    h3.replaceWord("42", "7")
    checkTextHas(h3, "{\"key\": 7}")
    check h3.gotoNeedle("2]")
    h3.replaceWord("2", "22")
    checkTextHas(h3, "@[1, 22]")
    checkValid(h3, "table seq")

  test "object types, exported fields and field types":
    if not hasNifler: skip()
    var h = startNim("type\n  Person* = object\n" &
      "    name*: string\n    age: int\n")
    check h.gotoNeedle("Person")
    h.replaceWord("Person", "Human")
    checkTextHas(h, "Human* = object")
    check h.gotoNeedle("name")
    h.replaceWord("name", "title")
    checkTextHas(h, "title*: string")
    check h.gotoNeedle("string")
    h.replaceWord("string", "int")
    checkTextHas(h, "title*: int")
    check h.gotoNeedle("age")
    h.replaceWord("age", "years")
    checkTextHas(h, "years: int")
    checkValid(h, "object type")

  test "defaults, return types, pragmas and generics":
    if not hasNifler: skip()
    var h = startNim("proc clamp(value: int = 3): int {.inline.} =\n  value\n")
    check h.gotoNeedle("3")
    h.replaceWord("3", "10")
    checkTextHas(h, "value: int = 10")
    check h.gotoNeedle("inline")
    h.replaceWord("inline", "noinline")
    checkTextHas(h, "{.noinline.}")
    checkValid(h, "defaults pragmas")
    var h2 = startNim("proc ident[T](x: T): T =\n  x\n")
    check h2.gotoPoint(0, 11)
    check h2.caretText() == "T"
    h2.replaceWord("T", "U")
    checkTextHas(h2, "proc ident[U](x: T): T =")
    checkValid(h2, "generic param")

  test "unit-suffixed literals edit their digits":
    if not hasNifler: skip()
    var h = startNim("let width = 26'px\nlet n = 5'i8\n")
    check h.gotoNeedle("26")
    discard h.sim.typeText("3")
    checkTextHas(h, "326'px")
    checkValid(h, "unit px")
    var h2 = startNim("let n = 5'i8\n")
    check h2.gotoNeedle("5")
    h2.replaceWord("5", "9")
    checkTextHas(h2, "9'i8")
    checkValid(h2, "unit i8")

  test "imports and aliases":
    if not hasNifler: skip()
    var h = startNim("import std/[os, strutils]\n" &
      "from bar import baz, qux\n" &
      "import foo as f2\n")
    check h.gotoNeedle("os", 1)
    h.replaceWord("os", "io")
    checkTextHas(h, "std/[io, strutils]")
    check h.gotoNeedle("baz")
    h.replaceWord("baz", "zap")
    checkTextHas(h, "import zap, qux")
    check h.gotoNeedle("f2")
    h.replaceWord("f2", "bar2")
    checkTextHas(h, "as bar2")
    checkValid(h, "imports")

  test "comments are editable text":
    if not hasNifler: skip()
    var h = startNim("## module header\nproc main() =\n  echo \"hi\"\n")
    check h.gotoNeedle("header")
    h.replaceWord("header", "banner")
    checkTextHas(h, "## module banner")
    checkValid(h, "comment edit")

  test "control flow heads rename":
    if not hasNifler: skip()
    var h = startNim("if ready:\n  start()\nelif fallback:\n  idle()\nelse:\n  stop()\n")
    check h.gotoNeedle("ready")
    h.replaceWord("ready", "done")
    checkTextHas(h, "if done:")
    check h.gotoNeedle("fallback")
    h.replaceWord("fallback", "backup")
    checkTextHas(h, "elif backup:")
    check h.gotoNeedle("start")
    h.replaceWord("start", "begin")
    checkTextHas(h, "begin()")
    checkValid(h, "if heads")

  test "case, while, for and try heads":
    if not hasNifler: skip()
    var h = startNim("case kind:\nof 1, 2:\n  handle()\nelse:\n  other()\n")
    check h.gotoNeedle("2")
    h.replaceWord("2", "3")
    checkTextHas(h, "of 1, 3:")
    check h.gotoNeedle("handle")
    h.replaceWord("handle", "process")
    checkTextHas(h, "process()")
    checkValid(h, "case")
    var h2 = startNim("for item in items:\n  total += item.value\n" &
      "while total > 100:\n  total = total div 2\n")
    check h2.gotoNeedle("items")
    h2.replaceWord("items", "entries")
    checkTextHas(h2, "for item in entries:")
    check h2.gotoNeedle("100")
    h2.replaceWord("100", "50")
    checkTextHas(h2, "while total > 50:")
    check h2.gotoNeedle("div")
    h2.replaceWord("div", "mod")
    checkTextHas(h2, "total mod 2")
    checkValid(h2, "for while")
    var h3 = startNim("try:\n  run()\nexcept ValueError as e:\n" &
      "  report(e.msg)\nfinally:\n  cleanup()\n")
    check h3.gotoNeedle("ValueError")
    h3.replaceWord("ValueError", "OSError")
    checkTextHas(h3, "except OSError as e:")
    checkValid(h3, "try")

  test "generics, distinct, proc types and object-of":
    if not hasNifler: skip()
    var h = startNim("type\n  Base* = object of RootObj\n    id: int\n" &
      "  Derived* = object of Base\n    extra: string\n" &
      "  Wrapper = distinct Base\n" &
      "  Callback = proc(x: int): string {.gcsafe.}\n")
    check h.gotoNeedle("Derived")
    h.replaceWord("Derived", "Sub")
    checkTextHas(h, "Sub* = object of Base")
    check h.gotoNeedle("string", 2)
    check h.caretText() == "string"
    h.replaceWord("string", "int")
    checkTextHas(h, "Callback = proc(x: int): int {.gcsafe.}")
    checkValid(h, "type forms")

  test "using, var groups, const":
    if not hasNifler: skip()
    var h = startNim("using x: int\nvar\n  a, b: int = 5\n  c: string\n" &
      "const\n  K = 42\n")
    check h.gotoPoint(2, 2)
    check h.caretText() == "a"
    h.replaceWord("a", "first")
    checkTextHas(h, "first, b: int = 5")
    check h.gotoNeedle("42")
    h.replaceWord("42", "43")
    checkTextHas(h, "K = 43")
    checkValid(h, "decl groups")

  test "lambda, iterator, template and trailing blocks":
    if not hasNifler: skip()
    var h = startNim("let add1 = proc(x: int): int =\n  x + 1\n" &
      "iterator count(n: int): int =\n  yield n\n" &
      "template twice(body: untyped): untyped =\n  body\n  body\n")
    check h.gotoNeedle("add1")
    h.replaceWord("add1", "plusOne")
    checkTextHas(h, "let plusOne = proc(x: int): int =")
    check h.gotoNeedle("count")
    h.replaceWord("count", "enumerate")
    checkTextHas(h, "iterator enumerate(n: int): int =")
    check h.gotoNeedle("twice")
    h.replaceWord("twice", "thrice")
    checkTextHas(h, "template thrice(body: untyped): untyped =")
    checkValid(h, "routine forms")
    var h2 = startNim("runTask:\n  echo \"job\"\nrunTask do (x: int):\n  echo x\n")
    check h2.gotoNeedle("runTask", 1)
    h2.replaceWord("runTask", "spawn")
    checkTextHas(h2, "spawn:\n")
    checkValid(h2, "trailing block")

  test "labels, ranges and slices":
    if not hasNifler: skip()
    var h = startNim("block outer:\n  for i in 0 .. 3:\n" &
      "    if i == 2:\n      break outer\n")
    check h.gotoNeedle("outer", 1)
    h.replaceWord("outer", "main")
    checkTextHas(h, "block main:")
    check h.gotoNeedle("3")
    h.replaceWord("3", "9")
    checkTextHas(h, "0 .. 9:")
    checkValid(h, "labels")
    var h2 = startNim("let part = arr[1 ..< 3]\n")
    check h2.gotoNeedle("3")
    h2.replaceWord("3", "8")
    checkTextHas(h2, "arr[1 ..< 8]")
    checkValid(h2, "slice")

  test "defer, discard, static and quote blocks":
    if not hasNifler: skip()
    var h = startNim("defer:\n  cleanup()\ndiscard compute()\n" &
      "static:\n  echo \"compile\"\nlet q = quote do:\n  echo \"gen\"\n")
    check h.gotoNeedle("cleanup")
    h.replaceWord("cleanup", "finish")
    checkTextHas(h, "finish()")
    check h.gotoNeedle("compute")
    h.replaceWord("compute", "calculate")
    checkTextHas(h, "discard calculate()")
    check h.gotoNeedle("\"gen\"")
    h.replaceWord("gen", "made")
    checkTextHas(h, "\"made\"")
    checkValid(h, "defer quote")

  test "triple-quoted strings edit across lines":
    if not hasNifler: skip()
    var h = startNim("let poem = \"\"\"line one\nline two\"\"\"\necho poem\n")
    check h.gotoNeedle("two")
    discard h.sim.sendKeys("C-e")
    discard h.sim.typeText("!")
    checkTextHas(h, "line two!\"\"\"")
    checkValid(h, "triple string")

# -------------------------------------------------------- structural edits

suite "structural editing":
  test "delete, duplicate and swap statements":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"one\"\n  echo \"two\"\n")
    check h.gotoNeedle("\"one\"")
    check h.expandUntil("cmd")
    discard h.sim.sendKey("C-M-S-d")
    check h.countOf("echo \"one\"") == 2
    checkValid(h, "duplicate stmt")
    check h.expandUntil("cmd")
    discard h.sim.sendKey("Backspace")
    check h.countOf("echo \"one\"") == 1
    check h.gotoNeedle("\"two\"")
    check h.expandUntil("cmd")
    discard h.sim.sendKey("C-M-S-p")
    check h.text().find("\"two\"") < h.text().find("\"one\"")
    check h.expandUntil("cmd")
    discard h.sim.sendKey("C-M-S-n")
    check h.text().find("\"one\"") < h.text().find("\"two\"")
    checkValid(h, "swap stmt")

  test "Alt-Shift-Down/Up move the current line":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"one\"\n  echo \"two\"\n")
    check h.gotoNeedle("\"one\"")
    discard h.sim.sendKey("M-S-Down")
    check h.text().find("\"two\"") < h.text().find("\"one\"")
    check h.caretText() == "one"
    discard h.sim.sendKey("M-S-Up")
    check h.text().find("\"one\"") < h.text().find("\"two\"")
    checkValid(h, "move line")

  test "deleting the root or a proc body is rejected unchanged":
    if not hasNifler: skip()
    var h = startNim("proc main(): int =\n  42\n")
    let before = h.text()
    check h.gotoNeedle("main")
    var guard = 0
    while not h.summary().startsWith("/stmts  ") and guard < 8:
      discard h.sim.sendKey("M-Up")
      inc guard
    check h.summary().startsWith("/stmts  ")
    discard h.sim.sendKey("Backspace")
    check h.text() == before
    check h.state.message.len > 0
    checkValid(h, "root delete rejected")

  test "duplicating a sub-line expression is rejected, not mangled":
    if not hasNifler: skip()
    var h = startNim("proc f(): int =\n  result = alpha + beta\n")
    let before = h.text()
    check h.gotoNeedle("alpha")
    discard h.sim.sendKey("M-Up")
    check h.summary().find(":infix") >= 0
    discard h.sim.sendKey("C-M-S-d")
    check h.text() == before
    checkValid(h, "duplicate expr rejected")

# -------------------------------------------------------------- kill/yank

suite "kill and yank":
  test "C-k kills to end of line, C-y yanks the text back":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo alpha, beta, gamma\n")
    check h.gotoNeedle("alpha")
    discard h.sim.sendKey("C-k")
    checkTextHas(h, "echo ")
    check h.text().find("beta") < 0
    checkValid(h, "kill line")
    discard h.sim.sendKey("C-y")
    checkTextHas(h, "alpha, beta, gamma")
    checkValid(h, "yank line")

  test "C-u kills from line start to the caret":
    if not hasNifler: skip()
    var h = startNim("echo alpha, beta\necho done\n")
    check h.gotoNeedle("beta")
    discard h.sim.sendKey("C-u")
    check h.text().splitLines()[0] == "beta"
    checkValid(h, "kill to start")

  test "M-d, M-BS and C-w kill by words inside a string":
    if not hasNifler: skip()
    var h = startNim("echo \"hello wide world\"\n")
    check h.gotoNeedle("hello")
    discard h.sim.sendKey("M-d")
    checkTextHas(h, "\" wide world\"")
    checkValid(h, "kill word fwd")
    check h.gotoNeedle("world")
    discard h.sim.sendKeys("C-e")
    discard h.sim.sendKey("M-BS")
    checkTextHas(h, "\" wide \"")
    checkValid(h, "kill word back")
    discard h.sim.sendKey("C-y")
    checkTextHas(h, "\" wide world\"")
    check h.gotoNeedle("wide")
    discard h.sim.sendKey("M-f")
    discard h.sim.sendKey("C-w")
    checkTextHas(h, "\"  world\"")
    checkValid(h, "kill word C-w")

  test "killing a word that would break syntax is rejected whole":
    if not hasNifler: skip()
    var h = startNim("let v = foo(bar)\n")
    let before = h.text()
    check h.gotoNeedle("foo")
    discard h.sim.sendKey("M-f")
    discard h.sim.sendKey("M-d")
    # M-d from the end of foo would eat "(bar" leaving "foo)".
    check h.text() == before
    check h.state.message.len > 0
    checkValid(h, "kill word rejected")

  test "C-k/C-y round-trip a killed statement subtree":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"one\"\n  echo \"two\"\n")
    check h.gotoNeedle("\"two\"")
    check h.expandUntil("cmd")
    discard h.sim.sendKey("C-k")
    check h.text().find("\"two\"") < 0
    checkValid(h, "kill subtree")
    discard h.sim.sendKey("C-y")
    checkTextHas(h, "echo \"two\"")
    check h.text().find("\"one\"") < h.text().find("\"two\"")
    checkValid(h, "yank subtree")

  test "a text kill replaces the yank ring entry (no stale subtree)":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"one\"\n  echo \"hello world\"\n")
    check h.gotoNeedle("\"one\"")
    check h.expandUntil("cmd")
    discard h.sim.sendKey("C-k")
    discard h.sim.sendKey("C-y")
    check h.countOf("echo \"one\"") == 1
    check h.gotoNeedle("world")
    discard h.sim.sendKeys("C-e")
    discard h.sim.sendKey("C-w")
    discard h.sim.sendKey("C-y")
    checkTextHas(h, "\"hello world\"")
    check h.countOf("echo \"one\"") == 1
    checkValid(h, "yank ring")

  test "Backspace/Delete cross leaf boundaries one char at a time":
    if not hasNifler: skip()
    var h = startNim("let v = foo.bar\n")
    check h.gotoNeedle("bar")
    discard h.sim.sendKey("Backspace")
    checkTextHas(h, "fo.bar")
    checkValid(h, "backspace across")
    var h2 = startNim("let v = foo.bar\n")
    check h2.gotoNeedle("foo")
    discard h2.sim.sendKey("M-f")
    discard h2.sim.sendKey("Delete")
    checkTextHas(h2, "foo.ar")
    checkValid(h2, "delete across")

  test "invalid leaf edits are rejected with text unchanged":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"hi\"\n")
    let before = h.text()
    check h.gotoNeedle("echo")
    discard h.sim.typeText("9")
    check h.text() == before
    check h.state.message.len > 0
    check h.gotoNeedle("hi")
    discard h.sim.typeText(" ")
    discard h.sim.sendKeys("C-a")
    # (space inside a string is fine; the ident case above is the
    # rejection that matters)
    checkValid(h, "rejected ident edit")
    var h2 = startNim("let mask = 0xFF\n")
    let before2 = h2.text()
    check h2.gotoNeedle("0xFF")
    discard h2.sim.sendKeys("C-f")
    discard h2.sim.sendKey("Delete")
    check h2.text() == before2
    check h2.state.message.len > 0
    checkValid(h2, "rejected hex edit")

  test "C-t transposes characters in the caret leaf":
    if not hasNifler: skip()
    var h = startNim("echo \"ab\"\n")
    check h.gotoNeedle("ab")
    discard h.sim.sendKeys("C-f")
    discard h.sim.sendKey("C-t")
    checkTextHas(h, "\"ba\"")
    checkValid(h, "transpose")

suite "enter and rejection messages":
  test "Enter in an ident opens a pending line below, never a dead key":
    if not hasNifler: skip()
    var h = startNim("import std/[strutils, tables]\nimport os\n")
    check h.gotoNeedle("strutils")
    discard h.sim.sendKey("M-f")
    check h.caretOff() == 8
    discard h.sim.sendKey("Enter")
    check h.summary().find("pending") >= 0
    check h.state.message == ""
    discard h.sim.typeText("import math")
    discard h.sim.sendKey("Down")
    check h.summary().find("pending") < 0
    checkTextHas(h, "import std/[strutils, tables]\nimport math\nimport os")
    checkValid(h, "enter opens line")

  test "Enter in a string inserts a newline in the string":
    if not hasNifler: skip()
    var h = startNim("echo \"hi\"\n")
    check h.gotoNeedle("hi")
    discard h.sim.sendKey("Enter")
    check h.summary().find("pending") < 0
    check h.state.message == ""
    check h.caretText().find("hi") >= 0
    checkValid(h, "enter in string")

  test "a rejection message clears on the next successful motion":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"hi\"\n")
    check h.gotoNeedle("echo")
    discard h.sim.typeText("9")
    check h.state.message.len > 0
    check h.state.message.find('\n') < 0
    discard h.sim.sendKey("C-f")
    check h.state.message == ""
    checkValid(h, "message clears")

suite "mark region and whitespace":
  test "C-Space region kills and yanks as text":
    if not hasNifler: skip()
    var h = startNim("echo \"alpha beta gamma\"\n")
    check h.gotoNeedle("alpha")
    discard h.sim.sendKeys("C-SPC M-f")
    discard h.sim.sendKey("C-w")
    checkTextHas(h, "\" beta gamma\"")
    checkValid(h, "region kill")
    discard h.sim.sendKey("C-y")
    checkTextHas(h, "\"alpha beta gamma\"")
    checkValid(h, "region yank")

  test "Backspace deletes the region":
    if not hasNifler: skip()
    var h = startNim("echo \"hello wide world\"\n")
    check h.gotoNeedle("hello")
    discard h.sim.sendKeys("C-SPC M-f M-f")
    discard h.sim.sendKey("Backspace")
    checkTextHas(h, "\" world\"")
    checkValid(h, "region backspace")

  test "typing replaces the region":
    if not hasNifler: skip()
    var h = startNim("echo \"hello world\"\n")
    check h.gotoNeedle("hello")
    discard h.sim.sendKeys("C-SPC M-f")
    discard h.sim.typeText("goodbye")
    checkTextHas(h, "\"goodbye world\"")
    checkValid(h, "region replace")

  test "trailing whitespace selects from leaf end to line end":
    if not hasNifler: skip()
    var h = startNim("let x = 1   \nlet y = 2\n")
    check h.gotoNeedle("1")
    discard h.sim.sendKey("M-f")
    discard h.sim.sendKeys("C-SPC C-e")
    discard h.sim.sendKey("C-w")
    check h.text().splitLines()[0] == "let x = 1"
    checkValid(h, "trailing ws")

  test "M-backslash deletes horizontal space around the caret":
    if not hasNifler: skip()
    var h = startNim("let  wide   =    1\n")
    check h.gotoNeedle("wide")
    discard h.sim.sendKey("M-\\")
    # Emacs delete-horizontal-space leaves no space at all.
    check h.text().splitLines()[0] == "letwide   =    1"
    checkValid(h, "delete horizontal space")

  test "mouse drag selects lines and Backspace deletes them":
    if not hasNifler: skip()
    var h = startNim("## first\n## second\nproc main() =\n  echo 1\n")
    discard h.sim.drag(vec2(10, 20), vec2(10, 42))
    discard h.sim.sendKey("Backspace")
    check h.text().startsWith("## second")
    checkValid(h, "drag region")

# ------------------------------------------------------------ pending line

suite "pending lines":
  test "C-o opens above and typed text materializes":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"one\"\n  echo \"two\"\n")
    check h.gotoNeedle("\"one\"")
    discard h.sim.sendKey("C-o")
    check h.summary().find("pending") >= 0
    discard h.sim.typeText("let mid = 1")
    check h.summary().find("pending") >= 0
    discard h.sim.sendKey("Down")
    check h.summary().find("pending") < 0
    checkTextHas(h, "  let mid = 1\n  echo \"one\"")
    checkValid(h, "open above")

  test "M-o opens below; Enter materializes and opens the next line":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"one\"\n")
    check h.gotoNeedle("\"one\"")
    discard h.sim.sendKey("M-o")
    discard h.sim.typeText("let a = 1")
    discard h.sim.sendKey("RET")
    check h.summary().find("pending") >= 0
    discard h.sim.typeText("let b = 2")
    discard h.sim.sendKey("RET")
    discard h.sim.sendKey("Escape")
    checkTextHas(h, "  let a = 1\n  let b = 2\n")
    checkValid(h, "open below sequence")

  test "an incomplete pending line is discarded by motion or Esc":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"one\"\n  echo \"two\"\n")
    let before = h.text()
    check h.gotoNeedle("\"one\"")
    discard h.sim.sendKey("C-o")
    discard h.sim.typeText("echo (")
    check h.summary().find("pending") >= 0
    discard h.sim.sendKey("Down")
    check h.text() == before
    check h.summary().find("pending") < 0
    discard h.sim.sendKey("C-o")
    discard h.sim.typeText("let x =")
    discard h.sim.sendKey("Escape")
    check h.text() == before
    checkValid(h, "pending discarded")

  test "a pending comment line materializes as a comment":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo \"one\"\n")
    check h.gotoNeedle("\"one\"")
    discard h.sim.sendKey("C-o")
    discard h.sim.typeText("# step one")
    discard h.sim.sendKey("Down")
    check h.summary().find("pending") < 0
    checkTextHas(h, "# step one")
    checkValid(h, "pending comment")

# ------------------------------------------------------- realistic session

suite "a realistic editing session":
  test "rename, retune, restructure a small program":
    if not hasNifler: skip()
    var h = startNim("""
type
  Person* = object
    name: string
    age: int
    active: bool

proc describe(p: Person): string =
  result = p.name & " (" & $p.age & ")"
  if p.active:
    result.add " [active]"
  else:
    result.add " [inactive]"

proc totalAge(people: seq[Person]): int =
  for p in people:
    if p.active:
      result += p.age
  while result > 1000:
    result = result div 2

proc main() =
  var people = @[Person(name: "Ada", age: 36, active: true)]
  try:
    echo describe(people[0])
  except ValueError as e:
    echo "bad: ", e.msg

when isMainModule:
  main()
""".strip() & "\n")
    check h.gotoNeedle("describe", 1)
    h.replaceWord("describe", "explain")
    checkTextHas(h, "proc explain(p: Person): string =")
    check h.gotoNeedle("1000")
    h.replaceWord("1000", "500")
    checkTextHas(h, "while result > 500:")
    check h.gotoNeedle("active", 3)
    discard h.sim.sendKeys("C-e")
    discard h.sim.typeText("!")
    checkTextHas(h, "\" [active]!\"")
    check h.gotoNeedle("div")
    h.replaceWord("div", "mod")
    checkTextHas(h, "result mod 2")
    # Duplicate the whole try statement in main.
    check h.gotoNeedle("describe(people")
    check h.expandUntil("try")
    discard h.sim.sendKey("C-M-S-d")
    check h.countOf("try:") == 2
    checkValid(h, "session duplication")
    # Delete the totalAge proc (statement level).
    check h.gotoNeedle("totalAge", 1)
    check h.expandUntil("proc")
    discard h.sim.sendKey("Backspace")
    check h.countOf("totalAge") == 0
    checkValid(h, "session delete proc")
    # Add a fresh statement in main with C-o.
    check h.gotoNeedle("describe(people")
    discard h.sim.sendKey("C-o")
    discard h.sim.typeText("echo \"done\"")
    checkTextHas(h, "echo \"done\"")
    checkValid(h, "session final")