## Source rendering for JSON trees (the simple-driver reference shape).
## Pretty-prints with two-space indent; punctuation leaves in the tree are
## regenerated rather than copied.

import std/strutils
import ./tree

proc escapeJsonString(s: string): string =
  result = "\""
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\b': result.add "\\b"
    of '\f': result.add "\\f"
    else:
      if ord(c) < 32:
        result.add "\\u"
        result.add toHex(int(ord(c)), 4).toLowerAscii
      else:
        result.add c
  result.add "\""

proc isPunctLeaf(n: Node): bool =
  result = n.kind != Compound and n.tag in ["{", "}", "[", "]", ":", ","]

proc namedChild(n: Node; field: string): Node =
  result = n.childByField(field)
  if result.isNil:
    for c in n.children:
      if not c.isPunctLeaf:
        result = c
        break

proc renderJsonAt(n: Node; level: int): string

proc joinRendered(children: seq[Node]; level: int): seq[string] =
  for c in children:
    result.add repeat("  ", level) & renderJsonAt(c, level)

proc renderJsonAt(n: Node; level: int): string =
  if n.isNil:
    raise newException(ValueError, "cannot render nil node as JSON")
  case n.nodeType
  of "object":
    var pairs: seq[Node] = @[]
    for c in n.children:
      if c.nodeType == "pair": pairs.add c
    if pairs.len == 0:
      result = "{}"
      return
    result = "{\n" & pairs.joinRendered(level + 1).join(",\n") & "\n" &
      repeat("  ", level) & "}"
  of "pair":
    let key = n.namedChild("key")
    let value = n.namedChild("value")
    if key.isNil or value.isNil:
      raise newException(ValueError, "malformed pair node")
    result = renderJsonAt(key, level) & ": " & renderJsonAt(value, level)
  of "array":
    var elems: seq[Node] = @[]
    for c in n.children:
      if not c.isPunctLeaf: elems.add c
    if elems.len == 0:
      result = "[]"
      return
    result = "[\n" & elems.joinRendered(level + 1).join(",\n") & "\n" &
      repeat("  ", level) & "]"
  of "string":
    result = escapeJsonString(n.text)
  of "number", "keyword":
    result = n.text
  else:
    raise newException(ValueError,
      "cannot render node as JSON: " & n.nodeType)

proc renderJson*(n: Node): string =
  ## Pretty-printed JSON source for a JSON-shaped tree.
  result = renderJsonAt(n, 0)
