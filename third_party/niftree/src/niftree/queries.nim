## S-expression queries over a Node tree.
##
## Query syntax (a NIF document):
##   (query
##     (capture (object) "@object")
##     (object (field "value" (array)) (capture (string) "@str"))
##     (string))
## A compound pattern matches nodeType plus a subsequence of child patterns;
## every combination is reported. (field "name" pat) matches the child
## carrying that field. A bare string pattern matches leaf text; a bare ident
## pattern matches nodeType. Capture names in NIF text need the @ escaped
## by the NIF string rules (write "\40name").
##
## One positional combinator: (first pat) as a child pattern matches
## only the node's first child (childSolutions starts at index 0 for it).
## query() emits matches pattern-major (pattern index ascending, then
## document order); dedupeCaptures() keeps the first match per node, which
## is the highest-priority pattern's capture for that node.

import std/tables
import ./[tree, nifdecode]

type
  CaptureMatch* = object
    name*: string
    node*: Node
    pattern*: int

  Query* = object
    patterns*: seq[Node]

proc loadQuery*(text: string): Query =
  ## Parses a query document. Raises on malformed input.
  let doc = decodeNifTree(text)
  if doc.tag != "query":
    raise newException(ValueError, "query root must be (query ...)")
  result.patterns = doc.children

proc matchAll(pat: Node; n: Node; idx: int): seq[seq[CaptureMatch]]

proc childSolutions(pats: seq[Node]; children: seq[Node]; start: int;
    idx: int): seq[seq[CaptureMatch]] =
  if pats.len == 0:
    result = @[@[]]
    return
  if pats[0].kind == Compound and pats[0].tag == "first" and
      pats[0].children.len >= 1:
    if start < children.len:
      for sol in matchAll(pats[0].children[0], children[start], idx):
        for rest in childSolutions(pats[1 .. ^1], children, start + 1, idx):
          result.add sol & rest
    return
  for ci in start ..< children.len:
    for sol in matchAll(pats[0], children[ci], idx):
      for rest in childSolutions(pats[1 .. ^1], children, ci + 1, idx):
        result.add sol & rest

proc matchAll(pat: Node; n: Node; idx: int): seq[seq[CaptureMatch]] =
  result = @[]
  if pat.isNil or n.isNil: return
  if pat.kind == String:
    if n.kind != Compound and n.text == pat.text:
      result = @[@[]]
    return
  if pat.kind == Ident:
    if n.nodeType == pat.text:
      result = @[@[]]
    return
  if pat.kind != Compound: return
  case pat.tag
  of "capture":
    if pat.children.len >= 2:
      for sol in matchAll(pat.children[0], n, idx):
        result.add sol & CaptureMatch(name: pat.children[1].text, node: n,
          pattern: idx)
  of "field":
    if pat.children.len >= 2 and n.field == pat.children[0].text:
      result = matchAll(pat.children[1], n, idx)
  else:
    if n.nodeType == pat.tag:
      result = childSolutions(pat.children, n.children, 0, idx)

proc query*(q: Query; root: Node): seq[CaptureMatch] =
  ## All matches of all patterns, in document order.
  for idx, pat in q.patterns:
    for n in root.descendants:
      for sol in matchAll(pat, n, idx):
        result.add sol

proc matchCount*(q: Query; root: Node): int =
  q.query(root).len

proc dedupeCaptures*(ms: seq[CaptureMatch]): seq[CaptureMatch] =
  ## Keeps the first match per node. query() output is pattern-major, so
  ## the survivor is the lowest-index pattern's capture for that node;
  ## later patterns only contribute nodes no earlier pattern claimed.
  var seen = initTable[pointer, bool]()
  for m in ms:
    let key = cast[pointer](m.node)
    if key.isNil or seen.hasKey(key):
      continue
    seen[key] = true
    result.add m
