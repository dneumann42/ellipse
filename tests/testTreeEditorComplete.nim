## Completion + paired-bracket editing tests with keypress accounting.
##
## Every editing task below is driven through simulated keys and the
## number of key events it takes is counted (h.keys). Budgets assert
## the completion/structural flows stay cheaper than the old
## type-the-new-word-then-delete-the-old-suffix rename pattern
## (len(new) + len(old) presses, plus a rejection flash when the
## suffix shrinking passes a keyword prefix), which the naive
## counters measure directly on a fresh editor. Setup positioning
## (gotoNeedle teleports) is not counted; every key after that is.
##
## Invariants pinned here:
##   - keyword tags (var/let/proc/if/...) are caret stops and
##     complete to replacements that work in that exact position
##     (trial-validated, so e.g. "let" is never offered for a while)
##   - in a type slot, types outrank names
##   - a blank/pending line completes whole statement forms and
##     trapping the form's placeholder is one word-kill away
##   - typing an opener lays out the pair; deleting beside a
##     bracket deletes the pair; typing a closer steps over it
##   - accepting the top candidate at ANY stop keeps the document
##     valid (the every-token sweep)

import std/[os, strutils, tables, unicode, unittest]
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
  CHarness = object
    sim: UiSim
    state: TreeEditorState
    keys: int
  StateHolder = ref object
    state: TreeEditorState

proc startNim(source: string): CHarness =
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

proc text(h: CHarness): string = h.state.editorText()

proc nodeAt(h: CHarness; idx: seq[int]): Node =
  result = h.state.cursor.rootNode
  for i in idx:
    doAssert i >= 0 and i < result.children.len, "bad caret index"
    result = result.children[i]

proc caretNode(h: CHarness): Node =
  h.nodeAt(h.state.caretState.idx)

proc caretText(h: CHarness): string =
  if h.state.caretOnTag(): return ""
  h.caretNode().text

proc press(h: var CHarness; spec: string) =
  for ev in parseEmacsKeys(spec):
    inc h.keys
    discard h.sim.sendKey(ev)

proc typeN(h: var CHarness; text: string) =
  for c in text:
    inc h.keys
    if c == '\n':
      discard h.sim.sendKey(KeyEvent(kind: Enter))
    elif c == '\t':
      discard h.sim.sendKey(KeyEvent(kind: Tab))
    else:
      discard h.sim.sendKey(KeyEvent(kind: Text, text: $c))

proc findOccurrence(s: string; needle: string; occ: int): int =
  result = -1
  var pos = 0
  for _ in 1 .. occ:
    let f = s.find(needle, pos)
    if f < 0: return -1
    result = f
    pos = f + max(1, needle.len)

proc gotoNeedle(h: var CHarness; needle: string; occ = 1): bool =
  let pos = findOccurrence(h.text(), needle, occ)
  if pos < 0: return false
  var line = 0
  var lineStart = 0
  for i in 0 ..< pos:
    if h.text()[i] == '\n':
      inc line
      lineStart = i + 1
  result = h.state.gotoRenderedPoint(line, pos - lineStart)

proc checkValid(h: CHarness; label = "") =
  if h.state.caretState.pending: return
  let src = h.text()
  let res = nimDrv.parse(ParseInput(
    path: getTempDir() / "tree_editor_complete_check.nim", source: src,
    stage: Parse, limits: defaultCodecLimits()))
  var errs: seq[string]
  for dg in res.diagnostics:
    if dg.severity == Error: errs.add dg.message
  if res.tree.isNil: errs.add "parse produced no tree"
  if errs.len > 0:
    echo label, " INVALID TEXT:\n", src, "\n", errs.join("\n")
  check errs.len == 0
  check h.state.cursor.isValid()

proc checkTextHas(h: CHarness; needle: string) =
  if h.text().find(needle) < 0:
    echo "expected text to contain ", repr(needle), "\n---\n", h.text()
  check h.text().find(needle) >= 0

proc idxKey(idx: seq[int]): string =
  result = ""
  for i, v in idx:
    if i > 0: result.add ","
    result.add $v

proc compl(h: CHarness): tuple[active: bool, items: seq[CompletionItem],
                               selected: int, filter: string] =
  h.state.completionState()

proc labels(h: CHarness): seq[string] =
  for it in h.compl().items:
    result.add it.label

proc replaceWordCounted(h: var CHarness; oldWord, newWord: string) =
  ## The pre-completion rename flow, counted: type the new word in
  ## front of the old one, then Delete the old suffix char by char.
  h.typeN(newWord)
  for _ in 0 ..< oldWord.toRunes().len:
    h.press("Delete")

suite "keyword tag completion":
  test "var becomes let: Left onto the tag, filter, accept":
    if not hasNifler: skip()
    var h = startNim("var x = 100\n")
    check h.gotoNeedle("x")
    check h.caretText() == "x"
    h.keys = 0
    h.press("Left")
    check h.state.caretOnTag()
    check h.state.tagAtCaret() == "var"
    h.typeN("le")
    let st = h.compl()
    check st.active
    check st.items.len > 0 and st.items[0].label == "let"
    h.press("Tab")
    check h.text().splitLines()[0] == "let x = 100"
    check h.state.caretOnTag()
    check h.state.tagAtCaret() == "let"
    h.checkValid("var->let")
    echo "KEYS var->let: ", h.keys, " (tag was unreachable before)"
    check h.keys <= 5

  test "let becomes const; while never offers let/var/proc":
    if not hasNifler: skip()
    var h = startNim("let x = 100\nwhile ready:\n  go()\n")
    check h.gotoNeedle("ready")
    h.press("Left")
    check h.state.caretOnTag()
    check h.state.tagAtCaret() == "while"
    h.press("M-/")
    let st = h.compl()
    check st.active
    for bad in ["let", "var", "const", "proc", "func", "type"]:
      check bad notin h.labels()
    check "while" in h.labels()
    h.press("Escape")
    check not h.compl().active
    check h.text() == "let x = 100\nwhile ready:\n  go()\n"
    check h.gotoNeedle("x")
    h.keys = 0
    h.press("Left")
    h.typeN("co")
    check h.compl().items[0].label == "const"
    h.press("Tab")
    check h.text().splitLines()[0] == "const x = 100"
    h.checkValid("let->const")
    echo "KEYS let->const: ", h.keys
    check h.keys <= 5

  test "proc becomes func through its tag":
    if not hasNifler: skip()
    var h = startNim("proc f() =\n  discard 1\n")
    check h.gotoNeedle("f")
    h.keys = 0
    h.press("Left")
    check h.state.caretOnTag()
    check h.state.tagAtCaret() == "proc"
    h.typeN("fu")
    check h.compl().items[0].label == "func"
    h.press("Tab")
    check h.text().splitLines()[0] == "func f() ="
    h.checkValid("proc->func")
    echo "KEYS proc->func: ", h.keys
    check h.keys <= 5

  test "filter narrows, Escape cancels, selection wraps":
    if not hasNifler: skip()
    var h = startNim("var x = 100\n")
    check h.gotoNeedle("x")
    h.press("Left")
    h.press("M-/")
    let st0 = h.compl()
    check st0.active and st0.selected == 0
    h.press("C-p")
    check h.compl().selected == st0.items.len - 1
    h.press("C-n")
    check h.compl().selected == 0
    h.typeN("co")
    check h.compl().items[0].label == "const"
    check "let" notin h.labels()
    h.press("Escape")
    check not h.compl().active
    check h.text() == "var x = 100\n"
    check h.state.caretOnTag()
    check h.state.message.len == 0
    h.checkValid("esc cancels")

suite "type position completion":
  test "types outrank names; string replaces int in 5 presses":
    if not hasNifler: skip()
    let src = "proc f(input: int): int =\n  result = input\n"
    var h = startNim(src)
    check h.gotoNeedle("int", 2)
    check h.caretText() == "int"
    h.keys = 0
    h.press("M-/")
    let st = h.compl()
    check st.active
    check st.items[0].kind == ckType
    var lastType = -1
    var firstName = high(int)
    for i, it in st.items:
      if it.kind == ckType: lastType = i
      if it.kind == ckName and firstName == high(int): firstName = i
    check lastType >= 0 and lastType < firstName
    h.typeN("str")
    check h.compl().items[0].label == "string"
    check h.compl().items[0].kind == ckType
    h.press("Tab")
    h.checkTextHas("proc f(input: string): int =")
    h.checkValid("type string")
    let compKeys = h.keys
    var naive = startNim(src)
    check naive.gotoNeedle("int", 2)
    naive.keys = 0
    naive.replaceWordCounted("int", "string")
    echo "KEYS int->string type: completion=", compKeys,
      " naive=", naive.keys
    check compKeys <= 5
    check compKeys < naive.keys

  test "user types from type declarations complete in type slots":
    if not hasNifler: skip()
    var h = startNim("type Animal = object\n  name: string\n" &
      "proc feed(a: int) =\n  discard a\n")
    check h.gotoNeedle("int", 1)
    check h.caretText() == "int"
    h.keys = 0
    h.press("M-/")
    h.typeN("ani")
    let st = h.compl()
    check st.active and st.items[0].label == "Animal"
    check st.items[0].kind == ckType
    h.press("Tab")
    h.checkTextHas("proc feed(a: Animal) =")
    h.checkValid("custom type")
    echo "KEYS int->Animal: ", h.keys
    check h.keys <= 6

suite "blank-line forms":
  test "while form lays out the statement, placeholder included":
    if not hasNifler: skip()
    var h = startNim("proc main() =\n  echo 1\n")
    check h.gotoNeedle("echo")
    h.keys = 0
    h.press("M-o")
    check h.state.caretState.pending
    h.typeN("wh")
    check h.compl().active
    check h.compl().items[0].label.startsWith("while")
    h.press("Tab")
    check not h.state.caretState.pending
    h.checkTextHas("while cond:")
    check h.caretText() == "cond"
    # The placeholder arrives selected: typing replaces it.
    h.typeN("ready")
    h.checkTextHas("while ready:")
    h.checkValid("while form")
    let compKeys = h.keys
    var naive = startNim("proc main() =\n  echo 1\n")
    check naive.gotoNeedle("echo")
    naive.keys = 0
    naive.press("M-o")
    naive.typeN("while ready:")
    naive.press("Down")
    echo "KEYS while form: completion=", compKeys,
      " naive-typed-line=", naive.keys
    check compKeys <= 11
    check compKeys < naive.keys

  test "proc form at top level via explicit open":
    if not hasNifler: skip()
    var h = startNim("echo 1\n")
    check h.gotoNeedle("echo")
    h.keys = 0
    h.press("C-o")
    h.press("M-/")
    check h.compl().active
    h.typeN("proc")
    check h.compl().items[0].label.startsWith("proc")
    h.press("Tab")
    check not h.state.caretState.pending
    h.checkTextHas("proc name() =")
    check h.caretText() == "name"
    h.typeN("main")
    h.checkTextHas("proc main() =")
    h.checkValid("proc form")
    echo "KEYS proc form: ", h.keys
    check h.keys <= 13

suite "name and operator completion vs naive rename":
  test "long reference renames in 5 presses, not 34":
    if not hasNifler: skip()
    let src = "proc load(applicationDataManagerSettings: int) =\n" &
      "  echo applicationDataManagerSettings\n"
    var h = startNim(src)
    check h.gotoNeedle("applicationDataManagerSettings", 2)
    check h.caretText() == "applicationDataManagerSettings"
    h.keys = 0
    h.press("M-/")
    h.typeN("loa")
    check h.compl().items[0].label == "load"
    h.press("Tab")
    h.checkTextHas("echo load")
    h.checkValid("rename ref")
    let compKeys = h.keys
    var naive = startNim(src)
    check naive.gotoNeedle("applicationDataManagerSettings", 2)
    naive.keys = 0
    naive.replaceWordCounted("applicationDataManagerSettings", "load")
    echo "KEYS long rename: completion=", compKeys,
      " naive=", naive.keys
    check compKeys <= 6
    check compKeys < naive.keys

  test "operator leaf completes (div -> mod)":
    if not hasNifler: skip()
    var h = startNim("let ok = a div b\n")
    check h.gotoNeedle("div")
    h.keys = 0
    h.press("M-/")
    h.typeN("mo")
    check h.compl().items[0].label == "mod"
    check h.compl().items[0].kind == ckOperator
    h.press("Tab")
    h.checkTextHas("let ok = a mod b")
    h.checkValid("operator")
    echo "KEYS div->mod: ", h.keys
    check h.keys <= 5

suite "paired brackets":
  test "typing ( lays out the pair in one press":
    if not hasNifler: skip()
    var h = startNim("let y = foo\n")
    check h.gotoNeedle("foo")
    h.keys = 0
    h.press("C-e")
    h.typeN("(")
    check h.text() == "let y = foo()\n"
    check h.state.cursorRuneOffset() == 12
    check h.state.message.len == 0
    h.typeN("x")
    check h.text() == "let y = foo(x)\n"
    check h.caretText() == "x"
    h.checkValid("pair insert")
    echo "KEYS pair insert+arg: ", h.keys
    check h.keys <= 3

  test "Backspace after ( and Delete before ) delete the pair":
    if not hasNifler: skip()
    var h = startNim("let y = (a + b) * c\n")
    check h.state.gotoRenderedPoint(0, 9)
    h.keys = 0
    h.press("Backspace")
    check h.text() == "let y = a + b * c\n"
    check h.state.message.len == 0
    h.checkValid("pair delete left")
    check h.keys == 1
    var h2 = startNim("let y = (a + b) * c\n")
    check h2.state.gotoRenderedPoint(0, 14)
    h2.keys = 0
    h2.press("Delete")
    check h2.text() == "let y = a + b * c\n"
    check h2.state.message.len == 0
    h2.checkValid("pair delete right")
    check h2.keys == 1

  test "typing the closer steps over it":
    if not hasNifler: skip()
    var h = startNim("let y = foo(x)\n")
    check h.state.gotoRenderedPoint(0, 13)
    h.keys = 0
    h.typeN(")")
    check h.text() == "let y = foo(x)\n"
    check h.state.cursorRuneOffset() == 14
    check h.state.message.len == 0
    h.checkValid("skip over")
    check h.keys == 1

suite "every token sweep":
  test "accepting the top candidate at every stop stays valid":
    if not hasNifler: skip()
    let src = "type Animal = object\n  name: string\n" &
      "var count: int = 0\n" &
      "proc feed(a: int): string =\n" &
      "  let msg = \"hi\"\n" &
      "  if a > 0:\n    return msg\n" &
      "  while count < 10:\n    count += 1\n" &
      "  echo a\n"
    # Enumerate unique caret stops by scanning every point once.
    var probe = startNim(src)
    var stops: seq[tuple[line, col: int, onTag: bool]] = @[]
    var seen = initTable[string, bool]()
    let pLines = probe.text().splitLines()
    for ln in 0 ..< pLines.len:
      for col in 0 .. pLines[ln].len:
        if not probe.state.gotoRenderedPoint(ln, col): continue
        let key = idxKey(probe.state.caretState.idx) & "|" &
          $probe.state.caretOnTag()
        if not seen.getOrDefault(key):
          seen[key] = true
          stops.add (ln, col, probe.state.caretOnTag())
    check stops.len >= 15
    var offered = 0
    var tagOffered = 0
    var tagStops = 0
    for st in stops:
      if st.onTag: inc tagStops
    for st in stops:
      var h = startNim(src)
      check h.state.gotoRenderedPoint(st.line, st.col)
      check h.state.caretOnTag() == st.onTag
      h.press("M-/")
      if not h.compl().active:
        # Literals (numbers) legitimately offer nothing; everything
        # else must offer.
        check h.caretNode().kind in {Int, UInt, Float}
        continue
      inc offered
      if st.onTag: inc tagOffered
      check h.compl().items.len > 0
      h.press("Tab")
      h.checkValid("sweep accept")
    echo "SWEEP stops=", stops.len, " offered=", offered,
      " tags=", tagStops, "/", tagOffered
    check offered >= 15
    check tagOffered == tagStops

suite "generic drivers":
  test "json string leaf completes from document strings":
    let d = driverForPath("a.json")
    let r = tryTreeEditor(d, "a.json",
      "{\"name\": \"rex\", \"pet\": \"cat\"}\n",
      defaultCodecLimits())
    check r.ok
    var h = CHarness(state: r.state)
    let holder = StateHolder(state: r.state)
    h.sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      result = ui.gui.build:
        TreeEditor(widgetId("tree"), ui, holder.state, width = 640'f32,
          height = 260'f32))
    discard h.sim.idle()
    discard h.sim.settle()
    discard h.sim.click(widgetId("tree"))
    let pos = h.text().find("\"cat\"")
    check pos >= 0
    check h.state.gotoRenderedPoint(0, pos + 1)
    h.press("M-/")
    check h.compl().active
    check "rex" in h.labels()
    h.press("Tab")
    check h.state.cursor.isValid()
