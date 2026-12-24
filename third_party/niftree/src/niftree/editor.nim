## Cursor navigation and validated editing over a Node tree.
##
## A Cursor holds a root tree, an optional driver (for its schema), and a
## path from the root to the current node. Every edit is applied atomically:
## the tree is validated (basic leaf/tag rules plus the driver's schema,
## strictly) and an invalid result is rolled back and reported as an
## EditorError, so a cursor's tree always conforms. Navigation procs return
## false at boundaries and leave the cursor unchanged.

import std/[parseutils, strutils, unicode]
import ./[tree, driver, validate, history]
export history

type
  EditorError* = object of ValueError
    errors*: seq[ValidationError]

  Cursor* = ref object
    root*: Node
    driver*: Driver
    path*: seq[Node]
    history*: EditorHistory
    autoHistory: bool

proc raiseEdit(msg: string; errs: seq[ValidationError] = @[]) {.noreturn.} =
  var e = newException(EditorError, msg)
  e.errors = errs
  raise e

proc sameNode(a, b: Node): bool =
  result = cast[pointer](a) == cast[pointer](b)

proc walkNodes(root: Node): seq[Node] =
  ## Nil-safe pre-order walk.
  result = @[]
  if root.isNil: return
  var stack: seq[Node] = @[root]
  while stack.len > 0:
    let cur = stack[^1]
    stack.setLen(stack.len - 1)
    if cur.isNil: continue
    result.add cur
    for i in countdown(cur.children.len - 1, 0):
      stack.add cur.children[i]

proc forbiddenAtomChar(c: char): bool =
  result = c in {' ', '\t', '\r', '\n', '(', ')', '"', '\'', '\\', '@', '#',
    '~', ':'} or ord(c) < 32

const OperatorChars = {'+', '-', '*', '/', '<', '=', '>', '!', '@', '#',
  '$', '%', '^', '&', '|', '~', '?', ':', '\\', '.', '[', ']', '{', '}',
  '(', ')', ',', ';'}

proc validIdentText(t: string): bool =
  ## Nim identifiers: alphanumeric/_/$ names, pure operator sequences, or
  ## quote-prefixed unit names ('px).
  result = false
  if t.len == 0: return
  var allOp = true
  for c in t:
    if c notin OperatorChars:
      allOp = false
      break
  if allOp:
    result = true
    return
  var body = t
  if body[0] == '\'':
    body = body[1 .. ^1]
    if body.len == 0:
      result = true
      return
  if body[0] notin Letters + {'_', '$'}: return
  result = true
  for c in body:
    if c notin Letters + Digits + {'_', '$'}:
      result = false
      break

proc validSymbolText(t: string; allowPlain: bool): bool =
  if t.len > 0:
    var allOp = true
    for c in t:
      if c notin OperatorChars:
        allOp = false
        break
    if allOp: return true
  result = t.len > 0 and t[0] in Letters + {'_', '$'} and not t.endsWith(".")
  if result:
    for c in t:
      if forbiddenAtomChar(c):
        result = false
        break
  if result and not allowPlain and '.' notin t:
    result = false

proc validIntText(t: string; unsigned: bool): bool =
  var s = t
  if unsigned and s.endsWith("u"):
    s = s[0 ..< s.len - 1]
  if s.startsWith("~"):
    s = s[1 .. ^1]
  elif s.startsWith("-") and not unsigned:
    s = s[1 .. ^1]
  result = s.len > 0
  if not result: return
  var digits = {'0'..'9'}
  var body = s
  if s.startsWith("0x"):
    digits = {'0'..'9', 'a'..'f', 'A'..'F'}
    body = s[2 .. ^1]
  elif s.startsWith("0o"):
    digits = {'0'..'7'}
    body = s[2 .. ^1]
  elif s.startsWith("0b"):
    digits = {'0', '1'}
    body = s[2 .. ^1]
  var seenDigit = false
  for c in body:
    if c == '_': continue
    if c notin digits:
      result = false
      return
    seenDigit = true
  result = seenDigit

proc validFloatText(t: string): bool =
  var s = t.replace("_", "")
  for suf in ["f128", "f64", "f32"]:
    if s.endsWith(suf):
      s = s[0 ..< s.len - suf.len]
      break
  var num: BiggestFloat
  let used = parseBiggestFloat(s, num)
  var hasDigit = false
  for ch in s:
    if ch in Digits:
      hasDigit = true
      break
  result = used == s.len and s.len > 0 and hasDigit

proc shownText(t: string): string =
  ## Leaf payload for a validation message, escaped so control
  ## characters (a literal newline is the usual case) cannot break
  ## single-line status displays.
  result = ""
  for c in t:
    case c
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    else:
      if ord(c) < 32: result.add '?'
      else: result.add c

proc leafProblem(n: Node): string =
  ## "" when the leaf payload is proper for its kind.
  case n.kind
  of Compound:
    if n.tag.len == 0:
      result = "compound with empty tag"
    else:
      for c in n.tag:
        if forbiddenAtomChar(c):
          result = "invalid compound tag: " & shownText(n.tag)
          break
  of Ident:
    if n.tag.len == 0 and not validIdentText(n.text):
      result = "invalid identifier: " & shownText(n.text)
  of Symbol:
    if n.tag.len == 0 and not validSymbolText(n.text, allowPlain = false):
      result = "invalid symbol: " & shownText(n.text)
  of SymbolDef:
    if n.tag.len == 0 and not validSymbolText(n.text, allowPlain = true):
      result = "invalid symbol definition: " & shownText(n.text)
  of Int:
    if not validIntText(n.text, unsigned = false):
      result = "invalid integer: " & shownText(n.text)
  of UInt:
    if not validIntText(n.text, unsigned = true):
      result = "invalid unsigned integer: " & shownText(n.text)
  of Float:
    if not validFloatText(n.text):
      result = "invalid float: " & shownText(n.text)
  of Char:
    if n.text.toRunes.len != 1:
      result = "invalid char literal: " & shownText(n.text)
  of String:
    discard
  of Empty:
    if n.text.len > 0 and n.text != ".":
      result = "empty node with text"
  of Error:
    result = "error node"

proc basicErrors*(root: Node): seq[ValidationError] =
  ## Structural and leaf-payload problems, independent of any schema.
  result = @[]
  if root.isNil:
    result.add ValidationError(message: "tree is nil")
    return
  var stack: seq[tuple[n: Node, path: string]] =
    @[(root, "/" & root.nodeType)]
  while stack.len > 0:
    let item = stack[^1]
    stack.setLen(stack.len - 1)
    let n = item.n
    if n.isNil:
      result.add ValidationError(path: item.path, message: "nil child node")
      continue
    let problem = leafProblem(n)
    if problem.len > 0:
      result.add ValidationError(path: item.path, node: n, message: problem)
    for i in countdown(n.children.len - 1, 0):
      let child = n.children[i]
      let childType = if child.isNil: "nil" else: child.nodeType
      stack.add (child, item.path & "/" & $i & ":" & childType)

proc validationErrors*(c: Cursor): seq[ValidationError] =
  ## All current problems: basic rules, strict schema match, and (for
  ## structural schemas) unknown node tags.
  result = basicErrors(c.root)
  if c.driver.isNil or c.driver.schema.isNil: return
  let specs = c.driver.schema()
  if specs.len == 0: return
  result.add validateStrict(c.root, specs)
  let (tags, structural) = specTags(specs)
  if structural:
    for n in walkNodes(c.root):
      let known = n.nodeType in tags
      if not known and (n.kind == Compound or n.tag.len > 0):
        result.add ValidationError(path: "/" & n.nodeType, node: n,
          message: "unknown node type: " & n.nodeType)

proc isValid*(c: Cursor): bool =
  result = c.validationErrors().len == 0

proc newCursor*(root: Node; driver: Driver = nil): Cursor =
  ## Cursor over `root`, optionally governed by `driver`'s schema. Raises
  ## EditorError when the initial tree does not conform.
  if root.isNil:
    raiseEdit("cannot create a cursor over a nil tree")
  result = Cursor(root: root, driver: driver, path: @[root])
  let errs = result.validationErrors()
  if errs.len > 0:
    raiseEdit("initial tree does not conform: " & errs[0].message, errs)

proc current*(c: Cursor): Node =
  result = c.path[^1]

proc rootNode*(c: Cursor): Node =
  result = c.root

proc parentNode*(c: Cursor): Node =
  result = nil
  if c.path.len > 1:
    result = c.path[^2]

proc depth*(c: Cursor): int =
  result = c.path.len - 1

proc indexOfChild(parent, child: Node): int =
  result = -1
  if parent.isNil: return
  for i, ch in parent.children:
    if sameNode(ch, child):
      result = i
      break

proc indexInParent*(c: Cursor): int =
  result = -1
  if c.path.len > 1:
    result = indexOfChild(c.path[^2], c.current)

proc pathString*(c: Cursor): string =
  result = ""
  for i, n in c.path:
    if i == 0:
      result.add "/" & n.nodeType
    else:
      result.add "/" & $indexOfChild(c.path[i - 1], n) & ":" & n.nodeType

proc seek*(c: Cursor; target: Node): bool =
  ## Moves to `target` (by identity) when it is in the tree.
  result = false
  if target.isNil: return
  var stack: seq[tuple[n: Node, trail: seq[Node]]] =
    @[(c.root, @[c.root])]
  while stack.len > 0:
    let item = stack[^1]
    stack.setLen(stack.len - 1)
    if sameNode(item.n, target):
      c.path = item.trail
      result = true
      return
    for i in countdown(item.n.children.len - 1, 0):
      let child = item.n.children[i]
      if not child.isNil:
        stack.add (child, item.trail & child)

proc gotoNode*(c: Cursor; target: Node): bool =
  result = c.seek(target)

proc gotoIndices*(c: Cursor; indices: openArray[int]): bool =
  ## Moves along child indices from the root; atomic on failure.
  result = false
  var trail: seq[Node] = @[c.root]
  var node = c.root
  for idx in indices:
    if idx < 0 or idx >= node.children.len: return
    node = node.children[idx]
    if node.isNil: return
    trail.add node
  c.path = trail
  result = true

proc gotoPoint*(c: Cursor; line, col: int): bool =
  ## Moves to the deepest node containing the 0-based line/column.
  result = c.seek(c.root.nodeAtLineCol(line, col))

proc gotoByte*(c: Cursor; offset: int): bool =
  ## Moves to the deepest node containing a byte offset.
  result = c.seek(c.root.nodeAtByte(offset))

proc findTrail(root, target: Node): seq[Node]

proc findNext*(c: Cursor;
    pred: proc(n: Node): bool {.closure.}): bool =
  ## Moves to the next node in pre-order after the current one matching pred.
  result = false
  let flat = walkNodes(c.root)
  var start = -1
  for i, n in flat:
    if sameNode(n, c.current):
      start = i
      break
  if start < 0: return
  for i in start + 1 ..< flat.len:
    if pred(flat[i]):
      c.path = findTrail(c.root, flat[i])
      result = true
      return

proc findTrail(root, target: Node): seq[Node] =
  var stack: seq[tuple[n: Node, trail: seq[Node]]] = @[(root, @[root])]
  while stack.len > 0:
    let item = stack[^1]
    stack.setLen(stack.len - 1)
    if sameNode(item.n, target):
      result = item.trail
      return
    for i in countdown(item.n.children.len - 1, 0):
      let child = item.n.children[i]
      if not child.isNil:
        stack.add (child, item.trail & child)
  result = @[root]

proc findNextType*(c: Cursor; nodeType: string): bool =
  result = c.findNext(proc(n: Node): bool {.closure.} =
    n.nodeType == nodeType)

proc up*(c: Cursor): bool =
  result = false
  if c.path.len > 1:
    c.path.setLen(c.path.len - 1)
    result = true

proc down*(c: Cursor; index: int): bool =
  result = false
  let cur = c.current
  if index < 0 or index >= cur.children.len: return
  if cur.children[index].isNil: return
  c.path.add cur.children[index]
  result = true

proc downFirst*(c: Cursor): bool =
  result = c.down(0)

proc downLast*(c: Cursor): bool =
  result = c.down(c.current.children.len - 1)

proc downField*(c: Cursor; field: string): bool =
  result = false
  let child = c.current.childByField(field)
  if child.isNil: return
  c.path.add child
  result = true

proc nextSibling*(c: Cursor): bool =
  result = false
  if c.path.len < 2: return
  let parent = c.path[^2]
  let idx = indexOfChild(parent, c.current)
  if idx < 0 or idx + 1 >= parent.children.len: return
  c.path[^1] = parent.children[idx + 1]
  result = true

proc prevSibling*(c: Cursor): bool =
  result = false
  if c.path.len < 2: return
  let parent = c.path[^2]
  let idx = indexOfChild(parent, c.current)
  if idx <= 0: return
  c.path[^1] = parent.children[idx - 1]
  result = true

proc firstSibling*(c: Cursor): bool =
  result = false
  if c.path.len < 2: return
  let parent = c.path[^2]
  let idx = indexOfChild(parent, c.current)
  if idx <= 0: return
  c.path[^1] = parent.children[0]
  result = true

proc lastSibling*(c: Cursor): bool =
  result = false
  if c.path.len < 2: return
  let parent = c.path[^2]
  let idx = indexOfChild(parent, c.current)
  if idx < 0 or idx + 1 >= parent.children.len: return
  c.path[^1] = parent.children[^1]
  result = true

proc toRoot*(c: Cursor): bool =
  result = false
  if c.path.len > 1:
    c.path = @[c.root]
    result = true

proc overwriteNode(dst, src: Node) =
  dst.kind = src.kind
  dst.tag = src.tag
  dst.text = src.text
  dst.field = src.field
  dst.comment = src.comment
  dst.span = src.span
  dst.children = src.children

proc indexPathOf(c: Cursor): seq[int] =
  result = @[]
  for i in 1 ..< c.path.len:
    result.add indexOfChild(c.path[i - 1], c.path[i])

proc enableHistory*(c: Cursor; automatic = true) =
  ## In explicit mode, record after the editor finishes its own validation.
  if c.history.isNil:
    c.history = initHistory(c.root, c.indexPathOf())
  c.autoHistory = automatic

proc clearHistory*(c: Cursor) =
  ## Keep the live tree and cursor as the sole revision.
  if not c.history.isNil:
    c.history = initHistory(c.root, c.indexPathOf())

proc recordRevision*(c: Cursor; amend = false): bool =
  ## Record the final state of a validated editor operation. Set amend to
  ## extend the latest unsplit revision when grouping adjacent input.
  if c.history.isNil or not c.isValid: return false
  result = c.history.record(c.root, c.indexPathOf(), amend)

proc moveHistory(c: Cursor; id: RevisionId; undoing: bool; redoing = false): bool =
  if not c.history.hasRevision(id) or id == c.history.current: return false
  try:
    let root = c.history.treeAt(id)
    let candidate = newCursor(root, c.driver)
    if not candidate.gotoIndices(c.history.indicesAt(id)): return false
    c.history.selectRevision(id, root, undoing, redoing)
    c.root.overwriteNode(root)
    discard c.gotoIndices(c.history.indicesAt(id))
    result = true
  except ValueError:
    discard

proc checkout*(c: Cursor; id: RevisionId): bool =
  result = c.moveHistory(id, false)

proc undo*(c: Cursor): bool =
  result = c.moveHistory(c.history.backRevision(), true)

proc redo*(c: Cursor): bool =
  result = c.moveHistory(c.history.forwardRevision(), false, redoing = true)

proc rebuildPath(c: Cursor; indices: seq[int]): bool =
  result = false
  var trail: seq[Node] = @[c.root]
  var node = c.root
  for idx in indices:
    if idx < 0 or idx >= node.children.len: return
    node = node.children[idx]
    if node.isNil: return
    trail.add node
  c.path = trail
  result = true

proc applyEdit(c: Cursor; mutate: proc() {.closure.}; moveTo: Node = nil) =
  ## Runs mutate, validates, rolls back with an EditorError on failure,
  ## otherwise moves the cursor to moveTo when given.
  let indices = c.indexPathOf()
  let snap = deepCopy(c.root)
  mutate()
  let errs = c.validationErrors()
  if errs.len > 0:
    overwriteNode(c.root, snap)
    if not c.rebuildPath(indices):
      c.path = @[c.root]
    raiseEdit("edit rejected: " & errs[0].message, errs)
  if not moveTo.isNil:
    discard c.seek(moveTo)
  if c.autoHistory:
    discard c.history.record(c.root, c.indexPathOf())

proc requireNode(n: Node; what: string) =
  if n.isNil:
    raiseEdit("cannot " & what & " a nil node")

proc requireCompound(c: Cursor; what: string) =
  if c.current.kind != Compound:
    raiseEdit("cannot " & what & " into a leaf node")

proc checkInsertIndex(parent: Node; idx: int) =
  if idx < 0 or idx > parent.children.len:
    raiseEdit("child index out of range: " & $idx)

proc insertInto(c: Cursor; parent: Node; idx: int; node: Node) =
  requireNode(node, "insert")
  checkInsertIndex(parent, idx)
  c.applyEdit(proc() =
    parent.children.insert(node, idx), moveTo = node)

proc insertChild*(c: Cursor; index: int; node: Node) =
  ## Inserts a child into the current compound; cursor moves to it.
  c.requireCompound("insert")
  c.insertInto(c.current, index, node)

proc appendChild*(c: Cursor; node: Node) =
  ## Appends a child to the current compound; cursor moves to it.
  c.requireCompound("insert")
  c.insertInto(c.current, c.current.children.len, node)

proc insertBefore*(c: Cursor; node: Node) =
  ## Inserts a sibling before the current node; cursor moves to it.
  let parent = c.parentNode
  if parent.isNil:
    raiseEdit("root node has no siblings")
  c.insertInto(parent, c.indexInParent(), node)

proc insertAfter*(c: Cursor; node: Node) =
  ## Inserts a sibling after the current node; cursor moves to it.
  let parent = c.parentNode
  if parent.isNil:
    raiseEdit("root node has no siblings")
  c.insertInto(parent, c.indexInParent() + 1, node)

proc deleteChild*(c: Cursor; index: int) =
  ## Deletes a child of the current node; cursor stays on the current node.
  c.requireCompound("delete")
  if index < 0 or index >= c.current.children.len:
    raiseEdit("child index out of range: " & $index)
  let parent = c.current
  c.applyEdit(proc() =
    parent.children.delete(index))

proc deleteCurrent*(c: Cursor) =
  ## Deletes the current node; cursor moves to the previous sibling, else
  ## the next sibling, else the parent. The root cannot be deleted.
  if c.path.len < 2:
    raiseEdit("cannot delete the root; use replaceCurrent")
  let parent = c.parentNode
  let idx = c.indexInParent()
  let target = if idx > 0: parent.children[idx - 1]
    elif idx + 1 < parent.children.len: parent.children[idx + 1]
    else: parent
  c.applyEdit(proc() =
    parent.children.delete(idx), moveTo = target)

proc replaceCurrent*(c: Cursor; node: Node) =
  ## Replaces the current node (at the root, replaces the tree in place).
  requireNode(node, "replace with")
  if c.path.len < 2:
    let root = c.root
    c.applyEdit(proc() =
      overwriteNode(root, node))
    return
  let parent = c.parentNode
  let idx = c.indexInParent()
  c.applyEdit(proc() =
    parent.children[idx] = node, moveTo = node)

proc replaceText*(c: Cursor; text: string) =
  ## Replaces a leaf node's text; single-line spans are adjusted.
  let cur = c.current
  if cur.kind == Compound:
    raiseEdit("cannot set text on a compound node")
  c.applyEdit(proc() =
    let oldLen = leafTextLen(cur)
    cur.text = text
    let delta = leafTextLen(cur) - oldLen
    if delta != 0 and cur.span.endLine == cur.span.startLine:
      cur.span.endCol += delta
      if cur.span.endByte >= 0:
        cur.span.endByte += delta)

proc setField*(c: Cursor; field: string) =
  ## Sets the current node's field name within its parent.
  let cur = c.current
  c.applyEdit(proc() =
    cur.field = field)

proc setTag*(c: Cursor; tag: string) =
  ## Sets the current node's tag; validated like any other edit.
  let cur = c.current
  c.applyEdit(proc() =
    cur.tag = tag)

proc wrapCurrent*(c: Cursor; tag: string) =
  ## Wraps the current node in a new compound with the given tag; cursor
  ## moves to the wrapper.
  let cur = c.current
  if c.path.len < 2:
    let inner = deepCopy(cur)
    let wrapper = newCompound(tag, [inner])
    wrapper.field = cur.field
    wrapper.span = cur.span
    let root = c.root
    c.applyEdit(proc() =
      overwriteNode(root, wrapper))
    return
  let parent = c.parentNode
  let idx = c.indexInParent()
  let wrapper = newCompound(tag, [cur])
  wrapper.field = cur.field
  wrapper.span = cur.span
  c.applyEdit(proc() =
    parent.children[idx] = wrapper, moveTo = wrapper)

proc unwrapCurrent*(c: Cursor) =
  ## Replaces the current compound by its children in its parent; cursor
  ## moves to the first spliced child (or the parent when childless).
  let cur = c.current
  if cur.kind != Compound:
    raiseEdit("cannot unwrap a leaf node")
  if c.path.len < 2:
    if cur.children.len != 1:
      raiseEdit("cannot unwrap the root with " & $cur.children.len &
        " children")
    let child = cur.children[0]
    let root = c.root
    c.applyEdit(proc() =
      overwriteNode(root, child))
    return
  let parent = c.parentNode
  let idx = c.indexInParent()
  let kids = cur.children
  let target = if kids.len > 0: kids[0] else: parent
  let mutate = proc() =
    parent.children.delete(idx)
    for j, kid in kids:
      parent.children.insert(kid, idx + j)
  c.applyEdit(mutate, moveTo = target)

proc duplicateCurrent*(c: Cursor) =
  ## Inserts a deep copy of the current node after it; cursor moves to it.
  if c.path.len < 2:
    raiseEdit("cannot duplicate the root")
  let parent = c.parentNode
  let idx = c.indexInParent()
  let copy = deepCopy(c.current)
  c.insertInto(parent, idx + 1, copy)

proc swapWithPrev*(c: Cursor) =
  ## Swaps the current node with its previous sibling.
  if c.path.len < 2:
    raiseEdit("root node has no siblings")
  let parent = c.parentNode
  let idx = c.indexInParent()
  if idx <= 0:
    raiseEdit("no previous sibling")
  let cur = c.current
  let prev = parent.children[idx - 1]
  let mutate = proc() =
    parent.children[idx - 1] = cur
    parent.children[idx] = prev
  c.applyEdit(mutate, moveTo = cur)

proc swapWithNext*(c: Cursor) =
  ## Swaps the current node with its next sibling.
  if c.path.len < 2:
    raiseEdit("root node has no siblings")
  let parent = c.parentNode
  let idx = c.indexInParent()
  if idx < 0 or idx + 1 >= parent.children.len:
    raiseEdit("no next sibling")
  let cur = c.current
  let nxt = parent.children[idx + 1]
  let mutate = proc() =
    parent.children[idx] = nxt
    parent.children[idx + 1] = cur
  c.applyEdit(mutate, moveTo = cur)
