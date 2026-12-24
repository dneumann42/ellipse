## Validates a Node tree against driver NodeSpecs.
##
## Matching is permissive by design: a spec with allowExtra only checks the
## leading childSpecs positionally and never complains about extra children,
## so partially-known shapes (compiler NIF) validate without false alarms.
## maxChildren of 0 or -1 means unlimited.

import ./[tree, driver]

type
  ValidationError* = object
    path*: string
    message*: string
    node*: Node

proc checkSpec(spec: NodeSpec; n: Node; path: string;
    errs: var seq[ValidationError]): bool

proc checkSpec(spec: NodeSpec; n: Node; path: string;
    errs: var seq[ValidationError]): bool =
  result = true
  if spec.alts.len > 0:
    var firstErrs: seq[ValidationError] = @[]
    for i, alt in spec.alts:
      var trial: seq[ValidationError] = @[]
      if checkSpec(alt, n, path, trial):
        errs.add trial
        return
      if i == 0: firstErrs = trial
    errs.add firstErrs
    result = false
    return
  if spec.maxChildren == -1 and spec.tag.len == 0 and spec.childSpecs.len == 1:
    result = checkSpec(spec.childSpecs[0], n, path, errs)
    return
  if spec.tag.len > 0 and n.nodeType != spec.tag:
    errs.add ValidationError(path: path, node: n,
      message: "expected " & spec.tag & ", found " & n.nodeType)
    result = false
    return
  if spec.tag.len == 0 and n.kind != spec.kind:
    errs.add ValidationError(path: path, node: n,
      message: "kind mismatch for " & n.nodeType)
    result = false
    return
  if n.children.len < spec.minChildren:
    errs.add ValidationError(path: path, node: n,
      message: n.nodeType & " has too few children: " & $n.children.len)
    result = false
  if spec.maxChildren > 0 and n.children.len > spec.maxChildren and
      not spec.allowExtra:
    errs.add ValidationError(path: path, node: n,
      message: n.nodeType & " has too many children: " & $n.children.len)
    result = false
  if spec.childSpecs.len == n.children.len:
    for i, cs in spec.childSpecs:
      let childPath = path & "/" & $i & ":" & n.children[i].nodeType
      if not checkSpec(cs, n.children[i], childPath, errs):
        result = false
  else:
    var ci = 0
    for si, cs in spec.childSpecs:
      var matched = false
      while ci < n.children.len:
        var trial: seq[ValidationError] = @[]
        let childPath = path & "/" & $ci & ":" & n.children[ci].nodeType
        let okc = checkSpec(cs, n.children[ci], childPath, trial)
        inc ci
        if okc:
          errs.add trial
          matched = true
          break
      if not matched:
        errs.add ValidationError(path: path, node: n,
          message: n.nodeType & " missing child " & cs.tag)
        result = false

proc validateTree*(root: Node; specs: seq[NodeSpec]): seq[ValidationError] =
  ## Empty result means the tree conforms. The root must match some spec;
  ## deeper checks follow spec childSpecs.
  result = @[]
  if root.isNil or specs.len == 0: return
  for spec in specs:
    var trial: seq[ValidationError] = @[]
    if checkSpec(spec, root, "/" & root.nodeType, trial) and trial.len == 0:
      return
  for spec in specs:
    var trial: seq[ValidationError] = @[]
    if spec.tag.len > 0 and spec.tag == root.nodeType:
      discard checkSpec(spec, root, "/" & root.nodeType, trial)
      result = trial
      return
  result = @[ValidationError(path: "/" & root.nodeType, node: root,
    message: "no spec matches root " & root.nodeType)]

proc isRepeatOf(spec: NodeSpec): bool =
  ## Untagged single-child spec with maxChildren -1: "one or more of child".
  result = spec.maxChildren == -1 and spec.tag.len == 0 and
    spec.childSpecs.len == 1 and spec.alts.len == 0

proc matchStrict(spec: NodeSpec; n: Node): bool

proc matchSeq(specs: seq[NodeSpec]; children: seq[Node]; si, ci: int): bool =
  ## Backtracking sequence match; all children must be consumed.
  result = false
  if si >= specs.len:
    result = ci == children.len
    return
  let spec = specs[si]
  if spec.isRepeatOf:
    let sub = spec.childSpecs[0]
    var run = 0
    while ci + run < children.len and matchStrict(sub, children[ci + run]):
      inc run
    let minK = if spec.optional: 0 else: 1
    for k in countdown(run, minK):
      if matchSeq(specs, children, si + 1, ci + k):
        result = true
        return
    return
  if spec.optional:
    if ci < children.len and matchStrict(spec, children[ci]) and
        matchSeq(specs, children, si + 1, ci + 1):
      result = true
      return
    result = matchSeq(specs, children, si + 1, ci)
    return
  result = ci < children.len and matchStrict(spec, children[ci]) and
    matchSeq(specs, children, si + 1, ci + 1)

proc matchStrict(spec: NodeSpec; n: Node): bool =
  result = false
  if n.isNil: return
  if spec.alts.len > 0:
    for alt in spec.alts:
      if matchStrict(alt, n):
        result = true
        return
    return
  if spec.isRepeatOf:
    result = matchStrict(spec.childSpecs[0], n)
    return
  if spec.tag.len > 0 and n.nodeType != spec.tag: return
  if spec.tag.len == 0 and n.kind != spec.kind: return
  if spec.maxChildren == -1 and spec.tag.len > 0 and spec.childSpecs.len == 1:
    result = true
    for c in n.children:
      if not matchStrict(spec.childSpecs[0], c):
        result = false
        break
    return
  if spec.childSpecs.len > 0:
    result = matchSeq(spec.childSpecs, n.children, 0, 0)
    return
  result = true

proc collectSpecInfo(specs: seq[NodeSpec]; tags: var seq[string];
    structural: var bool) =
  for spec in specs:
    if spec.tag.len > 0:
      if spec.tag notin tags: tags.add spec.tag
    if spec.childSpecs.len > 0: structural = true
    collectSpecInfo(spec.childSpecs, tags, structural)
    collectSpecInfo(spec.alts, tags, structural)

proc specTags*(specs: seq[NodeSpec]): tuple[tags: seq[string], structural: bool] =
  ## All node tags named by the specs, and whether any spec constrains
  ## children (grammar-derived specs do; hand-written tag lists may not).
  collectSpecInfo(specs, result.tags, result.structural)

proc validateStrict*(root: Node; specs: seq[NodeSpec]): seq[ValidationError] =
  ## Exact-consumption structural match of the whole tree. Empty result
  ## means the tree conforms strictly.
  result = @[]
  if root.isNil or specs.len == 0: return
  for spec in specs:
    if matchStrict(spec, root):
      return
  let permissive = validateTree(root, specs)
  if permissive.len > 0:
    result = permissive
    return
  result = @[ValidationError(path: "/" & root.nodeType, node: root,
    message: "tree does not conform to schema: " & root.nodeType)]
