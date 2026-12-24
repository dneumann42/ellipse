## Generic NIF tree: the middleman between Nim source and uisnap's doc model.
## String tags (not tied to compiler TNodeKind) so unknown or future Nim
## syntax survives a round trip. Leaf payloads live in `atom`.

type
  NifNode* = object
    tag*: string
    atom*: string ## payload for leaf tags: ident name, literal text/bits
    comment*: string ## trailing/doc comment text attached to this node
    children*: seq[NifNode]
    line*: int ## 1-based source line, 0 = unknown/generated
    col*: int ## 0-based source column, 0 = unknown/generated

proc identNode*(name: string): NifNode =
  NifNode(tag: "ident", atom: name)

proc strLitNode*(value: string): NifNode =
  NifNode(tag: "strlit", atom: value)

proc intLitNode*(value: int): NifNode =
  NifNode(tag: "intlit", atom: $value)

proc floatLitNode*(value: float): NifNode =
  ## atom stores float64 bits so f32/f64 values round-trip exactly
  NifNode(tag: "floatlit", atom: $cast[uint64](value))

proc boolLitNode*(value: bool): NifNode =
  ## Nim has no bool literal kind; true/false are idents in a parse tree
  identNode(if value: "true" else: "false")

proc emptyNode*(): NifNode =
  NifNode(tag: "empty")

proc treeNode*(tag: string; children: varargs[NifNode]): NifNode =
  result = NifNode(tag: tag)
  for c in children:
    result.children.add c

proc callNode*(head: string; args: varargs[NifNode]): NifNode =
  ## (call (ident head) args...)
  result = NifNode(tag: "call")
  result.children.add identNode(head)
  for a in args:
    result.children.add a

proc isIdent*(n: NifNode; name: string): bool =
  n.tag == "ident" and n.atom == name

proc headIdent*(n: NifNode): string =
  ## atom of first child when it is an ident (call/command head), else ""
  if n.children.len > 0 and n.children[0].tag == "ident":
    n.children[0].atom
  else:
    ""

proc walkAll*(n: NifNode): seq[NifNode] =
  ## depth-first pre-order, self first
  result.add n
  for c in n.children:
    result.add walkAll(c)

proc countTag*(n: NifNode; tag: string): int =
  for d in walkAll(n):
    if d.tag == tag:
      inc result

proc findChild*(n: NifNode; tag: string): int =
  ## index of first child with tag, -1 when absent
  for i, c in n.children:
    if c.tag == tag:
      return i
  -1
