## Reversible changes between Niftree nodes, in execution order.
import ./tree

type
  NodeChangeKind* = enum
    ChangeProperties, InsertNode, RemoveNode, ReplaceNode, ChangeSpan

  NodeChange* = object
    kind*: NodeChangeKind
    path*: seq[int]
    before*, after*: Node

  NodePatch* = seq[NodeChange]

proc properties(n: Node): Node =
  Node(kind: n.kind, tag: n.tag, text: n.text, field: n.field,
    comment: n.comment, span: n.span)

proc sameProperties(a, b: Node): bool =
  a.kind == b.kind and a.tag == b.tag and a.field == b.field and
    a.comment == b.comment and (a.kind == Empty or a.text == b.text)

proc sameNodes*(a, b: Node): bool =
  ## Node equality for revision purposes. Source positions are metadata.
  if a.isNil or b.isNil: return a.isNil and b.isNil
  if not sameProperties(a, b) or a.children.len != b.children.len: return false
  for i, node in a.children:
    if not sameNodes(node, b.children[i]): return false
  result = true

proc comparable(a, b: Node): bool =
  a.kind == b.kind and (a.kind != Compound or a.tag == b.tag)

proc compareNodes(a, b: Node; path: seq[int]; patch: var NodePatch) =
  if not comparable(a, b):
    patch.add NodeChange(kind: ReplaceNode, path: path,
      before: a.deepCopy, after: b.deepCopy)
    return
  if not sameProperties(a, b):
    patch.add NodeChange(kind: ChangeProperties, path: path,
      before: properties(a), after: properties(b))
  elif a.span != b.span or a.text != b.text:
    patch.add NodeChange(kind: ChangeSpan, path: path,
      before: properties(a), after: properties(b))

  let left = a.children
  let right = b.children
  var i, j, tail: int
  while i < min(left.len, right.len) and sameNodes(left[i], right[i]):
    compareNodes(left[i], right[i], path & i, patch)
    inc i
  j = i
  while tail < min(left.len - i, right.len - j) and
      sameNodes(left[left.high - tail], right[right.high - tail]):
    inc tail
  let aEnd = left.len - tail
  let bEnd = right.len - tail
  while i < aEnd and j < bEnd:
    if not sameNodes(left[i], right[j]):
      # Find a nearby unchanged sibling before treating the pair as an edit.
      # Limit lookahead so long, completely changed lists remain linear.
      var aligned = false
      for distance in 1 .. min(16, max(aEnd - i, bEnd - j) - 1):
        if i + distance < aEnd and sameNodes(left[i + distance], right[j]):
          for k in i ..< i + distance:
            patch.add NodeChange(kind: RemoveNode, path: path & j,
              before: left[k].deepCopy)
          i += distance
          aligned = true
          break
        if j + distance < bEnd and sameNodes(left[i], right[j + distance]):
          for k in j ..< j + distance:
            patch.add NodeChange(kind: InsertNode, path: path & k,
              after: right[k].deepCopy)
          j += distance
          aligned = true
          break
      if aligned: continue
    compareNodes(left[i], right[j], path & j, patch)
    inc i
    inc j
  while i < aEnd:
    patch.add NodeChange(kind: RemoveNode, path: path & j,
      before: left[i].deepCopy)
    inc i
  while j < bEnd:
    patch.add NodeChange(kind: InsertNode, path: path & j,
      after: right[j].deepCopy)
    inc j
  for k in 0 ..< tail:
    compareNodes(left[aEnd + k], right[bEnd + k], path & (bEnd + k), patch)

proc diffNodes*(before, after: Node): NodePatch =
  ## Both arguments must be non-nil validated trees. The patch owns its data.
  compareNodes(before, after, @[], result)

proc hasNodeChanges*(patch: NodePatch): bool =
  for change in patch:
    if change.kind != ChangeSpan: return true

proc check(ok: bool) =
  if not ok: raise newException(ValueError, "invalid Niftree node patch")

proc applyChange(root: var Node; change: NodeChange; reverse: bool) =
  let before = if reverse: change.after else: change.before
  let after = if reverse: change.before else: change.after
  let path = change.path
  var parent = root
  for i in 0 ..< path.len - 1:
    let child = path[i]
    check(child >= 0 and child < parent.children.len)
    parent = parent.children[child]
    check(not parent.isNil)
  let index = if path.len == 0: 0 else: path[^1]
  if before.isNil:
    check(path.len > 0 and not after.isNil and
      index >= 0 and index <= parent.children.len)
    parent.children.insert(after.deepCopy, index)
    return
  check(path.len == 0 or (index >= 0 and index < parent.children.len))
  let target = if path.len == 0: root else: parent.children[index]
  check(not target.isNil and sameProperties(target, before) and
    target.text == before.text and target.span == before.span)
  if change.kind in {ChangeProperties, ChangeSpan}:
    check(not after.isNil)
    target.kind = after.kind
    target.tag = after.tag
    target.text = after.text
    target.field = after.field
    target.comment = after.comment
    target.span = after.span
  else:
    check(sameNodes(target, before))
    if path.len == 0:
      check(not after.isNil)
      root = after.deepCopy
    elif after.isNil:
      parent.children.delete(index)
    else:
      parent.children[index] = after.deepCopy

proc applyPatchInPlace(root: var Node; patch: NodePatch; reverse: bool) =
  if reverse:
    for i in countdown(patch.high, 0):
      applyChange(root, patch[i], true)
  else:
    for change in patch:
      applyChange(root, change, false)

proc applyPatch*(root: Node; patch: NodePatch; reverse = false): Node =
  ## Return a detached result. A malformed patch cannot modify the input.
  check(not root.isNil)
  result = root.deepCopy
  applyPatchInPlace(result, patch, reverse)

type
  RevisionId* = int

  RevisionInfo* = object
    id*, parent*: RevisionId
    children*: seq[RevisionId]
    fork*: bool
    summary*: string

  HistoryRevision* = object
    parent*: RevisionId
    preferred*: RevisionId
    patch*: NodePatch
    indices*: seq[int]
    fork*: bool

  HistoryArchive* = object
    base*: Node
    revisions*: seq[HistoryRevision]
    mainTip*: RevisionId

  EditorHistory* = ref object
    archive: HistoryArchive
    children: seq[seq[RevisionId]]
    mainNext: seq[RevisionId]
    currentId: RevisionId
    working: Node
    undoRun: int
    followUndonePath: bool
    rewindFork: RevisionId

const NoRevision* = -1

proc hasRevision*(h: EditorHistory; id: RevisionId): bool =
  not h.isNil and id >= 0 and id < h.archive.revisions.len

proc current*(h: EditorHistory): RevisionId =
  if h.isNil: NoRevision else: h.currentId

proc revisionCount*(h: EditorHistory): int =
  if h.isNil: 0 else: h.archive.revisions.len

proc mainTip*(h: EditorHistory): RevisionId =
  if h.isNil: NoRevision else: h.archive.mainTip

proc childrenOf*(h: EditorHistory; id: RevisionId): seq[RevisionId] =
  if h.hasRevision(id): result = h.children[id]

proc mainChild*(h: EditorHistory; id: RevisionId): RevisionId =
  if h.hasRevision(id): h.mainNext[id] else: NoRevision

proc onMainTimeline*(h: EditorHistory; id: RevisionId): bool =
  h.hasRevision(id) and (id == h.mainTip or h.mainChild(id) != NoRevision)

proc revisionChanges*(h: EditorHistory; id: RevisionId): NodePatch =
  if not h.hasRevision(id): return
  for op in h.archive.revisions[id].patch:
    if op.kind != ChangeSpan:
      result.add NodeChange(kind: op.kind, path: op.path,
        before: op.before.deepCopy, after: op.after.deepCopy)

proc changeSummary*(op: NodeChange): string =
  case op.kind
  of InsertNode: "Insert " & op.after.nodeType
  of RemoveNode: "Remove " & op.before.nodeType
  of ReplaceNode: "Replace " & op.before.nodeType & " with " & op.after.nodeType
  of ChangeProperties: "Edit " & op.after.nodeType
  of ChangeSpan: "Update source position"

proc revisionInfo*(h: EditorHistory; id: RevisionId): RevisionInfo =
  result = RevisionInfo(id: NoRevision, parent: NoRevision)
  if not h.hasRevision(id): return
  let item = h.archive.revisions[id]
  result = RevisionInfo(id: id, parent: item.parent, children: h.children[id],
    fork: item.fork, summary: "Initial version")
  if item.fork: result.summary = "Fork from undo"
  elif id > 0:
    var count: int
    for op in item.patch:
      if op.kind != ChangeSpan:
        inc count
        if count == 1: result.summary = op.changeSummary()
    if count > 1: result.summary.add " +" & $(count - 1)

proc initHistory*(root: Node; indices: seq[int]): EditorHistory =
  EditorHistory(archive: HistoryArchive(base: root.deepCopy,
    revisions: @[HistoryRevision(parent: NoRevision, preferred: NoRevision,
      indices: indices)]), children: @[@[]], currentId: 0,
    mainNext: @[NoRevision], working: root.deepCopy, rewindFork: NoRevision)

proc endUndoRun*(h: EditorHistory) =
  if not h.isNil:
    h.undoRun = 0
    h.rewindFork = NoRevision

proc addRevision(h: EditorHistory; parent: RevisionId; patch: NodePatch;
                 indices: seq[int]; fork: bool): RevisionId =
  result = h.revisionCount
  h.archive.revisions.add HistoryRevision(parent: parent,
    preferred: NoRevision, patch: patch, indices: indices, fork: fork)
  h.children.add @[]
  h.mainNext.add NoRevision
  h.children[parent].add result

proc record*(h: EditorHistory; root: Node; indices: seq[int];
             amend = false): bool =
  if h.isNil or sameNodes(h.working, root): return false
  let latest = h.currentId
  if amend and latest > 0 and latest == h.archive.revisions.high and
      not h.archive.revisions[latest].fork and h.children[latest].len == 0:
    let previous = applyPatch(h.working, h.archive.revisions[latest].patch,
      reverse = true)
    let patch = diffNodes(previous, root)
    if patch.hasNodeChanges:
      h.archive.revisions[latest].patch = patch
      h.archive.revisions[latest].indices = indices
      h.working = root.deepCopy
      h.endUndoRun()
      h.followUndonePath = false
      return true
  let parent = latest
  h.currentId = h.addRevision(parent, diffNodes(h.working, root), indices, false)
  h.archive.revisions[parent].preferred = h.currentId
  if parent == h.mainTip:
    h.mainNext[parent] = h.currentId
    h.archive.mainTip = h.currentId
  h.followUndonePath = false
  h.working = root.deepCopy
  h.endUndoRun()
  result = true

proc parentOf(h: EditorHistory; id: RevisionId): RevisionId =
  h.archive.revisions[id].parent

proc backRevision*(h: EditorHistory): RevisionId =
  if h.isNil: return NoRevision
  var id = h.currentId
  while h.archive.revisions[id].fork:
    id = h.parentOf(id)
  result = h.parentOf(id)

proc followable(h: EditorHistory; id, exceptId: RevisionId): bool =
  id != NoRevision and id != exceptId and
    (not h.archive.revisions[id].fork or h.children[id].len > 0)

proc preferredChild(h: EditorHistory; id, exceptId: RevisionId): RevisionId =
  result = h.archive.revisions[id].preferred
  if h.followable(result, exceptId): return
  for i in countdown(h.children[id].high, 0):
    let child = h.children[id][i]
    if h.followable(child, exceptId): return child
  result = NoRevision

proc setMainTip(h: EditorHistory; tip: RevisionId) =
  for next in h.mainNext.mitems: next = NoRevision
  h.archive.mainTip = tip
  var child = tip
  while child > 0:
    let parent = h.parentOf(child)
    h.mainNext[parent] = child
    child = parent

proc makeMainTimeline*(h: EditorHistory; id: RevisionId): bool =
  ## Promote the selected branch through its preferred continuation.
  ## Promotion changes the designation without visiting or rewriting a tree.
  if not h.hasRevision(id) or h.onMainTimeline(id): return false
  var tip = id
  var next = h.preferredChild(tip, NoRevision)
  while next != NoRevision:
    tip = next
    next = h.preferredChild(tip, NoRevision)
  h.setMainTip(tip)
  h.endUndoRun()
  h.followUndonePath = false
  result = true

proc forwardChild(h: EditorHistory; id, exceptId: RevisionId): RevisionId =
  let main = h.mainChild(id)
  if not h.followUndonePath and main != NoRevision and main != exceptId:
    return main
  result = h.preferredChild(id, exceptId)

proc forwardRevision*(h: EditorHistory): RevisionId =
  if h.isNil: return NoRevision
  var id = h.currentId
  if id == h.mainTip and not h.followUndonePath: return NoRevision
  result = h.forwardChild(id, NoRevision)
  while result == NoRevision and h.archive.revisions[id].fork:
    let old = id
    id = h.parentOf(id)
    result = h.forwardChild(id, old)
  while result != NoRevision and h.archive.revisions[result].fork:
    if result == h.mainTip and not h.followUndonePath: break
    result = h.forwardChild(result, NoRevision)

proc treeAt*(h: EditorHistory; id: RevisionId): Node =
  ## Replay from the common ancestor of the target and current revision.
  if not h.hasRevision(id):
    raise newException(ValueError, "unknown Niftree revision")
  result = h.working.deepCopy
  var a = h.currentId
  var b = id
  var descend: seq[RevisionId]
  while a != b:
    if a > b:
      applyPatchInPlace(result, h.archive.revisions[a].patch, true)
      a = h.parentOf(a)
    else:
      descend.add b
      b = h.parentOf(b)
  for i in countdown(descend.high, 0):
    applyPatchInPlace(result, h.archive.revisions[descend[i]].patch, false)

proc indicesAt*(h: EditorHistory; id: RevisionId): seq[int] =
  if h.hasRevision(id): result = h.archive.revisions[id].indices

proc selectRevision*(h: EditorHistory; id: RevisionId; root: Node;
                     undoing: bool; redoing = false) =
  ## Called after the editor has validated the detached tree and cursor path.
  var a = h.currentId
  var b = id
  while a != b:
    if a > b:
      let parent = h.parentOf(a)
      if h.followable(a, NoRevision):
        h.archive.revisions[parent].preferred = a
      a = parent
    else:
      b = h.parentOf(b)
  # The destination's path takes precedence over the path we just left.
  var child = id
  while child != a:
    let parent = h.parentOf(child)
    if h.followable(child, NoRevision):
      h.archive.revisions[parent].preferred = child
    child = parent
  h.currentId = id
  h.working = root.deepCopy
  if not undoing:
    h.endUndoRun()
    if not redoing: h.followUndonePath = false
    return
  h.followUndonePath = true
  inc h.undoRun
  if h.undoRun < 2: return
  if h.rewindFork == NoRevision:
    h.rewindFork = h.addRevision(id, @[], h.indicesAt(id), true)
  else:
    let oldParent = h.parentOf(h.rewindFork)
    let pos = h.children[oldParent].find(h.rewindFork)
    h.children[oldParent].delete(pos)
    h.children[id].add h.rewindFork
    h.archive.revisions[h.rewindFork].parent = id
    h.archive.revisions[h.rewindFork].indices = h.indicesAt(id)
  h.currentId = h.rewindFork

proc exportHistory*(h: EditorHistory): HistoryArchive =
  if h.isNil: return
  result.base = h.archive.base.deepCopy
  result.mainTip = h.archive.mainTip
  result.revisions = h.archive.revisions
  for revision in result.revisions.mitems:
    for op in revision.patch.mitems:
      op.before = op.before.deepCopy
      op.after = op.after.deepCopy

proc importHistory*(data: sink HistoryArchive): EditorHistory =
  ## Check the graph before accepting it. Patches are checked during replay.
  check(not data.base.isNil and data.revisions.len > 0)
  result = initHistory(data.base, data.revisions[0].indices)
  result.children.setLen(data.revisions.len)
  result.mainNext.setLen(data.revisions.len)
  for id, item in data.revisions:
    if id == 0:
      check(item.parent == NoRevision and item.patch.len == 0 and not item.fork)
    else:
      check(item.parent >= 0 and item.parent < id)
      check(if item.fork: item.patch.len == 0 else: item.patch.hasNodeChanges)
      result.children[item.parent].add id
    if item.preferred != NoRevision:
      check(item.preferred > id and item.preferred < data.revisions.len and
        data.revisions[item.preferred].parent == id)
  result.archive = data
  var tip = result.archive.mainTip
  if tip == 0 or tip == NoRevision:
    # Older archives have no designation. Follow their earliest edits so
    # browsing alternate branches before upgrading cannot pick main.
    tip = 0
    while true:
      var next = NoRevision
      for child in result.children[tip]:
        if result.followable(child, NoRevision):
          next = child
          break
      if next == NoRevision: break
      tip = next
  check(result.hasRevision(tip))
  result.setMainTip(tip)
