## PNode <-> NifNode conversion. Generic recursion: the tree is
## isomorphic to the parse tree, leaves carry payloads in `atom`.
## Float/uint atoms store raw bits so values round-trip exactly.

import compiler/[ast]
import ./[bridge, nifnode]

proc toNif*(n: PNode): NifNode =
  result = NifNode(tag: kindToTag(n.kind), line: int(n.info.line),
                   col: int(n.info.col), comment: n.comment)
  case n.kind
  of nkIdent:
    result.atom = n.ident.s
  of nkSym:
    if n.sym != nil and n.sym.name != nil:
      result.atom = n.sym.name.s
  of nkStrLit, nkRStrLit, nkTripleStrLit:
    result.atom = n.strVal
  of nkCommentStmt:
    result.atom = n.comment
  of nkCharLit, nkIntLit, nkInt8Lit, nkInt16Lit, nkInt32Lit, nkInt64Lit:
    result.atom = $n.intVal
  of nkUIntLit, nkUInt8Lit, nkUInt16Lit, nkUInt32Lit, nkUInt64Lit:
    result.atom = $cast[uint64](n.intVal)
  of nkFloatLit, nkFloat32Lit, nkFloat64Lit, nkFloat128Lit:
    result.atom = $cast[uint64](n.floatVal)
  of nkEmpty, nkNilLit, nkNone:
    discard
  else:
    for i in 0 ..< n.len:
      result.children.add toNif(n[i])

proc toPNode*(b: var NimBridge; n: NifNode): PNode =
  newPNode(b, n)