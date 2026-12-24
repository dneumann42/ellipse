## Span-annotated syntax tree shared by every driver.

import std/hashes

type
  NodeKind* = enum
    Compound, Ident, Symbol, SymbolDef, String, Char,
    Int, UInt, Float, Empty, Error

  Span* = object
    ## startByte/endByte are -1 when unknown. Columns are 0-based,
    ## matching NIF line-info.
    file*: string
    startByte*, endByte*: int
    startLine*, startCol*, endLine*, endCol*: int

  Node* = ref object
    kind*: NodeKind
    tag*: string
    text*: string
    field*: string
    comment*: string
    span*: Span
    children*: seq[Node]

proc newLeaf*(kind: NodeKind; text: string; tag = ""): Node =
  result = Node(kind: kind, tag: tag, text: text,
    span: Span(startByte: -1, endByte: -1))

proc newCompound*(tag: string; children: openArray[Node] = []): Node =
  result = Node(kind: Compound, tag: tag, children: @children,
    span: Span(startByte: -1, endByte: -1))

proc compound*(tag: string; children: varargs[Node]): Node =
  result = newCompound(tag, children)

proc nodeType*(n: Node): string =
  ## Tree-sitter-style node type: compound tag, else leaf tag, else kind name.
  if n.isNil:
    result = ""
    return
  if n.kind == Compound:
    result = n.tag
    return
  if n.tag.len > 0:
    result = n.tag
    return
  result =
    case n.kind
    of Ident: "ident"
    of Symbol: "symbol"
    of SymbolDef: "symboldef"
    of String: "string"
    of Char: "char"
    of Int: "int"
    of UInt: "uint"
    of Float: "float"
    of Empty: "empty"
    of Error: "error"
    of Compound: ""

proc descendants*(n: Node): seq[Node] =
  ## Pre-order traversal including n itself.
  if n.isNil:
    result = @[]
    return
  var stack: seq[Node] = @[n]
  while stack.len > 0:
    let cur = stack[^1]
    stack.setLen(stack.len - 1)
    result.add cur
    for i in countdown(cur.children.len - 1, 0):
      stack.add cur.children[i]

proc findAll*(n: Node; pred: proc(x: Node): bool {.closure.}): seq[Node] =
  for x in n.descendants:
    if pred(x): result.add x

proc containsPoint*(s: Span; line, col: int): bool =
  result = true
  if line < s.startLine or (line == s.startLine and col < s.startCol):
    result = false
  elif line > s.endLine:
    result = false
  elif line == s.endLine and s.endCol > 0 and col >= s.endCol:
    result = false

proc nodeAtLineCol*(root: Node; line, col: int): Node =
  ## Deepest node whose span contains the 0-based line/column.
  if root.isNil:
    result = nil
    return
  result = root
  var changed = true
  while changed:
    changed = false
    for c in result.children:
      if c.span.containsPoint(line, col):
        result = c
        changed = true
        break

proc nodeAtByte*(root: Node; offset: int): Node =
  ## Deepest node whose byte span contains offset; byte spans must be known.
  if root.isNil:
    result = nil
    return
  result = root
  var changed = true
  while changed:
    changed = false
    for c in result.children:
      if c.span.startByte >= 0 and offset >= c.span.startByte and
          (c.span.endByte < 0 or offset < c.span.endByte):
        result = c
        changed = true
        break

proc childByField*(n: Node; field: string): Node =
  result = nil
  for c in n.children:
    if c.field == field:
      result = c
      break

proc checkIndex(n: Node; idx: int; allowEnd = false) =
  let hi = if allowEnd: n.children.len else: n.children.len - 1
  if idx < 0 or idx > hi:
    raise newException(ValueError, "child index out of range: " & $idx)

proc insertChild*(n: Node; idx: int; child: Node) =
  n.checkIndex(idx, allowEnd = true)
  n.children.insert(child, idx)

proc addChild*(n: Node; child: Node) =
  n.children.add child

proc deleteChild*(n: Node; idx: int) =
  n.checkIndex(idx)
  n.children.delete(idx)

proc replaceChild*(n: Node; idx: int; child: Node) =
  n.checkIndex(idx)
  n.children[idx] = child

proc deepCopy*(n: Node): Node =
  if n.isNil:
    result = nil
    return
  result = Node(kind: n.kind, tag: n.tag, text: n.text, field: n.field,
    comment: n.comment, span: n.span)
  for c in n.children:
    result.children.add c.deepCopy

proc hashNode*(n: Node): Hash =
  if n.isNil:
    result = 0.hash
    return
  result = hash((n.kind, n.nodeType, n.text))
  for c in n.children:
    result = result !& hashNode(c)

proc leafTextLen*(n: Node): int =
  ## Estimated source length of a leaf payload.
  result =
    case n.kind
    of String, Char: n.text.len + 2
    of SymbolDef: n.text.len + 1
    else: n.text.len

proc sameTree*(a, b: Node): bool =
  ## Structural equality: kind, tag, text, field and children recursively.
  ## Spans and comments are ignored; Empty payloads compare equal.
  result = false
  if a.isNil or b.isNil:
    result = a.isNil and b.isNil
    return
  if a.kind != b.kind or a.tag != b.tag or a.field != b.field: return
  if a.kind != Empty and a.text != b.text: return
  if a.children.len != b.children.len: return
  result = true
  for i in 0 ..< a.children.len:
    if not sameTree(a.children[i], b.children[i]):
      result = false
      break

proc finishSpan*(n: Node) =
  ## Derives end position from children when a compound has none of its own.
  if n.isNil or n.kind != Compound: return
  for c in n.children:
    finishSpan(c)
  for c in n.children:
    if c.span.endByte > n.span.endByte: n.span.endByte = c.span.endByte
    if c.span.endLine > n.span.endLine or
        (c.span.endLine == n.span.endLine and c.span.endCol > n.span.endCol):
      n.span.endLine = c.span.endLine
      n.span.endCol = c.span.endCol
  if n.span.endByte < 0 and n.span.startByte >= 0:
    n.span.endByte = n.span.startByte + n.tag.len + 2
