## nimnif: Nim source <-> generic NIF tree, parse-only.
## nimToNif(nimToNif inverse) is source-faithful at AST level:
## parse(nifToNim(nimToNif(s))) == parse(s), ignoring line info.

import std/strutils
import ./[bridge, convert, nifnode]
export bridge, convert, nifnode

proc nimToNif*(src: string; filename = "input.nim"):
    tuple[root: NifNode, errors: seq[string]] =
  var b = newNimBridge()
  let tree = parseNim(b, src, filename)
  (toNif(tree), b.errors)

proc nifToNim*(n: NifNode): string =
  var b = newNimBridge()
  renderNim(b, toPNode(b, n))

proc canonicalNim*(src: string; filename = "input.nim"): string =
  ## parse + render directly (no NIF in between); raises on parse errors.
  ## Test oracle: canonicalNim(x) must equal nifToNim(nimToNif(x)).
  var b = newNimBridge()
  let tree = parseNim(b, src, filename)
  if b.errors.len > 0:
    raise newException(ValueError, b.errors.join("\n"))
  renderNim(b, tree)

proc roundtripNim*(src: string; filename = "input.nim"): string =
  ## nim -> nif -> nim; raises ValueError on parse errors.
  let (root, errors) = nimToNif(src, filename)
  if errors.len > 0:
    raise newException(ValueError, errors.join("\n"))
  nifToNim(root)
