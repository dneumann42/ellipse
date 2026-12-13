## Structured tree editor widget over a niftree Cursor.
##
## Editing feels like a regular text editor: the caret always sits in a
## leaf's text, typing and deleting act there immediately, and every
## motion (chars, words, lines, Home/End, PageUp/PageDown, click) moves
## the caret through the displayed text, hopping between leaves at
## edges. The filled, shadowed pill band outlines the caret's leaf — or, after
## structural selection, the selected subtree. Structural editing stays
## one key away: Alt+Up/Down expand/shrink the selection, Alt+Left/Right
## move it between siblings, Delete/Backspace on a compound selection
## deletes that node, Ctrl+Alt+Shift+D duplicates it and
## Ctrl+Alt+Shift+N/P swap it with its neighbours.
##
## Safety is unchanged: every text or structural change goes through
## niftree's validated Cursor ops (per keystroke for text), so the tree
## can never hold invalid syntax; a rejected edit leaves tree and
## display unchanged, flashes the border and sets `state.message`.
##
## Display mapping: for most drivers the displayed text is the driver's
## rendering of the tree, re-parsed once per edit and zip-walked against
## the live tree to map nodes to lines (driving pill, syntax colors from
## the driver's highlight query with captureOf fallback, and
## click-to-caret). The nim driver is splice mode instead:
## its bridge drops comment text, so the original source is displayed
## and edits are spliced into it at span offsets, then reparsed.
##
## Keys follow Emacs (the reference for every binding):
##
##   C-f/C-b (Right/Left)   forward/backward char, across leaves
##   M-f/M-b (C-Left/Right) forward/backward word; a word is a run
##                          of identifier chars in the displayed
##                          text, punctuation is skipped over
##   C-n/C-p (Down/Up)      next/previous line, goal column kept
##   C-a/C-e (Home/End)     line start/end; C-Home/C-End buffer ends
##   C-h/C-d (Backspace/Del) delete char, across leaves at edges
##   M-d / M-Backspace      kill word forward/backward
##   C-u / C-k              kill to line start / end (with a compound
##                          selection: kill the selected subtree)
##   C-w                    kill previous word (compound selection:
##                          kill the selected subtree)
##   C-y                    yank the last kill (text or subtree)
##   C-t                    transpose chars in the caret leaf
##   C-Space/C-@            set mark: the region mark..caret is
##                          highlighted and extended by motions;
##                          kills delete it, typing replaces it,
##                          Backspace/Delete delete it
##   M-\\                    delete horizontal space around the caret
##   C-o / M-o              open line above / below (pending line:
##                          typed text stays outside the tree until
##                          Enter or a motion commits it, if it then
##                          parses and validates; Esc/C-g discards)
##   C-M-f/C-M-b            forward/backward sexp: next/previous
##                          sibling expression of the pill node,
##                          ascending to ancestors when none remains
##   C-M-n/C-M-p            forward/backward list: same, starting at
##                          the pill's containing compound
##   C-M-u / Alt-Up         backward-up-list: select the parent
##   C-M-d                  down-list: select the first child (from
##                          a leaf: first child of the next compound)
##   Alt-Up/Alt-Down        expand/shrink the selection
##   Alt-Left/Alt-Right     sexp sibling (as C-M-f/C-M-b)
##   Alt-Home/Alt-End       first/last sibling
##   C-M-S-d/n/p            duplicate / swap with next / previous
##   Alt-Shift-Up/Down      move the current line up/down
##   PageUp/PageDown, C-v/M-v  page motions
##   Esc / C-g              clear selection, cancel pending line
##
## Right/Left, C-f/C-b     step onto and along keyword tags:
##                          compounds render their keyword as a
##                          caret stop (var/let/proc/if/...), so
##                          keywords encoded as tags are editable
##                          tokens like any leaf
## M-/ / C-/                open completion for this position:
##                          tag replacements on a keyword (only
##                          tags that work there are offered),
##                          types in a type slot (they outrank
##                          names), names/operators on a leaf,
##                          statement forms on a pending line.
##                          Typing on a tag stop, or the first
##                          character of a pending line, opens
##                          it automatically. Typing filters;
##                          C-n/C-p and M-n/M-p move; Tab (and
##                          Enter, except un-navigated on a
##                          pending line) accepts; Esc closes.
##                          Accepting a form lands with its
##                          placeholder token selected.
## Typing an opener bracket inserts the matching closer with
## the caret between; Backspace just after an opener, or
## Delete just before a closer, deletes the pair together
## (contents kept); typing a closer that is already there
## steps over it.
##
## RET/C-j inserts a newline in the caret leaf where it accepts
## one (string/comment text); elsewhere it opens a pending line
## below, so Enter is never a dead key. Kills that cross leaves are applied
## as one display-range edit and commit only if the result still
## parses and validates; otherwise the text is unchanged. Typing
## into a Char leaf replaces its single character.
import std/[algorithm, hashes, math, monotimes, options, sequtils, strutils, tables,
  unicode]
import bumpy
import chroma
import nifkit
import niftree/[tree, driver, editor, queries, validate]
import ./context

defineEvent CursorMoved(id: WidgetId, path: string)
defineEvent TreeChanged(id: WidgetId)
defineEvent EditRejected(id: WidgetId, message: string)

const
  treeLineHeight* = 22'f32
  treeFontSize* = 16'f32

const
  treePadX = 10'f32
  treePadTop = 6'f32
  pillPadX = 6'f32
  pillPadY = 2'f32

type
  TreeSeg* = object
    ## One node's span on one rendered line, in rune columns.
    line*, c0*, c1*: int

  PillSeg* = object
    ## One line of a node's extent in widget-local pixels.
    line*: int
    x0*, x1*: float32

  TagStop = tuple[idx: seq[int], seg: TreeSeg, word: string]
    ## A caret stop on a compound's keyword tag ("var" of a var decl):
    ## the compound's indices, the keyword's segment, and its word.

  TreeRun* = object
    c0*, c1*: int
    capture*: string


  HistoryInput = enum
    HistorySeparate, HistoryTyping, HistoryBackspace, HistoryDelete

  RevisionView* = object
    source*: string
    caret*: seq[int]
    offset*, gap*: int

  TreeEditorState* = ref object
    cursor*: Cursor
    driver*: Driver
    path*: string
    limits*: CodecLimits
    revisionViews*: seq[RevisionView]
    historyVersion*: int
    historyInput, lastHistoryInput: HistoryInput
    historyInputTime: int64
    historyGroupId: RevisionId
    version*: int          ## bumped on every successful edit
    message*: string       ## last rejection / note, "" when clean
    caretIdx: seq[int]       ## indices of the caret stop (leaf)
    caretInNode: int         ## rune offset in the caret node's text
    markOffset: int          ## display rune offset of the mark
    markActive: bool         ## a mark/region selection is active
    mouseAnchor: bool        ## a mouse click anchored the mark
    caretGap: int            ## display runes from caret leaf edge to
                             ## the true caret offset in a gap (set
                             ## by display-range edits, cleared on
                             ## any caret motion)
    onTag: bool              ## caret rests on a keyword tag stop:
                             ## caretIdx is the compound, caretInNode
                             ## the offset in its keyword word
    tagStops: seq[TagStop]   ## keyword tag stops in the current display
    complActive: bool        ## a completion popup is open
    complItems: seq[CompletionItem]  ## filtered + ranked candidates
    complAll: seq[CompletionItem]    ## all trial-valid candidates
    complSelected: int
    complFilter: string      ## typed query filtering complItems
    complNavigated: bool     ## the user moved the selection (arrows)
    complIdx: seq[int]       ## anchor node: leaf, or compound for tags
    complRange: tuple[a, b: int]  ## display rune range replaced on accept
    complSlot: SlotKind
    complTrialCache: Table[string, bool]
    selIdx: seq[int]         ## structural selection override indices
    selActive: bool        ## a structural selection is active (may be root)
    goalCol: int             ## vertical-motion goal column (-1 = none)
    lineStarts: seq[int]     ## rune offsets of displayed line starts
    lineByteStarts: seq[int] ## byte offsets of displayed line starts
    pending: bool            ## an unmaterialized new line is being typed
    pendingText: seq[Rune]   ## pending text typed so far (after indent)
    pendingBytePos: int      ## byte offset where pending text starts
    pendingLine: int         ## display line of the pending line
    pendingIndent: int       ## indent runes before the pending text
    pendingSavedText: string ## display text before the pending line
    pendingSavedIdx: seq[int]
    pendingSavedOff: int
    killNode: Node           ## last killed subtree (for Ctrl+Y)
    killAnchorIdx: seq[int]  ## where the killed subtree belonged
    builtVersion: int
    text: string
    lines: seq[string]
    lineRunes: seq[seq[Rune]]
    segments: Table[string, seq[TreeSeg]]
    runsByLine: seq[seq[TreeRun]]
    highlightQ: Query
    highlightQLoaded: bool
    highlightQOk: bool
    queryCaps: Table[int, string]  ## node identity -> capture from highlight query
    spanAllocPos: int  ## document-order leaf allocation cursor (splice)
    reparsed: Node
    broken: bool           ## render/reparse mapping unavailable
    spliceMode: bool       ## nim: display original source, splice edits in
    displayText: string    ## splice mode: the displayed (original) source
    scrollLine: int
    killText: string
    rejectFrame: int
    caretPosAnim*: Animated[Vec2]     ## animated caret position (widget-local px)
    caretGrowAnim*: Animated[float32] ## animated caret size, 0..1 (grow-in)
    pillFromRects*: seq[Rect]         ## pill morph: rects at last retarget
    pillToRects*: seq[Rect]           ## pill morph: current target rects
    pillCurRects*: seq[Rect]          ## pill morph: rects drawn last frame
    pillMorph*: Animated[float32]     ## pill morph progress 0..1 (damped)
    caretAnimInit*: bool
    pillMorphInit*: bool

proc callParse(d: Driver; input: ParseInput): ParseResult {.gcsafe.} =
  ## Driver procs are plain closures; duck's keymap actions (GC-safe by
  ## type) reach them through these barriers.
  {.cast(gcsafe).}:
    result = d.parse(input)

proc callRender(d: Driver; n: Node): string {.gcsafe.} =
  {.cast(gcsafe).}:
    result = d.render(n)

proc callCapture(d: Driver; n: Node): string {.gcsafe.} =
  {.cast(gcsafe).}:
    result = d.captureOf(n)

proc callLoadQuery(text: string): Query {.gcsafe.} =
  {.cast(gcsafe).}:
    result = loadQuery(text)

proc callRunQuery(q: Query; root: Node): seq[CaptureMatch] {.gcsafe.} =
  {.cast(gcsafe).}:
    result = q.query(root)

proc callDedupe(ms: seq[CaptureMatch]): seq[CaptureMatch] {.gcsafe.} =
  {.cast(gcsafe).}:
    result = dedupeCaptures(ms)

proc callTagWord(d: Driver; n: Node): string {.gcsafe.} =
  {.cast(gcsafe).}:
    result = if d.isNil or d.tagWordOf.isNil: "" else: d.tagWordOf(n)

proc callTagWordKnown(d: Driver): bool {.gcsafe.} =
  ## True when the driver defines tagWordOf (so only its verdicts
  ## count for tag stops); false means fall back to segment shape.
  not d.isNil and not d.tagWordOf.isNil

proc callComplete(d: Driver; ctx: CompletionContext): seq[CompletionItem] {.gcsafe.} =
  {.cast(gcsafe).}:
    result = if d.isNil or d.complete.isNil: @[] else: d.complete(ctx)

proc callSlotOf(d: Driver; ctx: CompletionContext): SlotKind {.gcsafe.} =
  {.cast(gcsafe).}:
    result = if d.isNil or d.slotOf.isNil: ctx.slot else: d.slotOf(ctx)

proc makeCursor(driver: Driver; tree: Node): Cursor {.gcsafe.} =
  {.cast(gcsafe).}:
    result = newCursor(tree, driver)

proc ensureCache(s: TreeEditorState) {.gcsafe.}
  ## Forward declaration: defined with the layout cache below.

proc pillIndices(s: TreeEditorState): seq[int] {.gcsafe.}
proc pathStringFor(root: Node; idx: seq[int]): string {.gcsafe.}
proc firstLeafStopOf(root: Node; base: seq[int]): seq[int] {.gcsafe.}
proc nodeAtIndices(root: Node; idx: openArray[int]): Node {.gcsafe.}
proc hopLeaf(s: TreeEditorState; dir: int): bool {.gcsafe.}
proc gotoRenderedPoint*(s: TreeEditorState; line, byteCol: int): bool {.gcsafe.}
proc displayRunes(s: TreeEditorState): seq[Rune] {.gcsafe.}
proc applyDisplayRange(s: TreeEditorState; firstOff, lastOff: int;
                       replacement: string; frame: int;
                       storeKill: bool): string
proc tagAtCaret*(s: TreeEditorState): string {.gcsafe.}
proc tagStopAt(s: TreeEditorState; idx: seq[int]): Option[TagStop] {.gcsafe.}
proc tagStopAtOffset(s: TreeEditorState; offset: int): Option[TagStop] {.gcsafe.}
proc syncCaretToTag(s: TreeEditorState; idx: seq[int]; offset: int) {.gcsafe.}
proc closeCompletion(s: TreeEditorState) {.gcsafe.}
proc openCompletion(s: TreeEditorState; initialFilter: string): bool {.gcsafe.}
proc applyDisplayRanges(s: TreeEditorState;
                        ranges: seq[tuple[a, b: int]];
                        replacements: seq[string]; frame: int;
                        storeKill: bool): string
proc runeColByteLen(runes: seq[Rune]; col: int): int {.gcsafe.}
proc offsetToLineByteCol(s: TreeEditorState; runeOff: int):
    tuple[line, byteCol: int]
proc moveChar(s: TreeEditorState; dir: int): bool

proc newTreeEditorState*(driver: Driver; path: string; tree: Node;
                         limits: CodecLimits): TreeEditorState {.gcsafe.} =
  ## A state over an already-parsed tree. Raises EditorError when the
  ## tree does not conform to the driver.
  result = TreeEditorState(cursor: makeCursor(driver, tree),
    driver: driver, path: path, limits: limits, builtVersion: -1,
    rejectFrame: -1000, goalCol: -1)
  result.caretIdx = firstLeafStopOf(tree, @[])

proc tryTreeEditor*(driver: Driver; path, source: string;
                    limits: CodecLimits):
    tuple[state: TreeEditorState, ok: bool, message: string] {.gcsafe.} =
  ## Parses `source` and builds a state when the result is a tree the
  ## editor may hold: a driver with a renderer, no error diagnostics,
  ## and a tree that passes the cursor's validation.
  if driver.isNil:
    return (nil, false, "no driver for path: " & path)
  if driver.render.isNil:
    return (nil, false, "driver " & driver.name & " has no renderer")
  var res: ParseResult
  try:
    res = callParse(driver, ParseInput(path: path, source: source,
      stage: Parse, limits: limits))
  except CatchableError as e:
    return (nil, false, e.msg)
  if res.tree.isNil:
    var msg = "empty parse tree"
    if res.diagnostics.len > 0: msg = res.diagnostics[0].message
    return (nil, false, msg)
  for dg in res.diagnostics:
    if dg.severity == Error:
      return (nil, false, dg.message)
  try:
    result.state = newTreeEditorState(driver, path, res.tree, limits)
    ## Display-text mode for every driver: the displayed source is
    ## the user's text (never a re-rendering), the tree is parsed
    ## from it, and edits splice rendered fragments back into it.
    ## That preserves comments/formatting the renderers would lose
    ## (e.g. nim) and lets a pending line exist outside the tree.
    result.state.spliceMode = true
    result.state.displayText = source
    result.state.ensureCache()
    result.ok = true
  except EditorError as e:
    let msg = if e.errors.len > 0: e.errors[0].message else: e.msg
    result = (nil, false, msg)

proc editorText*(s: TreeEditorState): string {.gcsafe.} =
  ## The rendered source for the current tree (the cached rendering
  ## when it is current).
  if s.isNil or s.cursor.isNil: return ""
  if s.spliceMode: return s.displayText
  if s.builtVersion == s.version: return s.text
  try:
    result = callRender(s.driver, s.cursor.rootNode)
  except CatchableError:
    result = s.text

proc sameNode(a, b: Node): bool =
  cast[pointer](a) == cast[pointer](b)

proc indexOfChild(parent, child: Node): int =
  result = -1
  if parent.isNil: return
  for i, c in parent.children:
    if sameNode(c, child): return i

proc cursorIndices*(s: TreeEditorState): seq[int] =
  ## Child-index path of the cursor node from the root (for snapshots
  ## and for restoring with `Cursor.gotoIndices`).
  result = @[]
  if s.isNil or s.cursor.isNil: return
  for i in 1 ..< s.cursor.path.len:
    result.add indexOfChild(s.cursor.path[i - 1], s.cursor.path[i])

proc cursorSummary*(s: TreeEditorState): string {.gcsafe.} =
  ## "/object/1:pair · pair · caret 3" style status text.
  if s.isNil or s.cursor.isNil: return ""
  let node = nodeAtIndices(s.cursor.rootNode, s.pillIndices())
  let t = if node.isNil: "" else: node.nodeType
  result = pathStringFor(s.cursor.rootNode, s.pillIndices()) &
    "  ·  " & t
  if s.pending:
    result &= "  ·  pending"
  elif s.onTag:
    result &= "  ·  tag " & s.tagAtCaret()
  elif not s.selActive:
    result &= "  ·  caret " & $s.caretInNode
  if s.complActive and s.complItems.len > 0 and
      s.complSelected >= 0 and s.complSelected < s.complItems.len:
    result &= "  ·  complete: " & s.complItems[s.complSelected].label

proc indicesKey(idx: openArray[int]): string =
  result = ""
  for i, v in idx:
    if i > 0: result.add ","
    result.add $v

proc nodeAtIndices(root: Node; idx: openArray[int]): Node {.gcsafe.} =
  result = root
  for i in idx:
    if result.isNil or i < 0 or i >= result.children.len: return nil
    result = result.children[i]

proc leafStopsOf(root: Node): seq[tuple[idx: seq[int], node: Node]] {.gcsafe.} =
  ## Pre-order caret stops: leaves and childless compounds.
  var stack: seq[tuple[idx: seq[int], node: Node]] = @[(@[], root)]
  while stack.len > 0:
    let cur = stack[^1]
    stack.setLen(stack.len - 1)
    if cur.node.isNil: continue
    if cur.node.kind != Compound or cur.node.children.len == 0:
      result.add cur
    else:
      for i in countdown(cur.node.children.len - 1, 0):
        stack.add (cur.idx & i, cur.node.children[i])

proc firstLeafStopOf(root: Node; base: seq[int]): seq[int] {.gcsafe.} =
  let baseNode = nodeAtIndices(root, base)
  if baseNode.isNil: return base
  if baseNode.kind != Compound or baseNode.children.len == 0:
    return base
  for st in leafStopsOf(baseNode):
    return base & st.idx
  base

proc isExportMarkerStop(root: Node; idx: seq[int]; node: Node): bool {.gcsafe.} =
  ## Nim bridge export markers are separate Ident "x" leaves after a
  ## declaration name (Person*); they are part of the name's display,
  ## not caret stops of their own. The parent whitelist keeps field
  ## accesses such as a.x (dot expression) as real stops.
  if node.isNil or node.kind != Ident or node.text != "x": return false
  if idx.len == 0 or idx[^1] == 0: return false
  let parent = nodeAtIndices(root, idx[0 ..< idx.len - 1])
  if parent.isNil: return false
  if parent.nodeType notin ["proc", "func", "method", "iterator",
      "template", "macro", "converter", "type", "fld", "let", "var",
      "const", "using", "genericParams", "typevars", "param", "enum"]:
    return false
  let prev = parent.children[idx[^1] - 1]
  result = not prev.isNil and prev.kind == Ident

proc visibleStopsIn(s: TreeEditorState):
    seq[tuple[idx: seq[int], node: Node]] {.gcsafe.} =
  ## Caret stops with visible text, from the already-built segment
  ## table (no cache rebuild): excludes Empty placeholders ("."),
  ## Nim export markers, segmentless stops, and zero-width childless
  ## compounds (collapsed bridge spans such as an empty params
  ## list). String/Char leaves keep their stop at zero width.
  for st in leafStopsOf(s.cursor.rootNode):
    if st.node.isNil: continue
    if st.node.kind == Empty: continue
    if st.node.kind == Ident and
        (st.node.text == "," or st.node.text == ";") and
        not s.driver.isNil and s.driver.name == "nim":
      # Bridge separator leaves in declaration lists (a, b: int);
      # punctuation the caret steps over, like the dots in a.b.
      continue
    if isExportMarkerStop(s.cursor.rootNode, st.idx, st.node): continue
    let segs = s.segments.getOrDefault(indicesKey(st.idx))
    if segs.len == 0: continue
    var width = 0
    for sg in segs: width += max(0, sg.c1 - sg.c0)
    if st.node.kind == Compound and st.node.text.len == 0 and
        (width == 0 or st.node.children.len == 0):
      continue
    result.add st

proc visibleLeafStops(s: TreeEditorState):
    seq[tuple[idx: seq[int], node: Node]] {.gcsafe.} =
  s.ensureCache()
  result = s.visibleStopsIn()

proc firstVisibleStopOf(s: TreeEditorState; base: seq[int]): seq[int] {.gcsafe.} =
  ## First visible caret stop at or under `base`; falls back to the
  ## first visible stop in the tree, then to the first tree stop.
  s.ensureCache()
  let stops = s.visibleStopsIn()
  for st in stops:
    if st.idx.len >= base.len and
        (base.len == 0 or st.idx[0 ..< base.len] == base):
      return st.idx
  if stops.len > 0: return stops[0].idx
  result = firstLeafStopOf(s.cursor.rootNode, base)

proc textRuneLen(n: Node): int {.gcsafe.} =
  if n.isNil: 0 else: n.text.runeLen

proc pillIndices(s: TreeEditorState): seq[int] {.gcsafe.} =
  result = if s.selActive: s.selIdx else: s.caretIdx

proc caretNode(s: TreeEditorState): Node {.gcsafe.} =
  nodeAtIndices(s.cursor.rootNode, s.caretIdx)

proc pillNode(s: TreeEditorState): Node {.gcsafe.} =
  nodeAtIndices(s.cursor.rootNode, s.pillIndices())

proc syncCaretTo(s: TreeEditorState; idx: seq[int]; offset: int) {.gcsafe.} =
  ## Moves the caret to a stop/offset and clears any structural
  ## selection override (the pill then follows the caret node).
  s.caretIdx = idx
  s.selIdx = @[]; s.selActive = false
  s.caretGap = 0
  s.onTag = false
  s.caretInNode = clamp(offset, 0, textRuneLen(s.caretNode()))
  s.goalCol = -1

proc syncCaretToTag(s: TreeEditorState; idx: seq[int]; offset: int) {.gcsafe.} =
  ## Moves the caret onto the keyword tag stop of the compound at idx
  ## (caretIdx stays the compound; caretInNode offsets into its word).
  s.caretIdx = idx
  s.selIdx = @[]; s.selActive = false
  s.caretGap = 0
  s.onTag = true
  let stop = s.tagStopAt(idx)
  let maxOff = if stop.isSome: stop.get.word.runeLen else: 0
  s.caretInNode = clamp(offset, 0, maxOff)
  s.goalCol = -1

proc tagStopAt(s: TreeEditorState; idx: seq[int]): Option[TagStop] {.gcsafe.} =
  for st in s.tagStops:
    if st.idx == idx: return some(st)
  none(TagStop)

proc tagStopAtOffset(s: TreeEditorState; offset: int): Option[TagStop] {.gcsafe.} =
  ## The tag stop whose keyword segment contains a display rune
  ## offset (the segment end counts: word motion lands there).
  if s.lineStarts.len == 0: return
  for st in s.tagStops:
    if st.seg.line < 0 or st.seg.line >= s.lineStarts.len: continue
    let a = s.lineStarts[st.seg.line] + st.seg.c0
    let b = s.lineStarts[st.seg.line] + st.seg.c1
    if offset >= a and offset <= b: return some(st)
  none(TagStop)

proc idxLess(a, b: seq[int]): bool =
  ## Lexicographic path order (document order for index paths).
  for i in 0 ..< min(a.len, b.len):
    if a[i] != b[i]: return a[i] < b[i]
  a.len < b.len

proc setSelection*(s: TreeEditorState; idx: seq[int]) =
  ## Restores caret from a saved index path (snapshot restore).
  if s.isNil or s.cursor.isNil: return
  if nodeAtIndices(s.cursor.rootNode, idx).isNil: return
  s.selIdx = @[]; s.selActive = false
  s.caretIdx = s.firstVisibleStopOf(idx)
  s.caretInNode = 0
  s.goalCol = -1
  discard s.cursor.gotoIndices(idx)

proc revisionView(s: TreeEditorState): RevisionView =
  RevisionView(source: s.editorText(), caret: s.caretIdx,
    offset: s.caretInNode, gap: s.caretGap)

proc enableHistory*(s: TreeEditorState) =
  if s.cursor.history.isNil:
    s.cursor.enableHistory(automatic = false)
    s.revisionViews = @[s.revisionView()]

proc endHistoryGroup*(s: TreeEditorState) =
  s.lastHistoryInput = HistorySeparate

proc clearHistory*(s: TreeEditorState) =
  if s.cursor.history.isNil: return
  s.cursor.clearHistory()
  let view = if s.pending:
      RevisionView(source: s.pendingSavedText, caret: s.pendingSavedIdx,
        offset: s.pendingSavedOff)
    else: s.revisionView()
  s.revisionViews = @[view]
  s.endHistoryGroup()
  inc s.historyVersion

proc recordHistory(s: TreeEditorState; groupable = false) {.gcsafe.} =
  let h = s.cursor.history
  if h.isNil: return
  let input = if groupable: s.historyInput else: HistorySeparate
  let now = getMonoTime().ticks
  const groupTimeout = 750_000_000'i64  # 750 ms
  let amend = input != HistorySeparate and input == s.lastHistoryInput and
    h.current == s.historyGroupId and now - s.historyInputTime <= groupTimeout
  {.cast(gcsafe).}:
    if s.cursor.recordRevision(amend):
      if h.current == s.revisionViews.len:
        s.revisionViews.add s.revisionView()
      else:
        s.revisionViews[h.current] = s.revisionView()
      inc s.historyVersion
      s.historyGroupId = h.current
      s.lastHistoryInput = input
      s.historyInputTime = now
    elif input == HistorySeparate:
      s.endHistoryGroup()

proc restoreHistory*(s: TreeEditorState; history: EditorHistory;
                     views: sink seq[RevisionView]; id: RevisionId): bool =
  ## Adopt a history over an already parsed working document.
  if not history.hasRevision(id) or views.len != history.revisionCount:
    return false
  try:
    let tree = history.treeAt(id)
    let candidate = makeCursor(s.driver, tree)
    if not candidate.gotoIndices(history.indicesAt(id)): return false
    history.selectRevision(id, tree, false)
    s.cursor.history = history
    s.revisionViews = views
    s.recordHistory()  # A node change on disk becomes a child of the saved revision.
    result = true
  except ValueError:
    discard

proc showRevision(s: TreeEditorState) =
  s.endHistoryGroup()
  let h = s.cursor.history
  let id = h.current
  let info = h.revisionInfo(id)
  if info.fork:
    # A newly created or extended rewind gives the branch its target's view.
    if id >= s.revisionViews.len: s.revisionViews.setLen(id + 1)
    s.revisionViews[id] = s.revisionViews[info.parent]
  let view = s.revisionViews[id]
  s.displayText = view.source
  s.pending = false
  s.pendingText = @[]
  s.markActive = false
  s.mouseAnchor = false
  s.message = ""
  inc s.version
  inc s.historyVersion
  s.ensureCache()
  let idx = if nodeAtIndices(s.cursor.rootNode, view.caret).isNil:
      s.firstVisibleStopOf(@[])
    else: view.caret
  s.syncCaretTo(idx, view.offset)
  s.caretGap = view.gap

proc checkoutRevision*(s: TreeEditorState; id: RevisionId): bool {.gcsafe.} =
  {.cast(gcsafe).}:
    if s.cursor.checkout(id):
      s.showRevision()
      result = true

proc undoRevision*(s: TreeEditorState): bool {.gcsafe.} =
  {.cast(gcsafe).}:
    if s.cursor.undo():
      s.showRevision()
      result = true

proc redoRevision*(s: TreeEditorState): bool {.gcsafe.} =
  {.cast(gcsafe).}:
    if s.cursor.redo():
      s.showRevision()
      result = true

proc caretOnTag*(s: TreeEditorState): bool {.gcsafe.} =
  ## True when the caret rests on a keyword tag stop.
  not s.isNil and s.onTag

proc tagAtCaret*(s: TreeEditorState): string {.gcsafe.} =
  ## The keyword word under a tag-stop caret ("" otherwise).
  if s.isNil or not s.onTag: return ""
  s.ensureCache()
  let stop = s.tagStopAt(s.caretIdx)
  if stop.isSome: result = stop.get.word

proc caretState*(s: TreeEditorState):
    tuple[idx: seq[int], offset: int, selected: bool, pending: bool] =
  ## Current caret stop indices, offset in its text, and whether a
  ## structural (compound) selection override or pending line is active.
  if s.isNil: return (@[], 0, false, false)
  result = (s.caretIdx, s.caretInNode, s.selActive, s.pending)

proc pathStringFor(root: Node; idx: seq[int]): string {.gcsafe.} =
  result = ""
  var n = root
  if n.isNil: return ""
  result = "/" & n.nodeType
  for i in idx:
    if i < 0 or i >= n.children.len: break
    n = n.children[i]
    result &= "/" & $i & ":" & n.nodeType

proc segRangeOffset(s: TreeEditorState; segs: seq[TreeSeg]):
    tuple[startOffset, endOffset: int] {.gcsafe.} =
  if segs.len == 0 or s.lineStarts.len == 0: return (0, 0)
  let f = segs[0]
  let l = segs[^1]
  result = (s.lineStarts[f.line] + f.c0, s.lineStarts[l.line] + l.c1)

proc quoteAdj(s: TreeEditorState; idx: seq[int]; node: Node): int {.gcsafe.} =
  ## 1 when the rendered leaf starts with a quote the leaf text lacks
  ## (quoted string renderings), else 0.
  result = 0
  if node.isNil or node.kind != String: return
  let segs = s.segments.getOrDefault(indicesKey(idx))
  if segs.len == 0: return
  let f = segs[0]
  if f.line >= 0 and f.line < s.lineRunes.len and
      f.c0 < s.lineRunes[f.line].len and
      s.lineRunes[f.line][f.c0] == Rune('"'):
    result = 1

proc selectIndicesMotion(s: TreeEditorState; idx: seq[int]): bool =
  ## Selects `idx` as the pill node and lands the caret on its first
  ## visible stop (the landing every structural motion shares).
  if nodeAtIndices(s.cursor.rootNode, idx).isNil: return false
  s.selIdx = idx; s.selActive = true
  s.markActive = false
  s.mouseAnchor = false
  s.caretIdx = s.firstVisibleStopOf(idx)
  s.caretInNode = 0; s.caretGap = 0; s.goalCol = -1
  result = true

proc downList(s: TreeEditorState): bool =
  ## Emacs down-list: descend the pill into its first child; when the
  ## caret already sits in that child, drop the selection instead
  ## (point is inside the list). From a leaf, move to the first child
  ## of the next compound in document order.
  let pill = s.pillIndices()
  let node = s.pillNode()
  if not node.isNil and node.children.len > 0:
    let child = pill & 0
    if child == s.caretIdx:
      s.selIdx = @[]; s.selActive = false
    else:
      discard s.selectIndicesMotion(child)
    result = true
    return
  var stack: seq[tuple[idx: seq[int], node: Node]] =
    @[(@[], s.cursor.rootNode)]
  var past = false
  while stack.len > 0:
    let cur = stack[^1]
    stack.setLen(stack.len - 1)
    if cur.node.isNil: continue
    if cur.idx == pill:
      past = true
    elif past and cur.node.kind == Compound and
        cur.node.children.len > 0:
      result = s.selectIndicesMotion(cur.idx & 0)
      return
    for i in countdown(cur.node.children.len - 1, 0):
      stack.add (cur.idx & i, cur.node.children[i])
  result = false

proc leafForOffset(s: TreeEditorState; target: int):
    tuple[idx: seq[int], node: Node, inLeaf: int] {.gcsafe.} =
  ## Nearest caret stop to a rendered-text rune offset.
  var bestDist = high(int)
  var targetLine = 0
  for i in 0 ..< s.lineStarts.len:
    if s.lineStarts[i] <= target: targetLine = i
    else: break
  for stop in s.visibleLeafStops():
    let segs = s.segments.getOrDefault(indicesKey(stop.idx))
    let (rs, re) = s.segRangeOffset(segs)
    var dist = if target < rs: rs - target
      elif target > re: target - re else: 0
    # Prefer stops on the target line over nearer stops on other lines,
    # so clicking a line lands in that line's text.
    if dist > 0 and segs[0].line != targetLine and
        segs[^1].line != targetLine:
      dist += high(int) div 4
    when defined(treeDebugLeaf2):
      echo "TARGET ", target, " targetLine=", targetLine, " lineStarts=", s.lineStarts
    if dist < bestDist:
      bestDist = dist
      result = (stop.idx, stop.node,
        clamp(target - rs - s.quoteAdj(stop.idx, stop.node), 0,
          textRuneLen(stop.node)))
      if dist == 0: break

proc leafForOffsetDir(s: TreeEditorState; target: int; dir: int):
    tuple[idx: seq[int], node: Node, inLeaf: int] {.gcsafe.} =
  ## Leaf for a display rune offset, for vertical/word motions.
  ## Stops on the target line win: the containing stop, else the
  ## nearest edge on that line (so landing on punctuation between
  ## two leaves does not skip to the following expression). At a
  ## boundary shared by two stops, forward motion prefers the leaf
  ## ending there and backward motion the leaf starting there.
  ## Only when the target line has no stop at all (blank or
  ## punctuation-only line) does the search fall back directionally
  ## to the next (dir > 0) or previous (dir < 0) stop.
  let stops = s.visibleLeafStops()
  if stops.len == 0: return (@[], nil, 0)
  var targetLine = 0
  for i in 0 ..< s.lineStarts.len:
    if s.lineStarts[i] <= target: targetLine = i
    else: break
  proc inLeafOf(stop: tuple[idx: seq[int], node: Node]; rs: int): int {.gcsafe.} =
    clamp(target - rs - s.quoteAdj(stop.idx, stop.node), 0,
      textRuneLen(stop.node))
  var bestIdx: seq[int] = @[]
  var bestNode: Node = nil
  var bestIn = 0
  var bestDist = high(int)
  var bestAtStart = false
  var bestAtEnd = false
  var hasSameLine = false
  for stop in stops:
    let segs = s.segments.getOrDefault(indicesKey(stop.idx))
    if segs.len == 0: continue
    if segs[0].line > targetLine or segs[^1].line < targetLine: continue
    hasSameLine = true
    let (rs, re) = s.segRangeOffset(segs)
    if target >= rs and target <= re:
      let atStart = target == rs
      let atEnd = target == re
      if bestNode.isNil or bestDist > 0 or
          (dir > 0 and atEnd and not atStart and not bestAtEnd) or
          (dir < 0 and atStart and not atEnd and not bestAtStart):
        bestIdx = stop.idx; bestNode = stop.node
        bestIn = inLeafOf(stop, rs)
        bestAtStart = atStart; bestAtEnd = atEnd
        bestDist = 0
    else:
      let dist = if target < rs: rs - target else: target - re
      if bestNode.isNil or dist < bestDist:
        bestIdx = stop.idx; bestNode = stop.node
        bestIn = inLeafOf(stop, rs)
        bestAtStart = false; bestAtEnd = false
        bestDist = dist
  if hasSameLine and not bestNode.isNil:
    return (bestIdx, bestNode, bestIn)
  if dir > 0:
    for stop in stops:
      let segs = s.segments.getOrDefault(indicesKey(stop.idx))
      if segs.len == 0: continue
      let (rs, _) = s.segRangeOffset(segs)
      if rs > target:
        return (stop.idx, stop.node, inLeafOf(stop, rs))
    let last = stops[^1]
    let (rs, _) = s.segRangeOffset(
      s.segments.getOrDefault(indicesKey(last.idx)))
    return (last.idx, last.node, inLeafOf(last, rs))
  else:
    for i in countdown(stops.len - 1, 0):
      let stop = stops[i]
      let segs = s.segments.getOrDefault(indicesKey(stop.idx))
      if segs.len == 0: continue
      let (_, re) = s.segRangeOffset(segs)
      if re < target:
        let (rs, _) = s.segRangeOffset(segs)
        return (stop.idx, stop.node, inLeafOf(stop, rs))
    let first = stops[0]
    let (rs, _) = s.segRangeOffset(
      s.segments.getOrDefault(indicesKey(first.idx)))
    return (first.idx, first.node, inLeafOf(first, rs))

proc caretBaseOffset(s: TreeEditorState): int {.gcsafe.} =
  ## Display rune offset of the caret within its leaf's segment
  ## (without any gap adjustment).
  if s.lineStarts.len == 0: return 0
  if s.onTag:
    let stop = s.tagStopAt(s.caretIdx)
    if stop.isSome and stop.get.seg.line >= 0 and
        stop.get.seg.line < s.lineStarts.len:
      return s.lineStarts[stop.get.seg.line] + stop.get.seg.c0 +
        s.caretInNode
  let segs = s.segments.getOrDefault(indicesKey(s.caretIdx))
  if segs.len == 0: return 0
  let (rs, _) = s.segRangeOffset(segs)
  result = rs + s.caretInNode + s.quoteAdj(s.caretIdx, s.caretNode())

proc caretDisplayOffset(s: TreeEditorState): int {.gcsafe.} =
  ## Display rune offset of the caret, including a gap recorded by
  ## a display-range edit whose deletion point fell between leaves.
  result = max(0, s.caretBaseOffset() + s.caretGap)

proc bracketGapAt(s: TreeEditorState; offset: int): bool {.gcsafe.} =
  ## True when offset sits inside an empty bracket pair: just
  ## before a close bracket whose matching open has only whitespace
  ## between (empty (), [] or {}). No leaf stop exists there - an
  ## empty pair has no child in the tree - so the caret rests there
  ## via caretGap, anchored on the leaf before (or after) the pair.
  if offset <= 0: return false
  s.ensureCache()
  let runes = s.displayRunes()
  if offset >= runes.len: return false
  let close = runes[offset]
  if close != Rune(')') and close != Rune(']') and close != Rune('}'):
    return false
  var i = offset - 1
  while i >= 0 and runes[i] in [Rune(' '), Rune('\t'), Rune('\n')]:
    dec i
  if i < 0: return false
  result = (close == Rune(')') and runes[i] == Rune('(')) or
    (close == Rune(']') and runes[i] == Rune('[')) or
    (close == Rune('}') and runes[i] == Rune('{'))
proc bracketGaps(s: TreeEditorState): seq[int] {.gcsafe.} =
  ## All empty-bracket gap positions in the displayed text.
  s.ensureCache()
  let runes = s.displayRunes()
  for i in 0 ..< runes.len:
    var close = Rune(0)
    if runes[i] == Rune('('): close = Rune(')')
    elif runes[i] == Rune('['): close = Rune(']')
    elif runes[i] == Rune('{'): close = Rune('}')
    if close.ord == 0: continue
    var j = i + 1
    while j < runes.len and
        runes[j] in [Rune(' '), Rune('\t'), Rune('\n')]:
      inc j
    if j < runes.len and runes[j] == close:
      result.add j
proc inBracketGap(s: TreeEditorState): bool {.gcsafe.} =
  ## The caret currently rests inside an empty bracket pair.
  s.caretGap != 0 and bracketGapAt(s, s.caretDisplayOffset())

proc inComment(s: TreeEditorState): bool =
  ## True when the caret node sits inside a comment compound.
  var n = s.cursor.rootNode
  if n.isNil: return false
  if n.nodeType == "comment": return true
  for i in s.caretIdx:
    if i < 0 or i >= n.children.len: return false
    n = n.children[i]
    if n.isNil: return false
    if n.nodeType == "comment": return true
  false

proc bracketPairs(s: TreeEditorState): seq[tuple[o, c: int]] {.gcsafe.} =
  ## Matched bracket pairs (display rune offsets of opener and
  ## closer) in the displayed text. String, char and line-comment
  ## spans are skipped so brackets inside them do not pair; the
  ## display always parses (outside a pending line), so pairs are
  ## well-nested. Trial parsing ultimately validates pair edits.
  s.ensureCache()
  let runes = s.displayRunes()
  let hashComment = s.driver.isNil or
    s.driver.name in ["nim", "toml", "nif", "markdown"]
  var stack: seq[tuple[r: Rune, at: int]] = @[]
  var i = 0
  while i < runes.len:
    let r = runes[i]
    if r == Rune('"'):
      if i + 2 < runes.len and runes[i + 1] == Rune('"') and
          runes[i + 2] == Rune('"'):
        i += 3
        while i + 2 < runes.len and not (
            runes[i] == Rune('"') and runes[i + 1] == Rune('"') and
            runes[i + 2] == Rune('"')):
          inc i
        i += 3
      else:
        inc i
        while i < runes.len and runes[i] != Rune('"') and
            runes[i] != Rune('\n'):
          if runes[i] == Rune('\\'):
            inc i
          inc i
        inc i
      continue
    if hashComment and r == Rune('#'):
      while i < runes.len and runes[i] != Rune('\n'):
        inc i
      continue
    if r == Rune('\'') and i + 2 < runes.len and
        runes[i + 2] == Rune('\'') and runes[i + 1] != Rune('\n'):
      i += 3
      continue
    if r in [Rune('('), Rune('['), Rune('{')]:
      stack.add (r, i)
    elif r in [Rune(')'), Rune(']'), Rune('}')]:
      let want = if r == Rune(')'): Rune('(')
        elif r == Rune(']'): Rune('[')
        else: Rune('{')
      if stack.len > 0 and stack[^1].r == want:
        result.add (stack[^1].at, i)
        stack.setLen(stack.len - 1)
    inc i

proc gapToOffset(s: TreeEditorState; base, target: int): int {.gcsafe.} =
  ## Caret gap from `base` toward `target`, extending only over
  ## spaces/tabs: line-edge and vertical landings may sit in
  ## trailing/leading whitespace (so it can be region-selected),
  ## but a gap never crosses punctuation such as a closing quote.
  if bracketGapAt(s, target):
    # Landing inside an empty bracket pair: the gap may cross the
    # opening bracket (and interior whitespace) - it is the only
    # caret position there is inside the pair.
    return target - base
  let runes = s.displayRunes()
  if target > base:
    var i = base
    while i < target and i < runes.len and
        (runes[i].ord == 32 or runes[i].ord == 9):
      inc i
    result = i - base
  elif target < base:
    var i = base
    while i > target and i > 0 and
        (runes[i - 1].ord == 32 or runes[i - 1].ord == 9):
      dec i
    result = i - base

proc caretRenderedPos(s: TreeEditorState): tuple[line, col: int] {.gcsafe.} =
  ## The caret's (line, rune column) in the displayed text.
  result = (0, 0)
  if s.lineStarts.len == 0: return
  let segs = s.segments.getOrDefault(indicesKey(s.caretIdx))
  if segs.len == 0: return
  let target = s.caretDisplayOffset()
  var line = 0
  for i in 0 ..< s.lineStarts.len:
    if s.lineStarts[i] <= target: line = i
    else: break
  result = (line, target - s.lineStarts[line])

# ---------------------------------------------------------------- layout

proc byteColToRuneCol(line: string; byteCol: int): int =
  result = 0
  var b = 0
  for r in line.runes:
    if b >= byteCol: break
    b += r.toUTF8.len
    inc result

proc lineBaseOf(d: Driver): int =
  ## NIF line-info lines are 1-based (nifdecode keeps them as-is) while
  ## simple-driver and hand-written spans are 0-based.
  result = if not d.isNil and d.name in ["nim", "nif"]: 1 else: 0

proc spanSegments(span: Span; lines: seq[string]; lineBase = 0): seq[TreeSeg] =
  let startLine = max(0, span.startLine - lineBase)
  let endLine = max(startLine, span.endLine - lineBase)
  for ln in startLine .. endLine:
    if ln < 0 or ln >= lines.len: continue
    var c0b = if ln == startLine: span.startCol else: 0
    var c1b = if ln == endLine: span.endCol else: lines[ln].len
    if ln != endLine:
      while c1b > 0 and lines[ln][c1b - 1] in {' ', '\t'}: dec c1b
    c1b = clamp(c1b, 0, lines[ln].len)
    if ln != startLine:
      # Hug the text: interior lines start at their first non-space.
      var first = 0
      while first < c1b and lines[ln][first] in {' ', '\t'}: inc first
      c0b = if first < c1b: first else: 0
    c1b = clamp(c1b, 0, lines[ln].len)
    let c0 = byteColToRuneCol(lines[ln], clamp(c0b, 0, lines[ln].len))
    let c1 = max(c0, byteColToRuneCol(lines[ln], c1b))
    result.add TreeSeg(line: ln, c0: c0, c1: c1)

proc lineColOfByte(text: string; pos: int): tuple[line, col: int] =
  result = (0, 0)
  var i = 0
  let stop = clamp(pos, 0, text.len)
  while i < stop:
    if text[i] == '\n':
      inc result.line
      result.col = 0
    else:
      inc result.col
    inc i

proc nodeSpanInDisplay(s: TreeEditorState; node: Node;
                        trail: seq[Node]): Span =
  ## The node's span in the displayed source, normalized to 0-based
  ## lines. Bridge spans carry byte offsets, but they are unreliable
  ## in three ways the splice mapping has to handle:
  ##
  ## - Leaves may be spanless (startByte -1): locate them by their
  ##   rendered text, allocated in document order (spanAllocPos)
  ##   inside the nearest spanned ancestor, widening to the whole
  ##   display when the ancestor range does not contain the text
  ##   (bridge compound spans often end at a child's start).
  ## - Spans may be points (endByte == startByte): when the rendered
  ##   text verifies at the point, expand to its length; for numeric
  ##   leaves whose bridge text is normalized (0xFF stored as 255),
  ##   expand to the displayed literal token at the point.
  ## - Rendered text may not appear verbatim (unit-suffix string
  ##   parts): fall back to the raw leaf text for String/Char.
  ##
  ## All-word needles (identifiers, numbers) must match at word
  ## boundaries, so a spanless one-letter name does not allocate
  ## inside the keyword that precedes it.
  let sp = node.span
  var needle = ""
  try:
    needle = callRender(s.driver, node)
  except CatchableError:
    needle = ""
  if needle.len == 0: needle = node.text
  var ancStart = 0
  var ancEnd = s.displayText.len
  for anc in trail:
    if anc.span.startByte >= 0 and anc.span.endByte > anc.span.startByte:
      ancStart = anc.span.startByte
      ancEnd = anc.span.endByte
  proc findIn(fromPos: int; nd: string; bounded = true): int =
    if nd.len == 0: return -1
    let wordBounded = nd.allIt(it in Letters + Digits + {'_', '$'})
    proc isWordCharAt(pos: int): bool {.gcsafe.} =
      pos >= 0 and pos < s.displayText.len and
        s.displayText[pos] in Letters + Digits + {'_', '$'}
    var pos = clamp(fromPos, 0, s.displayText.len)
    while pos + nd.len <= s.displayText.len:
      let f = s.displayText.find(nd, pos)
      if f < 0: return -1
      if bounded and f + nd.len > ancEnd: return -1
      if wordBounded and (isWordCharAt(f - 1) or
          isWordCharAt(f + nd.len)):
        pos = f + 1
        continue
      return f
    -1
  proc spanOfRange(a, b: int): Span =
    let a = clamp(a, 0, s.displayText.len)
    let b = clamp(b, a, s.displayText.len)
    let (sl, sc) = lineColOfByte(s.displayText, a)
    let (el, ec) = lineColOfByte(s.displayText, b)
    Span(file: s.path, startByte: a, endByte: b, startLine: sl,
      startCol: sc, endLine: el, endCol: ec)
  proc searchNeedle(nd: string): int =
    ## Allocation-ordered search: forward from the allocation cursor
    ## in the ancestor range, then the ancestor start, then widened
    ## to the whole display (allocation cursor, then start).
    let fromAlloc = if node.kind != Compound:
      min(s.spanAllocPos, ancEnd) else: ancStart
    result = findIn(fromAlloc, nd)
    if result < 0: result = findIn(ancStart, nd)
    if result < 0:
      result = findIn(min(s.spanAllocPos, s.displayText.len), nd, false)
    if result < 0: result = findIn(0, nd, false)
  proc trustedSpan(): Span =
    result = sp
    let lb = lineBaseOf(s.driver)
    result.startLine = max(0, sp.startLine - lb)
    result.endLine = max(result.startLine, sp.endLine - lb)
    if s.spliceMode and result.startByte >= 0:
      # Byte offsets are authoritative in splice mode. Bridge line
      # bases vary by node kind (flat section leaves from var/const
      # groups carry 0-based lines while ordinary leaves are
      # 1-based), so derive line/col from the displayed bytes.
      result = spanOfRange(result.startByte, result.endByte)
    if result.startByte >= 0:
      let atStart = if needle.len > 0 and
          result.startByte + needle.len <= s.displayText.len:
        s.displayText[result.startByte ..<
          result.startByte + needle.len] == needle
      else:
        false
      if result.endByte == result.startByte and atStart:
        # Bridge point span: grow it to the text it points at.
        result = spanOfRange(result.startByte,
          result.startByte + needle.len)
      if s.spliceMode and needle.len > 0 and result.startByte >= 0 and
          result.endByte >= 0 and node.kind == Compound and
          result.endByte < result.startByte + needle.len:
        # Closing punctuation the renderer emits but no child span
        # covers (a call's `])` at the end of a proc): extend over
        # the needle's trailing closers when the display continues
        # with exactly those characters at the bridge end. Compounds
        # only, and only while the span under-runs the needle, so a
        # punctuation leaf never swallows its parent's closer.
        var closers = 0
        while closers < needle.len and
            needle[needle.len - 1 - closers] in {')', ']', '}'}:
          inc closers
        for take in countdown(closers, 1):
          if result.endByte + take <= s.displayText.len and
              s.displayText[result.endByte ..< result.endByte + take] ==
                needle[needle.len - take .. ^1]:
            result = spanOfRange(result.startByte,
              result.endByte + take)
            break
      elif node.kind in {Int, UInt, Float} and needle.len > 0 and
          not atStart:
        # Normalized numeric literal: the bridge span may over- or
        # under-run the displayed token; trust the token here.
        var lo = clamp(result.startByte, 0, s.displayText.len)
        var hi = lo
        while lo > 0 and s.displayText[lo - 1] in
            Letters + Digits + {'_', '.', '+', '-'}:
          dec lo
        while hi < s.displayText.len and s.displayText[hi] in
            Letters + Digits + {'_', '.', '+', '-'}:
          inc hi
        if hi > lo:
          result = spanOfRange(lo, hi)
  let spanUsable = sp.startByte >= 0 and sp.endByte >= sp.startByte and
    sp.endLine >= sp.startLine
  if spanUsable:
    let verifies = not s.spliceMode or needle.len == 0 or
      (sp.startByte + needle.len <= s.displayText.len and
       s.displayText[sp.startByte ..< sp.startByte + needle.len] == needle)
    if verifies:
      result = trustedSpan()
      if s.spliceMode and node.kind != Compound:
        s.spanAllocPos = max(s.spanAllocPos, result.endByte)
      return
    var found = searchNeedle(needle)
    var foundLen = needle.len
    if found < 0 and node.kind in {String, Char} and
        node.text.len > 0 and node.text != needle:
      found = searchNeedle(node.text)
      if found >= 0: foundLen = node.text.len
    if found < 0:
      result = trustedSpan()
      if s.spliceMode and node.kind != Compound:
        s.spanAllocPos = max(s.spanAllocPos, result.endByte)
      return
    if s.spliceMode and node.kind != Compound:
      s.spanAllocPos = found + foundLen
    result = spanOfRange(found, found + foundLen)
    return
  var found = searchNeedle(needle)
  var foundLen = needle.len
  if found < 0 and node.kind in {String, Char} and
      node.text.len > 0 and node.text != needle:
    found = searchNeedle(node.text)
    if found >= 0: foundLen = node.text.len
  if found < 0 and node.kind in {Int, UInt, Float}:
    # The bridge stores a normalized value (2501000000) that does
    # not appear in the display (2_501_000_000): take the numeric
    # token at or after the allocation cursor instead.
    var i = clamp(s.spanAllocPos, 0, s.displayText.len)
    while i < s.displayText.len:
      if s.displayText[i] in Digits and
          (i == 0 or s.displayText[i - 1] notin
            Letters + Digits + {'_', '.', '+', '-'}):
        var j = i
        while j < s.displayText.len and s.displayText[j] in
            Letters + Digits + {'_', '.', '+', '-'}:
          inc j
        found = i
        foundLen = j - i
        break
      inc i
  if found >= 0 and s.spliceMode and node.kind != Compound:
    s.spanAllocPos = found + foundLen
  let pos = if found >= 0: found else: ancStart
  let endPos = if found >= 0: found + foundLen else: ancStart
  result = spanOfRange(pos, endPos)

proc walkLiveSpans(n: Node; idx: seq[int]; trail: seq[Node];
                   s: TreeEditorState) =
  s.segments[indicesKey(idx)] =
    spanSegments(s.nodeSpanInDisplay(n, trail), s.lines)
  for i, c in n.children:
    walkLiveSpans(c, idx & i, trail & n, s)

proc walkSpanFor(s: TreeEditorState; n: Node; idx: seq[int];
                 trail: seq[Node]; target: seq[int];
                 foundSpan: var Span; have: var bool) =
  if have: return
  let sp = s.nodeSpanInDisplay(n, trail)
  if idx == target:
    foundSpan = sp
    have = true
    return
  for i, c in n.children:
    walkSpanFor(s, c, idx & i, trail & n, target, foundSpan, have)
    if have: return

proc spanForIndices(s: TreeEditorState; target: seq[int]): Span =
  ## The display span of the node at `target`, allocating spanless
  ## leaves in document order from the start of the tree (so repeated
  ## tokens map to their successive occurrences, unlike a one-off
  ## search from wherever the last cache walk left the allocation
  ## cursor). Used before splicing an edit at a known node.
  let savedAlloc = s.spanAllocPos
  s.spanAllocPos = 0
  var have = false
  walkSpanFor(s, s.cursor.rootNode, @[], @[], target, result, have)
  s.spanAllocPos = savedAlloc

proc findLeafSpanWalk(s: TreeEditorState; n: Node; idx: seq[int];
                      trail: seq[Node]; startByte: int; kind: NodeKind;
                      foundIdx: var seq[int]; have: var bool) =
  if have: return
  let sp = s.nodeSpanInDisplay(n, trail)
  if n.kind == kind and n.kind != Compound and
      sp.startByte == startByte:
    foundIdx = idx
    have = true
    return
  for i, c in n.children:
    findLeafSpanWalk(s, c, idx & i, trail & n, startByte, kind,
      foundIdx, have)
    if have: return

proc findLeafBySpanStart(s: TreeEditorState; startByte: int;
                         kind: NodeKind): seq[int] =
  ## Index path of the leaf of `kind` whose display span starts at
  ## `startByte` in the current tree/display, or @[] when none. Used
  ## to keep the caret on the edited leaf after a splice+reparse
  ## that restructured the tree (typing "m" into the operator `div`
  ## yields "mdiv", which reparses as a cmd call, moving the leaf).
  let savedAlloc = s.spanAllocPos
  s.spanAllocPos = 0
  var have = false
  findLeafSpanWalk(s, s.cursor.rootNode, @[], @[], startByte, kind,
    result, have)
  s.spanAllocPos = savedAlloc
  if not have: result = @[]

proc firstIdentWord(s: string): string =
  var i = 0
  while i < s.len and s[i] in {' ', '\t', '\n', '\r'}: inc i
  let start = i
  if i >= s.len or s[i] notin Letters + {'_'}: return ""
  while i < s.len and s[i] in Letters + Digits + {'_'}: inc i
  result = s[start ..< i]

proc keywordSeg(s: TreeEditorState; n: Node;
                trail: seq[Node]): Option[TreeSeg] =
  ## The segment of a keyword-headed compound's source keyword (e.g.
  ## "let", "return"), used to trim @keyword captures to the keyword
  ## token. The word at the span start must equal the node type, or the
  ## rendered form's first word (bridge tag ret renders as "return");
  ## otherwise there is no segment and the capture is dropped.
  let sp = if s.spliceMode: s.nodeSpanInDisplay(n, trail) else: n.span
  let base = if s.spliceMode: 0 else: lineBaseOf(s.driver)
  for seg in spanSegments(sp, s.lines, base):
    if seg.c1 <= seg.c0 or seg.line < 0 or seg.line >= s.lineRunes.len:
      continue
    let segRunes = s.lineRunes[seg.line][seg.c0 ..< seg.c1]
    let segText = segRunes.mapIt($it).join("")
    var i = 0
    while i < segText.len and segText[i] in {' ', '\t'}: inc i
    let startByte = i
    if i >= segText.len or segText[i] notin Letters + {'_'}:
      return none(TreeSeg)
    while i < segText.len and segText[i] in Letters + Digits + {'_'}: inc i
    let word = segText[startByte ..< i]
    var ok = word == n.nodeType
    if not ok:
      var rendered = ""
      try:
        rendered = callRender(s.driver, n)
      except CatchableError:
        rendered = ""
      ok = word == firstIdentWord(rendered)
    if not ok: return none(TreeSeg)
    let c0 = seg.c0 + segText[0 ..< startByte].runeLen
    return some(TreeSeg(line: seg.line, c0: c0, c1: c0 + word.len))
  none(TreeSeg)

proc collectRuns(n: Node; s: TreeEditorState; lines: seq[string];
                 trail: seq[Node]) =
  var cap = s.queryCaps.getOrDefault(cast[int](cast[pointer](n)))
  if cap.len == 0 and n.kind != Compound and
      not s.driver.captureOf.isNil:
    # captureOf is the per-node fallback for leaves only; compound
    # captures come from the driver's highlight query.
    try:
      cap = callCapture(s.driver, n)
    except CatchableError:
      cap = ""
  proc addSegs(sp: Span; base: int) =
    if cap.len == 0: return  # plain spans are painted as gaps; emitting
      # empty runs would let uncolored leaves paint over colored compounds
    for seg in spanSegments(sp, lines, base):
      if seg.c1 > seg.c0 and seg.line >= 0 and seg.line < s.runsByLine.len:
        s.runsByLine[seg.line].add TreeRun(c0: seg.c0, c1: seg.c1, capture: cap)
  if n.kind == Compound:
    if cap == "@keyword":
      let seg = s.keywordSeg(n, trail)
      if seg.isSome and seg.get.line >= 0 and
          seg.get.line < s.runsByLine.len:
        s.runsByLine[seg.get.line].add TreeRun(c0: seg.get.c0,
          c1: seg.get.c1, capture: cap)
    elif cap.len > 0:
      let sp = if s.spliceMode: s.nodeSpanInDisplay(n, trail) else: n.span
      addSegs(sp, if s.spliceMode: 0 else: lineBaseOf(s.driver))
  else:
    let sp = if s.spliceMode: s.nodeSpanInDisplay(n, trail) else: n.span
    addSegs(sp, if s.spliceMode: 0 else: lineBaseOf(s.driver))
  for c in n.children:
    collectRuns(c, s, lines, trail & n)

proc walkTags(s: TreeEditorState; n: Node; idx: seq[int];
                trail: seq[Node]) =
  ## Collects keyword tag stops: compounds whose rendered first word
  ## is their keyword (keywordSeg) and which the driver claims via
  ## tagWordOf — or, for drivers without tagWordOf, whose first word
  ## is the node type itself. The agreement check keeps wrapper nodes
  ## (stmts spans starting at a child keyword) out.
  if n.kind == Compound:
    let seg = s.keywordSeg(n, trail)
    if seg.isSome:
      let sg = seg.get
      if sg.line >= 0 and sg.line < s.lineRunes.len and sg.c1 > sg.c0:
        let word = s.lineRunes[sg.line][sg.c0 ..< sg.c1].mapIt($it).join("")
        var incl = false
        if callTagWordKnown(s.driver):
          var dw = ""
          try:
            dw = callTagWord(s.driver, n)
          except CatchableError:
            dw = ""
          incl = dw.len > 0 and dw == word
        else:
          incl = word == n.nodeType
        if incl:
          s.tagStops.add (idx, sg, word)
  for i, c in n.children:
    walkTags(s, c, idx & i, trail & n)

proc ensureCache(s: TreeEditorState) {.gcsafe.} =
  ## Builds displayed lines, node segments and color runs from the
  ## displayed source and the live tree's spans. While a pending line
  ## is open, spans below it are stale by the inserted line; the pill
  ## is drawn on the pending line itself then, so stale segments stay
  ## hidden until materialization rebuilds them.
  if s.builtVersion == s.version and s.lines.len > 0: return
  s.segments = initTable[string, seq[TreeSeg]]()
  s.text = s.displayText
  s.lines = if s.text.len > 0: s.text.splitLines() else: @[""]
  if s.lines.len == 0: s.lines = @[""]
  s.lineRunes = s.lines.mapIt(it.toRunes())
  s.runsByLine = newSeq[seq[TreeRun]](s.lines.len)
  s.reparsed = s.cursor.rootNode
  s.broken = false
  s.queryCaps = initTable[int, string]()
  if not s.highlightQLoaded:
    s.highlightQLoaded = true
    if not s.driver.isNil and s.driver.highlightQuery.len > 0:
      try:
        s.highlightQ = callLoadQuery(s.driver.highlightQuery)
        s.highlightQOk = true
      except CatchableError:
        s.highlightQOk = false
  if s.highlightQOk:
    for m in callDedupe(callRunQuery(s.highlightQ, s.cursor.rootNode)):
      s.queryCaps[cast[int](cast[pointer](m.node))] = m.name
  s.spanAllocPos = 0
  walkLiveSpans(s.cursor.rootNode, @[], @[], s)
  s.spanAllocPos = 0
  s.tagStops = @[]
  walkTags(s, s.cursor.rootNode, @[], @[])
  s.spanAllocPos = 0
  collectRuns(s.cursor.rootNode, s, s.lines, @[])
  block:
    # The caret stop vanished on reparse or became invisible (e.g.
    # an empty clone that does not round-trip); fall back to the
    # first visible stop under the nearest ancestor that has one.
    let vis = s.visibleStopsIn()
    var caretVisible = s.onTag and s.tagStopAt(s.caretIdx).isSome
    for st in vis:
      if st.idx == s.caretIdx: caretVisible = true; break
    if not caretVisible:
      var placed = false
      for plen in countdown(s.caretIdx.len, 0):
        let prefix = s.caretIdx[0 ..< plen]
        for st in vis:
          if st.idx.len >= plen and
              (plen == 0 or st.idx[0 ..< plen] == prefix):
            s.caretIdx = st.idx
            placed = true
            break
        if placed: break
      if not placed and vis.len > 0:
        s.caretIdx = vis[0].idx
        placed = true
      if not placed:
        s.caretIdx = firstLeafStopOf(s.cursor.rootNode, @[])
      s.caretInNode = 0
      s.caretGap = 0
  s.lineStarts = @[]
  s.lineByteStarts = @[]
  var acc = 0
  var accB = 0
  for ln in s.lines:
    s.lineStarts.add acc
    s.lineByteStarts.add accB
    acc += ln.runeLen + 1
    accB += ln.len + 1
  for lineRuns in s.runsByLine.mitems:
    # Wider runs first at the same start so narrower (more specific)
    # captures paint over them in the draw loop's overlap handling.
    lineRuns.sort(proc(a, b: TreeRun): int =
      if a.c0 != b.c0: cmp(a.c0, b.c0) else: cmp(b.c1, a.c1))
  s.builtVersion = s.version

proc highlightRuns*(s: TreeEditorState): seq[seq[TreeRun]] {.gcsafe.} =
  ## The current per-line highlight runs (rune columns + capture name),
  ## rebuilding the layout cache first when stale.
  if s.isNil: return @[]
  s.ensureCache()
  result = s.runsByLine

# ------------------------------------------------------------------- pill

proc vecLen(v: Vec2): float32 =
  sqrt(v.x * v.x + v.y * v.y)

type
  RectF = tuple[x0, y0, x1, y1: float32]

proc outlineFromRects(rects: seq[RectF]): seq[Vec2]

proc morphPillRects(fromR, toR: seq[Rect]; t: float32): seq[Rect] =
  ## Interpolate per-line pill rects (outline space, unpadded) from
  ## one node's extents to another's, matched by line order from the
  ## top. Lines that appear grow from a point at their left edge;
  ## lines that vanish collapse to a point in place.
  let e = clamp(t, 0'f32, 1'f32)
  let n = max(fromR.len, toR.len)
  for i in 0 ..< n:
    var f: Rect
    var tt: Rect
    if i < toR.len:
      tt = toR[i]
    else:
      tt = rect(fromR[i].x, fromR[i].y + fromR[i].h / 2, 0, 0)
    if i < fromR.len:
      f = fromR[i]
    else:
      f = rect(tt.x, tt.y + tt.h / 2, 0, 0)
    let r = lerp(f, tt, e)
    if r.h > 0.4'f32 or r.w > 0.4'f32:
      result.add r

proc pillOutline*(segs: openArray[PillSeg]; lineHeight: float32;
                  padX = pillPadX; padY = pillPadY): seq[Vec2] =
  ## Closed outline (clockwise) around the union of the given per-line
  ## segments, smoothed like a rubber band snapped around them: every
  ## corner, convex or concave, is rounded with a quadratic cut no
  ## longer than 0.4 of either adjoining edge, so cuts on a shared edge
  ## can never meet or cross and the loop can never cross itself.
  ## Input is normalized first (sorted by line, same-line segments
  ## merged, zero-width interior segments dropped so blank lines bridge
  ## straight across instead of pinching the band into a tab at the
  ## margin), gaps between lines are bridged with a corridor rect, and
  ## the outline is the traced boundary of the union of all rects on
  ## their coordinate grid — simple by construction for any input.
  ## A single line yields a pill (stadium) shape. Coordinates are
  ## widget-local with the first input line's top at y = -padY.
  if segs.len == 0: return @[]
  var baseLine = segs[0].line
  for seg in segs: baseLine = min(baseLine, seg.line)
  var norm: seq[PillSeg] = @[]
  for seg in segs:
    norm.add PillSeg(line: seg.line, x0: min(seg.x0, seg.x1),
      x1: max(seg.x0, seg.x1))
  norm.sort(proc(a, b: PillSeg): int =
    if a.line != b.line: cmp(a.line, b.line) else: cmp(a.x0, b.x0))
  var merged: seq[PillSeg] = @[]
  for seg in norm:
    if merged.len > 0 and merged[^1].line == seg.line:
      merged[^1].x0 = min(merged[^1].x0, seg.x0)
      merged[^1].x1 = max(merged[^1].x1, seg.x1)
    else:
      merged.add seg
  if merged.len > 1:
    var kept: seq[PillSeg] = @[]
    for seg in merged:
      if seg.x1 - seg.x0 > 0.01'f32: kept.add seg
    if kept.len > 0: merged = kept
  var rects: seq[RectF] = @[]
  for seg in merged:
    let y0 = (seg.line - baseLine).float32 * lineHeight - padY
    rects.add (seg.x0 - padX, y0, seg.x1 + padX,
      y0 + lineHeight + 2 * padY)
  return outlineFromRects(rects)

proc outlineFromRects(rects: seq[RectF]): seq[Vec2] =
  ## Traced, smoothed union outline of padded rects (the second
  ## half of `pillOutline`, split out so animated pill rects can
  ## morph between nodes and be re-outlined directly).
  # Bridge consecutive rects that do not overlap with positive area
  # (a dropped blank line leaves a y gap; disjoint x ranges on
  # neighbouring lines leave no shared column), so the union is one
  # connected blob with a single boundary loop.
  var allRects = rects
  for i in 0 ..< rects.len - 1:
    let a = rects[i]
    let b = rects[i + 1]
    if b.y0 > a.y1:
      var bx0 = max(a.x0, b.x0)
      var bx1 = min(a.x1, b.x1)
      if bx1 <= bx0:
        bx0 = min(a.x0, b.x0)
        bx1 = max(a.x1, b.x1)
      allRects.add (bx0, a.y1, bx1, b.y0)
    elif b.x0 > a.x1 or a.x0 > b.x1:
      let by0 = max(a.y0, b.y0)
      let by1 = min(a.y1, b.y1)
      if by1 > by0:
        allRects.add (min(a.x0, b.x0), by0, max(a.x1, b.x1), by1)
  # Mark the elementary cells of the rects' coordinate grid.
  var xs: seq[float32] = @[]
  var ys: seq[float32] = @[]
  for r in allRects:
    xs.add r.x0; xs.add r.x1; ys.add r.y0; ys.add r.y1
  xs.sort(); ys.sort()
  proc dedup(vals: seq[float32]): seq[float32] =
    for v in vals:
      if result.len == 0 or v != result[^1]: result.add v
  xs = dedup(xs); ys = dedup(ys)
  if xs.len < 2 or ys.len < 2: return @[]
  proc idxOf(vals: seq[float32]; v: float32): int =
    result = -1
    for i, x in vals:
      if x == v: return i
  let nx = xs.len - 1
  let ny = ys.len - 1
  var filled = newSeq[bool](nx * ny)
  for r in allRects:
    let xi0 = idxOf(xs, r.x0); let xi1 = idxOf(xs, r.x1)
    let yi0 = idxOf(ys, r.y0); let yi1 = idxOf(ys, r.y1)
    if xi0 < 0 or xi1 < 0 or yi0 < 0 or yi1 < 0: continue
    for yi in yi0 ..< yi1:
      for xi in xi0 ..< xi1:
        filled[yi * nx + xi] = true
  # Directed boundary edges, filled cell on the interior side
  # (clockwise in y-down coordinates: top edge east, right south...).
  type Edge = tuple[a, b: Vec2]
  var edges: seq[Edge] = @[]
  for yi in 0 ..< ny:
    for xi in 0 ..< nx:
      if not filled[yi * nx + xi]: continue
      let x0 = xs[xi]; let x1 = xs[xi + 1]
      let y0 = ys[yi]; let y1 = ys[yi + 1]
      if yi == 0 or not filled[(yi - 1) * nx + xi]:
        edges.add Edge((vec2(x0, y0), vec2(x1, y0)))
      if xi == nx - 1 or not filled[yi * nx + xi + 1]:
        edges.add Edge((vec2(x1, y0), vec2(x1, y1)))
      if yi == ny - 1 or not filled[(yi + 1) * nx + xi]:
        edges.add Edge((vec2(x1, y1), vec2(x0, y1)))
      if xi == 0 or not filled[yi * nx + xi - 1]:
        edges.add Edge((vec2(x0, y1), vec2(x0, y0)))
  if edges.len < 4: return @[]
  # Trace the loop. At a vertex where the union touches itself the
  # outgoing edge is chosen by turn preference (right, straight,
  # left, back) so the walk stays on one component.
  var used = newSeq[bool](edges.len)
  var loopPts: seq[Vec2] = @[edges[0].a]
  used[0] = true
  var inDir = edges[0].b - edges[0].a
  var current = edges[0].b
  while current != loopPts[0]:
    loopPts.add current
    var best = -1
    var bestRank = 4
    for i, e in edges:
      if used[i] or e.a != current: continue
      let d = e.b - e.a
      let cross = inDir.x * d.y - inDir.y * d.x
      let dot = inDir.x * d.x + inDir.y * d.y
      let rank = if cross > 0: 0 elif dot > 0: 1 elif cross < 0: 2 else: 3
      if rank < bestRank:
        bestRank = rank; best = i
    if best < 0: break
    used[best] = true
    inDir = edges[best].b - edges[best].a
    current = edges[best].b
  if loopPts.len < 4: return @[]
  # Keep only direction-change vertices (drop collinear runs).
  var pts: seq[Vec2] = @[]
  for i in 0 ..< loopPts.len:
    let prev = loopPts[(i - 1 + loopPts.len) mod loopPts.len]
    let cur = loopPts[i]
    let nxt = loopPts[(i + 1) mod loopPts.len]
    let cross = (cur.x - prev.x) * (nxt.y - cur.y) -
      (cur.y - prev.y) * (nxt.x - cur.x)
    if abs(cross) > 0.000001'f32:
      pts.add cur
  if pts.len < 3: return pts
  let radius = if rects.len == 1:
    min((rects[0].y1 - rects[0].y0) / 2, (rects[0].x1 - rects[0].x0) / 2)
  else:
    7'f32
  if radius <= 0: return pts
  # A single rect is a pill whose ends may round fully (cuts may meet
  # at an edge midpoint; duplicates are dropped below). Multi-line
  # corners cut at most 0.4 of an edge so two cuts sharing an edge
  # always leave a straight remainder between them.
  let cutFrac = if rects.len == 1: 0.5'f32 else: 0.4'f32
  result = @[]
  for i in 0 ..< pts.len:
    let v = pts[i]
    let prev = pts[(i - 1 + pts.len) mod pts.len]
    let nxt = pts[(i + 1) mod pts.len]
    let inV = v - prev
    let outV = nxt - v
    let lenIn = vecLen(inV)
    let lenOut = vecLen(outV)
    if lenIn < 0.01'f32 or lenOut < 0.01'f32:
      result.add v
      continue
    let a = inV / lenIn
    let b = outV / lenOut
    let cut = min(radius, min(lenIn, lenOut) * cutFrac)
    if cut <= 0.01'f32:
      result.add v
      continue
    let p1 = v - a * cut
    let p2 = v + b * cut
    result.add p1
    for t in [0.25'f32, 0.5'f32, 0.75'f32]:
      let q = p1 * ((1 - t) * (1 - t)) + v * (2 * (1 - t) * t) + p2 * (t * t)
      result.add q
    result.add p2
  var deduped: seq[Vec2] = @[]
  for pt in result:
    if deduped.len == 0 or vecLen(pt - deduped[^1]) > 0.01'f32:
      deduped.add pt
  if deduped.len > 1 and vecLen(deduped[0] - deduped[^1]) <= 0.01'f32:
    deduped.setLen(deduped.len - 1)
  result = deduped

# --------------------------------------------------------------- nav/edit

type
  SpliceKind = enum
    skNone, skLeafText, skDelete, skDuplicate, skSwapNext, skSwapPrev,
    skInsertAfter, skInsertBefore, skTagText

proc spliceSpanText(text: string; sp: Span; replacement: string): string =
  let a = clamp(sp.startByte, 0, text.len)
  let b = clamp(sp.endByte, a, text.len)
  result = text[0 ..< a] & replacement & text[b ..< text.len]

proc lineStartByteOf(text: string; pos: int): int =
  result = clamp(pos, 0, text.len)
  while result > 0 and text[result - 1] != '\n': dec result

proc lineEndByteOf(text: string; pos: int): int =
  result = clamp(pos, 0, text.len)
  while result < text.len and text[result] != '\n': inc result

proc indentAtByte(text: string; pos: int): string =
  let ls = lineStartByteOf(text, pos)
  var i = ls
  while i < pos and i < text.len and text[i] in {' ', '\t'}:
    result.add text[i]
    inc i

proc indentBlock(text: string; indent: string): string =
  if indent.len == 0: return text
  text.splitLines().mapIt(indent & it).join("\n")

proc removeSpanText(text: string; sp: Span): string =
  var a = clamp(sp.startByte, 0, text.len)
  var b = clamp(sp.endByte, a, text.len)
  let ls = lineStartByteOf(text, a)
  var wsBefore = true
  for i in ls ..< a:
    if text[i] notin {' ', '\t'}: wsBefore = false
  if wsBefore: a = ls
  let le = lineEndByteOf(text, b)
  var wsAfter = true
  for i in b ..< le:
    if text[i] notin {' ', '\t', '\r'}: wsAfter = false
  if wsAfter:
    b = if le < text.len: le + 1 else: le
  result = text[0 ..< a] & text[b ..< text.len]

proc swapSpanTexts(text: string; x, y: Span): string =
  let a = if x.startByte <= y.startByte: x else: y
  let b = if x.startByte <= y.startByte: y else: x
  result = text[0 ..< a.startByte] & text[b.startByte ..< b.endByte] &
    text[a.endByte ..< b.startByte] & text[a.startByte ..< a.endByte] &
    text[b.endByte ..< text.len]

proc sanitizeMsg(msg: string): string =
  ## A rejection message safe for single-line status displays:
  ## control characters are escaped (a newline in attempted leaf
  ## text otherwise renders as a missing-glyph box).
  result = ""
  for c in msg:
    case c
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    else:
      if ord(c) < 32: result.add '?'
      else: result.add c

proc renderForSplice(s: TreeEditorState; node: Node): string =
  ## Renders a node for splicing into the displayed source. Comment
  ## text (recovered by the nim driver) is spliced verbatim: the nim
  ## renderer emits a bare "#" for comment nodes, and quoting a
  ## String leaf would wrap comment text in quotes.
  if node.nodeType == "comment":
    for c in node.children:
      if c.kind != Compound: return c.text
    if node.text.len > 0: return node.text
  if node.kind != Compound and not s.cursor.parentNode.isNil and
      s.cursor.parentNode.nodeType == "comment":
    return node.text
  if node.kind != Compound and not s.cursor.parentNode.isNil and
      s.cursor.parentNode.nodeType == "suf":
    # Unit-suffix parts (the "26" and "'px" of 26'px): the raw leaf
    # text is the source fragment; rendering a String leaf alone
    # would wrap it in quotes.
    return node.text
  result = callRender(s.driver, node)

proc isWholeLineSpan(text: string; sp: Span): bool =
  ## True when only whitespace shares the span's first/last lines
  ## (a statement-level node). Line-splice operations (duplicate,
  ## insert before/after) are only meaningful for such nodes;
  ## applying them to a sub-line expression would mangle the text
  ## into a spurious extra statement, so they are rejected instead.
  if sp.startByte < 0 or sp.endByte < sp.startByte: return false
  let ls = lineStartByteOf(text, sp.startByte)
  for i in ls ..< clamp(sp.startByte, 0, text.len):
    if text[i] notin {' ', '\t'}: return false
  let le = lineEndByteOf(text, sp.endByte)
  for i in clamp(sp.endByte, 0, text.len) ..< le:
    if text[i] notin {' ', '\t', '\r'}: return false
  result = true

proc structuralEdit(s: TreeEditorState; frame: int;
                    op: proc(c: Cursor) {.closure.};
                    kind: SpliceKind = skNone;
                    tagText: string = ""):
    tuple[ok: bool, msg: string] =
  ## Applies a cursor edit. In splice mode the change is then spliced
  ## into the displayed source at span offsets and the result reparsed;
  ## any failure rolls tree and text back, so invalid syntax can never
  ## be shown. Other drivers just take the cursor's atomic edit.
  if not s.spliceMode or kind == skNone:
    try:
      op(s.cursor)
      inc s.version
      s.message = ""
      result = (true, "")
    except EditorError as e:
      s.rejectFrame = frame
      s.message = sanitizeMsg(
        if e.errors.len > 0: e.errors[0].message else: e.msg)
      result = (false, s.message)
    return
  let oldDisplay = s.displayText
  let oldIndices = s.cursorIndices()
  let oldTree = deepCopy(s.cursor.rootNode)
  let nodeSpan = s.spanForIndices(oldIndices)
  var tagSpan: Span
  if kind == skTagText:
    s.ensureCache()
    let stop = s.tagStopAt(oldIndices)
    if stop.isSome:
      let sg = stop.get.seg
      let ba = s.lineByteStarts[sg.line] +
        runeColByteLen(s.lineRunes[sg.line], sg.c0)
      let bb = s.lineByteStarts[sg.line] +
        runeColByteLen(s.lineRunes[sg.line], sg.c1)
      tagSpan = Span(startByte: ba, endByte: bb)
  when defined(treeDebugSpan):
    echo "EDITSPAN kind=", kind, " span=", nodeSpan.startByte, "..",
      nodeSpan.endByte, " idx=", oldIndices
  var sibSpan: Span
  var hasSib = false
  if kind in {skSwapNext, skSwapPrev} and oldIndices.len > 0:
    let sibIdx = oldIndices[^1] +
      (if kind == skSwapNext: 1 else: -1)
    let parentIdx = oldIndices[0 ..< oldIndices.len - 1]
    let parent = nodeAtIndices(s.cursor.rootNode, parentIdx)
    if not parent.isNil and sibIdx >= 0 and
        sibIdx < parent.children.len:
      sibSpan = s.spanForIndices(parentIdx & sibIdx)
      hasSib = true
  template rollback(msg: string): untyped =
    block:
      s.displayText = oldDisplay
      s.cursor.root = oldTree
      s.cursor.path = @[oldTree]
      var ridx = oldIndices
      var rok = s.cursor.gotoIndices(ridx)
      while not rok and ridx.len > 0:
        ridx.setLen(ridx.len - 1)
        rok = s.cursor.gotoIndices(ridx)
      s.rejectFrame = frame
      s.message = sanitizeMsg(msg)
      (false, msg)
  try:
    op(s.cursor)
  except EditorError as e:
    let msg = if e.errors.len > 0: e.errors[0].message else: e.msg
    s.rejectFrame = frame
    s.message = sanitizeMsg(msg)
    return (false, msg)
  let newIndices = s.cursorIndices()
  let editedKind = s.cursor.current.kind
  var newDisplay = oldDisplay
  try:
    case kind
    of skLeafText:
      let rendered = s.renderForSplice(s.cursor.current)
      newDisplay = spliceSpanText(oldDisplay, nodeSpan, rendered)
    of skDelete:
      newDisplay = removeSpanText(oldDisplay, nodeSpan)
    of skDuplicate:
      if not isWholeLineSpan(oldDisplay, nodeSpan):
        return rollback("duplicating applies to whole-line nodes only")
      let rendered = s.renderForSplice(s.cursor.current)
      let indent = indentAtByte(oldDisplay, nodeSpan.startByte)
      let at = lineEndByteOf(oldDisplay, nodeSpan.endByte)
      newDisplay = oldDisplay[0 ..< at] & "\n" &
        indentBlock(rendered, indent) & oldDisplay[at ..< oldDisplay.len]
    of skSwapNext, skSwapPrev:
      if not hasSib:
        return rollback("no sibling to swap with")
      newDisplay = swapSpanTexts(oldDisplay, nodeSpan, sibSpan)
    of skInsertAfter:
      if not isWholeLineSpan(oldDisplay, nodeSpan):
        return rollback("inserting after applies to whole-line nodes only")
      let rendered = s.renderForSplice(s.cursor.current)
      let indent = indentAtByte(oldDisplay, nodeSpan.startByte)
      let at = lineEndByteOf(oldDisplay, nodeSpan.endByte)
      newDisplay = oldDisplay[0 ..< at] & "\n" &
        indentBlock(rendered, indent) & oldDisplay[at ..< oldDisplay.len]
    of skTagText:
      newDisplay = spliceSpanText(oldDisplay, tagSpan, tagText)
    of skInsertBefore:
      if not isWholeLineSpan(oldDisplay, nodeSpan):
        return rollback("inserting before applies to whole-line nodes only")
      let rendered = s.renderForSplice(s.cursor.current)
      let indent = indentAtByte(oldDisplay, nodeSpan.startByte)
      let ls = lineStartByteOf(oldDisplay, nodeSpan.startByte)
      newDisplay = oldDisplay[0 ..< ls] &
        indentBlock(rendered, indent) & "\n" & oldDisplay[ls ..< oldDisplay.len]
    of skNone:
      discard
  except CatchableError as e:
    return rollback("edit could not be applied cleanly: " & e.msg)
  var res: ParseResult
  var parsedOk = false
  try:
    res = callParse(s.driver, ParseInput(path: s.path, source: newDisplay,
      stage: Parse, limits: s.limits))
    parsedOk = not res.tree.isNil and not res.hasErrors
  except CatchableError:
    parsedOk = false
  if not parsedOk and s.driver.name != "nim":
    # Span splices cannot regenerate punctuation (e.g. JSON commas):
    # fall back to the driver's whole-tree rendering as the display.
    try:
      let renderedAll = callRender(s.driver, s.cursor.rootNode)
      if renderedAll.len > 0 and renderedAll != newDisplay:
        res = callParse(s.driver, ParseInput(path: s.path,
          source: renderedAll, stage: Parse, limits: s.limits))
        if not res.tree.isNil and not res.hasErrors:
          newDisplay = renderedAll
          parsedOk = true
    except CatchableError:
      discard
  if not parsedOk:
    return rollback("edit rejected: result does not parse")
  s.cursor.root = res.tree
  s.cursor.path = @[res.tree]
  s.displayText = newDisplay
  var idx = newIndices
  if kind == skLeafText:
    let remapped = s.findLeafBySpanStart(nodeSpan.startByte, editedKind)
    if remapped.len > 0:
      idx = remapped
      s.caretIdx = remapped
  var okGo = s.cursor.gotoIndices(idx)
  while not okGo and idx.len > 0:
    idx.setLen(idx.len - 1)
    okGo = s.cursor.gotoIndices(idx)
  let errs = s.cursor.validationErrors()
  if errs.len > 0:
    return rollback(errs[0].message)
  inc s.version
  s.message = ""
  result = (true, "")

proc runeStringOf(chars: openArray[Rune]): string =
  for ch in chars: result.add ch

proc isWordRune(r: Rune): bool {.gcsafe.} =
  ## Emacs word constituents for display words: identifier chars.
  let o = r.ord
  result = (o >= ord('a') and o <= ord('z')) or
    (o >= ord('A') and o <= ord('Z')) or
    (o >= ord('0') and o <= ord('9')) or
    r == Rune('_') or r == Rune('$') or o >= 128

proc wordEdgeAt(chars: seq[Rune]; at, direction: int): int =
  ## Emacs word edge in a rune sequence: skip non-word runes, then
  ## word runes (forward lands at a word's end, backward at its start).
  result = at
  if direction < 0:
    while result > 0 and not isWordRune(chars[result - 1]): dec result
    while result > 0 and isWordRune(chars[result - 1]): dec result
  else:
    while result < chars.len and not isWordRune(chars[result]): inc result
    while result < chars.len and isWordRune(chars[result]): inc result

proc displayRunes(s: TreeEditorState): seq[Rune] {.gcsafe.} =
  ## The displayed text as runes (line breaks as one rune each), the
  ## coordinate space caretDisplayOffset and lineStarts use.
  result = @[]
  for i, ln in s.lineRunes:
    if i > 0: result.add Rune('\n')
    result &= ln

proc wordEdgeDisplay(s: TreeEditorState; at, direction: int): int {.gcsafe.} =
  wordEdgeAt(s.displayRunes(), at, direction)

proc applyLeafRunes(s: TreeEditorState; newRunes: seq[Rune]; newCaret: int;
                    frame: int): string =
  ## Replaces the caret leaf's text through the validated cursor edit.
  discard s.cursor.gotoIndices(s.caretIdx)
  let r = s.structuralEdit(frame,
    proc(c: Cursor) = c.replaceText(runeStringOf(newRunes)), skLeafText)
  if r.ok:
    s.caretInNode = clamp(newCaret, 0, newRunes.len)
    s.goalCol = -1
    s.markActive = false
    s.mouseAnchor = false
    s.recordHistory(groupable = true)
    result = ""
  else:
    result = r.msg

proc caretLeafRunes(s: TreeEditorState): seq[Rune] =
  ## The caret leaf's editable runes. For numeric leaves the bridge
  ## stores a normalized value (0xFF as Int "255", 1e10 as Float
  ## "10000000000.0") while caret offsets are display-based, so the
  ## displayed literal token is the editable text whenever it
  ## differs from the stored text and is itself a valid literal.
  let n = s.caretNode()
  if n.isNil: return @[]
  if n.kind in {Int, UInt, Float}:
    s.ensureCache()
    let segs = s.segments.getOrDefault(indicesKey(s.caretIdx))
    if segs.len > 0 and s.lineStarts.len > 0:
      let (rs, re) = s.segRangeOffset(segs)
      let all = s.displayRunes()
      if rs >= 0 and re > rs and re <= all.len:
        let disp = all[rs ..< re]
        let dispText = runeStringOf(disp)
        if dispText.len > 0 and dispText != n.text:
          var plausible = true
          var hasDigit = false
          for c in dispText:
            if c in Digits: hasDigit = true
            if c notin Letters + Digits + {'_', '.', '+', '-'}:
              plausible = false
              break
          if plausible and hasDigit:
            return disp
  result = n.text.toRunes()

proc insertAtCaret(s: TreeEditorState; text: string; frame: int): string =
  if s.selActive:
    s.syncCaretTo(s.firstVisibleStopOf(s.selIdx), 0)
  if s.onTag:
    # Typing on a keyword tag never edits the tag character-wise;
    # processKeys routes it to completion. Direct callers (Enter)
    # reach openLine instead, so this is only a safety net.
    return "press M-/ to complete a replacement keyword"
  block:
    # Paired brackets: typing an opener inserts the matching closer
    # with the caret between them (one keypress lays out the pair);
    # typing a closer that is already there steps over it. Neither
    # applies inside string/char/comment text, where brackets are
    # literal characters.
    let insertedRunes = text.toRunes()
    let cn = s.caretNode()
    if insertedRunes.len == 1 and not cn.isNil and
        cn.kind notin {String, Char} and not s.inComment():
      let ch = insertedRunes[0]
      let closer = if ch == Rune('('): Rune(')')
        elif ch == Rune('['): Rune(']')
        elif ch == Rune('{'): Rune('}')
        else: Rune(0)
      if closer.ord > 0:
        let caret = s.caretDisplayOffset()
        let pair = $ch & $closer
        result = s.applyDisplayRanges(@[(caret, caret)], @[pair],
          frame, false)
        if result.len == 0:
          let (ln, bc) = s.offsetToLineByteCol(caret + 1)
          discard s.gotoRenderedPoint(ln, bc)
        return
      if ch in [Rune(')'), Rune(']'), Rune('}')]:
        let caret = s.caretDisplayOffset()
        let runes = s.displayRunes()
        if caret < runes.len and runes[caret] == ch:
          for (o, c2) in s.bracketPairs():
            if c2 == caret:
              if not s.moveChar(1):
                # No following leaf to hop to: rest the caret just
                # past the closer via the gap (cleared by motions).
                s.caretGap += 1
              return ""
  if s.inBracketGap():
    # Inside an empty bracket pair there is no leaf to splice into:
    # insert as a display-range edit (reparses, creating the first
    # argument/element), landing in the new leaf.
    let caret = s.caretDisplayOffset()
    result = s.applyDisplayRange(caret, caret, text, frame, false)
    return
  let runes = s.caretLeafRunes()
  let caret = clamp(s.caretInNode, 0, runes.len)
  let inserted = text.toRunes()
  if s.caretNode().kind == Char and runes.len == 1 and inserted.len == 1:
    # A Char leaf holds exactly one character; typing replaces it
    # (insert+delete through a 0- or 2-char leaf would be invalid).
    result = s.applyLeafRunes(inserted, 1, frame)
    return
  let next = runes[0 ..< caret] & inserted & runes[caret ..< runes.len]
  result = s.applyLeafRunes(next, caret + inserted.len, frame)

proc deleteCaretRange(s: TreeEditorState; first, last: int; frame: int;
                      kill = false): string =
  let runes = s.caretLeafRunes()
  let first = clamp(first, 0, runes.len)
  let last = clamp(last, first, runes.len)
  if last <= first: return ""
  if kill:
    s.killText = runeStringOf(runes[first ..< last])
    s.killNode = nil
  let next = runes[0 ..< first] & runes[last ..< runes.len]
  result = s.applyLeafRunes(next, first, frame)

proc wouldEmptyCaretLeaf(s: TreeEditorState; first, last: int): bool =
  ## True when deleting runes[first..<last] would leave the caret
  ## leaf empty. For Int/UInt/Float/Ident/Char leaves an empty text
  ## is invalid, so the char-wise delete is rejected whole (e.g.
  ## Backspace on the only digit of an argument: "invalid integer:",
  ## flashing pill, token stuck). Such leaves are deleted whole by
  ## deleteWholeCaretLeaf instead. String leaves may be empty.
  let n = s.caretNode()
  if n.isNil or n.kind notin {Int, UInt, Float, Ident, Char}: return false
  let runes = s.caretLeafRunes()
  result = first <= 0 and last >= runes.len and runes.len > 0
proc deleteWholeCaretLeaf(s: TreeEditorState; frame: int): string =
  ## Deletes the caret leaf's whole display token as a display-range
  ## edit (reparses and validates, so contexts that require the
  ## token reject whole). The caret lands where the token was -
  ## inside the now-empty bracket pair when the leaf was its sole
  ## content.
  s.ensureCache()
  let segs = s.segments.getOrDefault(indicesKey(s.caretIdx))
  if segs.len == 0: return ""
  let (rs, re) = s.segRangeOffset(segs)
  if re <= rs: return ""
  result = s.applyDisplayRange(rs, re, "", frame, false)
proc selectCaretLeafToken(s: TreeEditorState): bool =
  ## Selects the caret leaf's whole display token as the region
  ## (mark at its start, caret at its end), so typed text replaces
  ## it atomically. Used when a char/word delete at the leaf's edge
  ## would be rejected whole (emptying the leaf, or leaving a
  ## keyword such as the "not" prefix of "notepad" behind): the
  ## token can then be edited by typing over the selection instead
  ## of being stuck uneditable.
  let n = s.caretNode()
  if n.isNil or s.selActive or
      n.kind notin {Int, UInt, Float, Ident}:
    return false
  s.ensureCache()
  let segs = s.segments.getOrDefault(indicesKey(s.caretIdx))
  if segs.len == 0: return false
  let (rs, re) = s.segRangeOffset(segs)
  if re <= rs: return false
  s.markOffset = rs
  s.caretInNode = (re - rs) - s.quoteAdj(s.caretIdx, n)
  s.caretGap = 0
  s.markActive = true
  s.mouseAnchor = false
  s.message = ""
  s.rejectFrame = -10000
  result = true
proc deleteCharLeft(s: TreeEditorState; frame: int): string =
  if s.onTag:
    # Backspace on a keyword tag opens tag completion (the tag word
    # itself is replaced atomically on accept).
    if s.openCompletion(""): return ""
    return "no completions here"
  block:
    # Paired brackets: Backspace just after an opener (including
    # inside an empty pair) deletes the opener and its matching
    # closer together, keeping the contents between them.
    let cn = s.caretNode()
    if not cn.isNil and cn.kind notin {String, Char} and
        not s.inComment():
      let caret = s.caretDisplayOffset()
      let runes = s.displayRunes()
      if caret > 0 and caret <= runes.len and
          runes[caret - 1] in [Rune('('), Rune('['), Rune('{')]:
        for (o, c2) in s.bracketPairs():
            if o == caret - 1:
              return s.applyDisplayRanges(
                @[(o, o + 1), (c2, c2 + 1)], @["", ""], frame, false)
  let wasGap = s.inBracketGap()
  if wasGap:
    let caret = s.caretDisplayOffset()
    result = s.applyDisplayRange(caret - 1, caret, "", frame, false)
  elif s.caretInNode > 0:
    if s.wouldEmptyCaretLeaf(s.caretInNode - 1, s.caretInNode):
      result = s.deleteWholeCaretLeaf(frame)
    else:
      result = s.deleteCaretRange(s.caretInNode - 1, s.caretInNode, frame)
  elif s.hopLeaf(-1):
    let len = s.caretLeafRunes().len
    if s.wouldEmptyCaretLeaf(len - 1, len):
      result = s.deleteWholeCaretLeaf(frame)
    else:
      result = s.deleteCaretRange(len - 1, len, frame)
  else:
    result = ""
  if result.len > 0 and not wasGap and not s.selActive and
      s.caretInNode >= textRuneLen(s.caretNode()) and
      s.selectCaretLeafToken():
    # Deleting at the leaf's end was rejected (it would empty the
    # leaf or leave a keyword like "not" behind): select the whole
    # token instead, so typing replaces it atomically.
    result = ""

proc deleteCharRight(s: TreeEditorState; frame: int): string =
  if s.onTag:
    if s.openCompletion(""): return ""
    return "no completions here"
  block:
    # Paired brackets: Delete just before a closer deletes it and
    # its matching opener together, keeping the contents.
    let cn = s.caretNode()
    if not cn.isNil and cn.kind notin {String, Char} and
        not s.inComment():
      let caret = s.caretDisplayOffset()
      let runes = s.displayRunes()
      if caret >= 0 and caret < runes.len and
          runes[caret] in [Rune(')'), Rune(']'), Rune('}')]:
        for (o, c2) in s.bracketPairs():
          if c2 == caret:
            return s.applyDisplayRanges(
              @[(o, o + 1), (c2, c2 + 1)], @["", ""], frame, false)
  let wasGap = s.inBracketGap()
  if wasGap:
    let caret = s.caretDisplayOffset()
    result = s.applyDisplayRange(caret, caret + 1, "", frame, false)
    return
  let len = s.caretLeafRunes().len
  if s.caretInNode < len:
    if s.wouldEmptyCaretLeaf(s.caretInNode, s.caretInNode + 1):
      result = s.deleteWholeCaretLeaf(frame)
    else:
      result = s.deleteCaretRange(s.caretInNode, s.caretInNode + 1, frame)
  elif s.hopLeaf(1):
    if s.wouldEmptyCaretLeaf(0, 1):
      result = s.deleteWholeCaretLeaf(frame)
    else:
      result = s.deleteCaretRange(0, 1, frame)
  else:
    result = ""
  if result.len > 0 and not wasGap and not s.selActive and
      s.caretInNode == 0 and s.selectCaretLeafToken():
    result = ""

proc structuralOnPill(s: TreeEditorState; frame: int;
                      op: proc(c: Cursor) {.closure.}; kind: SpliceKind):
    tuple[ok: bool, msg: string] =
  ## Runs a structural op on the pill node, then lands the caret on the
  ## first leaf of wherever the cursor ended up.
  discard s.cursor.gotoIndices(s.pillIndices())
  result = s.structuralEdit(frame, op, kind)
  if result.ok:
    s.selIdx = @[]; s.selActive = false
    s.markActive = false
    s.mouseAnchor = false
    s.caretIdx = s.firstVisibleStopOf(s.cursorIndices())
    s.caretInNode = 0; s.caretGap = 0
    s.goalCol = -1
    s.recordHistory()

proc hopLeaf(s: TreeEditorState; dir: int): bool {.gcsafe.} =
  s.ensureCache()
  let stops = s.visibleLeafStops()
  var at = -1
  for i, st in stops:
    if st.idx == s.caretIdx:
      at = i
      break
  if at < 0: return false
  let j = at + dir
  if j < 0 or j >= stops.len: return false
  s.syncCaretTo(stops[j].idx,
    if dir > 0: 0 else: textRuneLen(stops[j].node))
  result = true

proc moveChar(s: TreeEditorState; dir: int): bool =
  ## Char motion, hopping between leaves at edges. An empty bracket
  ## pair ((), [], {}) has no leaf stop inside it, so char motion
  ## treats the gap position inside it as a stop of its own: from
  ## the preceding leaf's end, Right lands inside the pair (and
  ## Left from the following leaf's start does the same); a second
  ## step leaves the pair again.
  s.selIdx = @[]; s.selActive = false
  if s.onTag:
    # Caret on a keyword tag: step within the word, then exit to the
    # first (forward) or last (backward) leaf under the compound, or
    # to the neighbouring stop when the compound has none visible.
    let stop = s.tagStopAt(s.caretIdx)
    if stop.isSome:
      let wordLen = stop.get.word.runeLen
      s.caretInNode = clamp(s.caretInNode, 0, wordLen)
      s.goalCol = -1
      let stops = s.visibleLeafStops()
      proc under(stIdx: seq[int]): bool =
        stIdx.len >= s.caretIdx.len and
          stIdx[0 ..< s.caretIdx.len] == s.caretIdx
      if dir > 0:
        if s.caretInNode < wordLen:
          inc s.caretInNode
          return true
        for st in stops:
          if under(st.idx):
            s.syncCaretTo(st.idx, 0)
            return true
        for st in stops:
          if idxLess(s.caretIdx, st.idx):
            s.syncCaretTo(st.idx, 0)
            return true
        return false
      else:
        if s.caretInNode > 0:
          dec s.caretInNode
          return true
        for i in countdown(stops.len - 1, 0):
          if under(stops[i].idx):
            s.syncCaretTo(stops[i].idx, textRuneLen(stops[i].node))
            return true
        for i in countdown(stops.len - 1, 0):
          if idxLess(stops[i].idx, s.caretIdx):
            s.syncCaretTo(stops[i].idx, textRuneLen(stops[i].node))
            return true
        return false
    s.onTag = false  # stale stop: fall through as a leaf caret
  let len = textRuneLen(s.caretNode())
  s.caretInNode = clamp(s.caretInNode, 0, len)
  let inGap = bracketGapAt(s, s.caretDisplayOffset())
  if dir > 0:
    if inGap and s.caretInNode >= len:
      result = s.hopLeaf(1)
    elif s.caretInNode < len:
      s.caretGap = 0
      if inGap:
        # Anchored on the following leaf (negative gap): forward
        # lands at that leaf's start.
        result = true
      else:
        inc s.caretInNode
        s.goalCol = -1
        result = true
    else:
      # At a leaf end: enter an empty pair ahead, if one starts
      # before the next stop's text.
      s.caretGap = 0
      let base = s.caretBaseOffset()
      var nextStart = -1
      let stops = s.visibleLeafStops()
      for i, st in stops:
        if st.idx == s.caretIdx and i + 1 < stops.len:
          let nsegs = s.segments.getOrDefault(
            indicesKey(stops[i + 1].idx))
          if nsegs.len > 0:
            nextStart = s.segRangeOffset(nsegs).startOffset
          break
      for g in s.bracketGaps():
        if g <= base: continue
        if nextStart >= 0 and g >= nextStart: break
        s.caretGap = g - base
        s.goalCol = -1
        result = true
        break
      if not result:
        # A keyword tag between here and the next stop is a stop of
        # its own: land on it before hopping to that stop.
        var ni = -1
        for i, st in stops:
          if st.idx == s.caretIdx:
            ni = i
            break
        if ni >= 0 and ni + 1 < stops.len:
          let nxt = stops[ni + 1]
          for plen in countdown(nxt.idx.len, 1):
            let ts = s.tagStopAt(nxt.idx[0 ..< plen])
            if ts.isSome:
              let (ts0, te0) = s.segRangeOffset(@[ts.get.seg])
              if ts0 > base and (nextStart < 0 or te0 <= nextStart):
                s.syncCaretToTag(ts.get.idx, 0)
                result = true
                break
        if not result:
          result = s.hopLeaf(1)
  else:
    if inGap and s.caretInNode >= len:
      # Anchored on the preceding leaf: backward exits the pair
      # onto that leaf's end.
      s.caretGap = 0
      s.goalCol = -1
      result = true
    elif s.caretInNode > 0:
      s.caretGap = 0
      dec s.caretInNode
      s.goalCol = -1
      result = true
    else:
      # At a leaf start: enter an empty pair behind, if one ends
      # after the previous stop's text.
      s.caretGap = 0
      let curStart = s.caretBaseOffset()
      var prevEnd = -1
      var prevIdx: seq[int] = @[]
      let stops = s.visibleLeafStops()
      for i, st in stops:
        if st.idx == s.caretIdx and i > 0:
          let psegs = s.segments.getOrDefault(
            indicesKey(stops[i - 1].idx))
          if psegs.len > 0:
            prevEnd = s.segRangeOffset(psegs).endOffset
            prevIdx = stops[i - 1].idx
          break
      var landed = false
      if prevEnd >= 0:
        let gaps = s.bracketGaps()
        for gi in countdown(gaps.len - 1, 0):
          if gaps[gi] < curStart and gaps[gi] > prevEnd:
            let prevNode = nodeAtIndices(s.cursor.rootNode, prevIdx)
            s.syncCaretTo(prevIdx, textRuneLen(prevNode))
            s.caretGap = gaps[gi] - s.caretBaseOffset()
            landed = true
            break
      if not landed:
        # A keyword tag between the previous stop and this leaf is
        # a stop of its own: land on its end before hopping back.
        for plen in countdown(s.caretIdx.len, 1):
          let ts = s.tagStopAt(s.caretIdx[0 ..< plen])
          if ts.isSome:
            let (ts0, te0) = s.segRangeOffset(@[ts.get.seg])
            if te0 <= curStart and ts0 > prevEnd:
              s.syncCaretToTag(ts.get.idx, ts.get.word.runeLen)
              landed = true
              break
      result = landed or s.hopLeaf(-1)

proc moveWord(s: TreeEditorState; dir: int): bool =
  ## Emacs forward/backward word over the displayed text: the caret
  ## lands at the next word's end (forward) or previous word's start
  ## (backward), crossing leaf boundaries and skipping punctuation
  ## (operators, commas, brackets) instead of treating each leaf as
  ## a word of its own.
  s.selIdx = @[]; s.selActive = false
  s.ensureCache()
  let caret = s.caretDisplayOffset()
  s.caretGap = 0
  let t = s.wordEdgeDisplay(caret, dir)
  if t == caret: return false
  let ts = s.tagStopAtOffset(t)
  if ts.isSome:
    let (ts0, _) = s.segRangeOffset(@[ts.get.seg])
    s.syncCaretToTag(ts.get.idx,
      clamp(t - ts0, 0, ts.get.word.runeLen))
    return true
  let (idx, node, inLeaf) = s.leafForOffsetDir(t, dir)
  if node.isNil: return false
  s.syncCaretTo(idx, inLeaf)
  result = true

proc moveLineBy(s: TreeEditorState; delta: int) =
  s.ensureCache()
  if s.lines.len == 0: return
  let (line, col) = s.caretRenderedPos()
  if s.goalCol < 0: s.goalCol = col
  let tline = clamp(line + delta, 0, s.lines.len - 1)
  let tcol = clamp(s.goalCol, 0, s.lineRunes[tline].len)
  let target = s.lineStarts[tline] + tcol
  let ts = s.tagStopAtOffset(target)
  if ts.isSome:
    let goal = s.goalCol
    let (ts0, _) = s.segRangeOffset(@[ts.get.seg])
    s.syncCaretToTag(ts.get.idx,
      clamp(target - ts0, 0, ts.get.word.runeLen))
    s.goalCol = goal
    return
  let (idx, node, inLeaf) = s.leafForOffsetDir(target, delta)
  if node.isNil: return
  let goal = s.goalCol
  s.syncCaretTo(idx, inLeaf)
  s.caretGap = s.gapToOffset(s.caretBaseOffset(), target)
  s.goalCol = goal

proc moveToLineStartEnd(s: TreeEditorState; atEnd: bool) =
  s.ensureCache()
  if s.lines.len == 0: return
  let (line, _) = s.caretRenderedPos()
  let tline = clamp(line, 0, s.lines.len - 1)
  let target = s.lineStarts[tline] +
    (if atEnd: s.lineRunes[tline].len else: 0)
  let (idx, node, inLeaf) =
    s.leafForOffsetDir(target, if atEnd: -1 else: 1)
  if node.isNil: return
  s.syncCaretTo(idx, inLeaf)
  s.caretGap = s.gapToOffset(s.caretBaseOffset(), target)

proc expandSel(s: TreeEditorState): bool =
  let p = s.pillIndices()
  if p.len == 0: return false
  s.selIdx = p[0 ..< p.len - 1]; s.selActive = true
  s.markActive = false
  s.mouseAnchor = false
  result = true

proc shrinkSel(s: TreeEditorState): bool =
  if s.selActive:
    let sel = s.selIdx
    s.selIdx = @[]; s.selActive = false
    s.markActive = false
    s.mouseAnchor = false
    if s.caretIdx.len > sel.len and s.caretIdx[0 ..< sel.len] == sel:
      let child = s.caretIdx[0 ..< sel.len + 1]
      if child != s.caretIdx:
        s.selIdx = child; s.selActive = true
    result = true
  else:
    result = false

proc siblingStep(s: TreeEditorState; startIdx: seq[int]; dir: int;
                 stops: seq[tuple[idx: seq[int], node: Node]]): seq[int] =
  ## Next/previous sibling expression of `startIdx`, ascending to
  ## ancestors when no sibling remains at this level. Candidates are
  ## the parent's children that contain visible text (Empty
  ## placeholders and export markers are skipped over, never landed
  ## on), so the step never jumps over a real sibling expression:
  ## from inside a leaf the next sibling *inside its parent* comes
  ## first, and only then the parent's next sibling.
  proc hasVisibleUnder(cand: seq[int]): bool =
    for st in stops:
      if st.idx.len >= cand.len and
          (cand.len == 0 or st.idx[0 ..< cand.len] == cand):
        return true
    false
  var cur = startIdx
  while cur.len > 0:
    let parentIdx = cur[0 ..< cur.len - 1]
    let parent = nodeAtIndices(s.cursor.rootNode, parentIdx)
    if not parent.isNil:
      var cand = cur[^1] + dir
      while cand >= 0 and cand < parent.children.len:
        let candIdx = parentIdx & cand
        if hasVisibleUnder(candIdx):
          return candIdx
        cand += dir
    cur = parentIdx
  result = @[]

proc siblingSel(s: TreeEditorState; dir: int; listLevel = false): bool =
  ## C-M-f/C-M-b (listLevel = false) move to the next/previous
  ## sibling expression of the pill node. C-M-n/C-M-p
  ## (listLevel = true) start from the pill's containing compound
  ## instead, so from inside a leaf they step between the compound's
  ## own siblings (the statement list level) rather than between
  ## the leaf's siblings inside it. Both are symmetric: forward then
  ## backward returns to the same node.
  if s.pillIndices().len == 0: return false
  s.ensureCache()
  let stops = s.visibleLeafStops()
  var start = s.pillIndices()
  if listLevel and not s.selActive:
    start = s.caretIdx
    while start.len > 0:
      let n = nodeAtIndices(s.cursor.rootNode, start)
      if not n.isNil and n.kind == Compound and n.children.len > 0:
        break
      start = start[0 ..< start.len - 1]
    if start.len == 0: start = s.pillIndices()
  let sib = s.siblingStep(start, dir, stops)
  if sib.len == 0: return false
  result = s.selectIndicesMotion(sib)

proc deletePillNode(s: TreeEditorState; frame: int):
    tuple[ok: bool, msg: string] =
  s.structuralOnPill(frame, proc(c: Cursor) = c.deleteCurrent(), skDelete)

proc lineNodeIndices(s: TreeEditorState): seq[int] =
  ## Indices of the highest ancestor of the caret whose rendered
  ## extent is still within the caret's line (the "current line" node).
  result = s.caretIdx
  if s.lines.len == 0: return
  let (line, _) = s.caretRenderedPos()
  while result.len > 0:
    let parentIdx = result[0 ..< result.len - 1]
    let parentSegs = s.segments.getOrDefault(indicesKey(parentIdx))
    if parentSegs.len == 0: break
    var singleLine = true
    for sg in parentSegs:
      if sg.line != line: singleLine = false
    if not singleLine: break
    result = parentIdx

proc runeColByteLen(runes: seq[Rune]; col: int): int {.gcsafe.} =
  result = 0
  for i in 0 ..< clamp(col, 0, runes.len):
    result += runes[i].toUTF8.len

proc pendingCaretCol(s: TreeEditorState): int {.gcsafe.} =
  ## Rune column of the caret on the pending line.
  result = s.pendingIndent + s.pendingText.len

proc cancelPending(s: TreeEditorState) =
  ## Discards the pending line and restores the pre-open text/caret.
  if not s.pending: return
  s.markActive = false
  s.mouseAnchor = false
  s.displayText = s.pendingSavedText
  s.pending = false
  s.pendingText = @[]
  inc s.version
  s.ensureCache()
  if nodeAtIndices(s.cursor.rootNode, s.pendingSavedIdx).isNil:
    s.syncCaretTo(s.firstVisibleStopOf(@[]), 0)
  else:
    s.syncCaretTo(s.pendingSavedIdx, s.pendingSavedOff)

proc tryMaterialize(s: TreeEditorState): bool {.gcsafe.} =
  ## Parses the displayed source; when the pending text now forms a
  ## valid tree, commits it (caret lands in the new node) and clears
  ## the pending state. Stays pending while the text is incomplete.
  if not s.pending: return true
  if s.pendingText.len == 0: return false
  var res: ParseResult
  try:
    res = callParse(s.driver, ParseInput(path: s.path,
      source: s.displayText, stage: Parse, limits: s.limits))
  except CatchableError:
    return false
  if res.tree.isNil or res.hasErrors: return false
  try:
    discard makeCursor(s.driver, res.tree)
  except EditorError:
    return false
  let pLine = s.pendingLine
  let pCol = s.pendingCaretCol()
  s.cursor.root = res.tree
  s.cursor.path = @[res.tree]
  s.pending = false
  s.markActive = false
  s.mouseAnchor = false
  s.pendingText = @[]
  inc s.version
  s.ensureCache()
  let ln = clamp(pLine, 0, s.lines.len - 1)
  let byteCol = runeColByteLen(s.lineRunes[ln],
    clamp(pCol, 0, s.lineRunes[ln].len))
  discard s.gotoRenderedPoint(ln, byteCol)
  s.recordHistory()
  result = true

proc commitPendingLine*(s: TreeEditorState): bool {.gcsafe.} =
  ## Give commands such as Save a chance to commit a complete draft.
  result = s.tryMaterialize()

proc insertPendingText(s: TreeEditorState; text: string) =
  let inserted = text.toRunes()
  if inserted.len == 0: return
  let bytePos = s.pendingBytePos + runeStringOf(s.pendingText).len
  s.displayText = s.displayText[0 ..< bytePos] & text &
    s.displayText[bytePos ..< s.displayText.len]
  s.pendingText &= inserted
  inc s.version
  s.ensureCache()
  # No materialization here: a proper prefix of the line often
  # parses on its own ("l" of "let x = 1" is an expression
  # statement), and committing then would strand the rest of the
  # typed line in the wrong leaf. processPendingKey materializes
  # on Enter or when a motion leaves the pending line.

proc backspacePending(s: TreeEditorState) =
  if s.pendingText.len == 0:
    s.cancelPending()
    return
  let oldBytes = runeStringOf(s.pendingText).len
  s.pendingText.setLen(s.pendingText.len - 1)
  let newBytes = runeStringOf(s.pendingText).len
  s.displayText = s.displayText[0 ..< s.pendingBytePos + newBytes] &
    s.displayText[s.pendingBytePos + oldBytes ..< s.displayText.len]
  inc s.version
  s.ensureCache()

proc openLine(s: TreeEditorState; frame: int; above: bool): string =
  ## Emacs open-line via a pending line: splice a newline into the
  ## displayed source and park the caret on the new line (typed text
  ## materializes into a real node once it parses — see
  ## tryMaterialize). Ctrl+O opens above the caret line; Alt+O below.
  if s.pending:
    if not s.tryMaterialize():
      return "finish or cancel the pending line (Esc)"
  s.ensureCache()
  if s.lines.len == 0: return "no line here"
  let (line, col) = s.caretRenderedPos()
  let tline = clamp(line, 0, s.lines.len - 1)
  var indentRunes = 0
  while indentRunes < s.lineRunes[tline].len and
      s.lineRunes[tline][indentRunes] in [Rune(32), Rune(9)]:
    inc indentRunes
  let indent = runeStringOf(s.lineRunes[tline][0 ..< indentRunes])
  s.pendingSavedText = s.displayText
  s.pendingSavedIdx = s.caretIdx
  s.pendingSavedOff = s.caretInNode
  var insertByte: int
  var prefix = ""
  if above:
    insertByte = s.lineByteStarts[tline]
    prefix = indent
    s.pendingLine = tline
    s.pendingIndent = indentRunes
  else:
    s.pendingLine = tline + 1
    insertByte = s.lineByteStarts[tline] + s.lines[tline].len
    prefix = indent
    s.pendingIndent = indentRunes
  s.pendingBytePos = if above: insertByte + prefix.len
    else: insertByte + 1 + prefix.len
  let spliceText = if above: prefix & "\n" else: "\n" & prefix
  s.displayText = s.displayText[0 ..< insertByte] & spliceText &
    s.displayText[insertByte ..< s.displayText.len]
  s.pending = true
  s.pendingText = @[]
  inc s.version
  s.ensureCache()
  result = ""

proc byteOffsetOfRune(s: TreeEditorState; runeOff: int): int =
  result = 0
  var r = 0
  for ch in s.displayText.runes:
    if r >= runeOff: break
    result += ch.toUTF8.len
    inc r

proc offsetToLineByteCol(s: TreeEditorState; runeOff: int):
    tuple[line, byteCol: int] =
  var line = 0
  for i in 0 ..< s.lineStarts.len:
    if s.lineStarts[i] <= runeOff: line = i
    else: break
  let col = clamp(runeOff - s.lineStarts[line], 0, s.lineRunes[line].len)
  result = (line, runeColByteLen(s.lineRunes[line], col))

proc applyDisplayRanges(s: TreeEditorState;
                       ranges: seq[tuple[a, b: int]];
                       replacements: seq[string]; frame: int;
                       storeKill: bool): string =
  ## Replaces several sorted, non-overlapping display-text rune
  ## ranges at once (paired-bracket deletion is the two-range case),
  ## committing only if the result parses and validates; on failure
  ## tree, text, caret, selection and kill state are all restored
  ## and the rejection message is returned. Kills that cross leaf
  ## boundaries (line kills, word kills) go through here so they
  ## either apply completely or not at all. With storeKill the
  ## replaced text becomes the yank text and any killed subtree is
  ## forgotten. On success the caret sits at the end of the first
  ## replacement (the deletion point for a kill), recording a gap
  ## when that point falls between leaves.
  ## (The single-range form is applyDisplayRange below.)

  ## committing only if the result parses and validates; on failure
  ## tree, text, caret, selection and kill state are all restored
  ## and the rejection message is returned. Kills that cross leaf
  ## boundaries (line kills, word kills) go through here so they
  ## either apply completely or not at all. With `storeKill` the
  ## replaced text becomes the yank text and any killed subtree is
  ## forgotten. On success the caret sits at the end of the
  ## replacement (the deletion point for a kill), recording a gap
  ## when that point falls between leaves.
  s.ensureCache()
  let totalRunes = s.displayText.toRunes().len
  var norm: seq[tuple[a, b: int]] = @[]
  var empty = ranges.len == 0
  for (ra, rb) in ranges:
    let a = clamp(ra, 0, totalRunes)
    let b = clamp(rb, a, totalRunes)
    norm.add (a, b)
    if a != b: empty = false
  if empty and replacements.join("").len == 0: return ""
  let oldDisplay = s.displayText
  let oldTree = deepCopy(s.cursor.rootNode)
  let oldIdx = s.caretIdx
  let oldOff = s.caretInNode
  let oldGap = s.caretGap
  let oldOnTag = s.onTag
  let oldSelIdx = s.selIdx
  let oldSelActive = s.selActive
  let savedKillText = s.killText
  let savedKillNode = s.killNode
  let savedAnchor = s.killAnchorIdx
  var newDisplay = ""
  var killed = ""
  var prevByte = 0
  for i, (a, b) in norm:
    let b0 = s.byteOffsetOfRune(a)
    let b1 = s.byteOffsetOfRune(b)
    newDisplay.add oldDisplay[prevByte ..< b0]
    if i < replacements.len:
      newDisplay.add replacements[i]
    killed.add oldDisplay[b0 ..< b1]
    prevByte = b1
  newDisplay.add oldDisplay[prevByte ..< oldDisplay.len]
  if storeKill:
    s.killText = killed
    s.killNode = nil
  var res: ParseResult
  var ok = false
  try:
    res = callParse(s.driver, ParseInput(path: s.path,
      source: newDisplay, stage: Parse, limits: s.limits))
    ok = not res.tree.isNil and not res.hasErrors
  except CatchableError:
    ok = false
  if ok:
    s.cursor.root = res.tree
    s.cursor.path = @[res.tree]
    if s.cursor.validationErrors().len > 0: ok = false
  if not ok:
    s.cursor.root = oldTree
    s.cursor.path = @[oldTree]
    discard s.cursor.gotoIndices(oldIdx)
    s.killText = savedKillText
    s.killNode = savedKillNode
    s.killAnchorIdx = savedAnchor
    s.caretIdx = oldIdx
    s.caretInNode = oldOff
    s.caretGap = oldGap
    s.onTag = oldOnTag
    s.selIdx = oldSelIdx
    s.selActive = oldSelActive
    s.rejectFrame = frame
    s.message = "edit rejected: result does not parse"
    inc s.version
    s.ensureCache()
    return s.message
  s.displayText = newDisplay
  inc s.version
  s.message = ""
  s.markActive = false
  s.mouseAnchor = false
  s.ensureCache()
  let firstA = if norm.len > 0: norm[0].a else: 0
  let firstRep = if replacements.len > 0: replacements[0] else: ""
  let target = firstA + firstRep.toRunes().len
  let (ln, bc) = s.offsetToLineByteCol(target)
  discard s.gotoRenderedPoint(ln, bc)
  s.caretGap = s.gapToOffset(s.caretBaseOffset(), target)
  s.goalCol = -1
  s.recordHistory(groupable = true)
  result = ""

proc applyDisplayRange(s: TreeEditorState; firstOff, lastOff: int;
                       replacement: string; frame: int;
                       storeKill: bool): string =
  ## Single-range form of applyDisplayRanges.
  result = s.applyDisplayRanges(@[(firstOff, lastOff)], @[replacement],
    frame, storeKill)

proc killToLineEnd(s: TreeEditorState; frame: int): string =
  ## Emacs C-k with no compound selection: kill to the end of the
  ## displayed line, or the newline itself when already there.
  s.ensureCache()
  if s.lines.len == 0: return ""
  let (line, _) = s.caretRenderedPos()
  let caret = s.caretDisplayOffset()
  let lineEnd = s.lineStarts[line] + s.lineRunes[line].len
  if caret >= lineEnd:
    if line + 1 < s.lineStarts.len:
      result = s.applyDisplayRange(caret, caret + 1, "", frame, true)
  else:
    result = s.applyDisplayRange(caret, lineEnd, "", frame, true)

proc killToLineStart(s: TreeEditorState; frame: int): string =
  ## Kill from the start of the displayed line to the caret.
  s.ensureCache()
  if s.lines.len == 0: return ""
  let (line, _) = s.caretRenderedPos()
  result = s.applyDisplayRange(s.lineStarts[line],
    s.caretDisplayOffset(), "", frame, true)

proc killWord(s: TreeEditorState; frame: int; dir: int): string =
  ## M-d / M-Backspace: kill the next/previous display word (with
  ## the punctuation between the caret and that word).
  s.ensureCache()
  let caret = s.caretDisplayOffset()
  let t = s.wordEdgeDisplay(caret, dir)
  if t == caret: return ""
  let a = min(caret, t)
  let b = max(caret, t)
  let r = s.applyDisplayRange(a, b, "", frame, true)
  if r.len == 0: return ""
  # Killing the word was rejected whole (e.g. C-w at the end of a
  # parameter name, whose removal leaves invalid syntax): when the
  # word range is exactly one leaf token, select that token
  # instead so typing replaces it atomically. Ranges spanning
  # punctuation stay rejected.
  s.ensureCache()
  for stop in s.visibleLeafStops():
    if stop.node.kind notin {Int, UInt, Float, Ident}: continue
    let segs = s.segments.getOrDefault(indicesKey(stop.idx))
    if segs.len == 0: continue
    let (rs, re) = s.segRangeOffset(segs)
    if rs == a and re == b:
      s.syncCaretTo(stop.idx, 0)
      if s.selectCaretLeafToken():
        return ""
      break
  result = r

proc yankText(s: TreeEditorState; frame: int): string =
  ## C-y after a text kill: insert the killed text at the caret as
  ## one display-range edit (rejected whole if it does not parse).
  if s.killText.len == 0: return ""
  let caret = s.caretDisplayOffset()
  result = s.applyDisplayRange(caret, caret, s.killText, frame, false)

proc transposeChars(s: TreeEditorState; frame: int): string =
  ## C-t within the caret leaf: swap the chars around the caret
  ## (the two before it at the leaf end, the first two at its start).
  let runes = s.caretLeafRunes()
  if runes.len < 2: return ""
  let caret = clamp(s.caretInNode, 0, runes.len)
  var next = runes
  if caret == 0:
    swap(next[0], next[1])
    result = s.applyLeafRunes(next, 2, frame)
  elif caret >= runes.len:
    swap(next[^2], next[^1])
    result = s.applyLeafRunes(next, runes.len, frame)
  else:
    swap(next[caret - 1], next[caret])
    result = s.applyLeafRunes(next, caret + 1, frame)

proc regionRange(s: TreeEditorState):
    tuple[a, b: int, active: bool] {.gcsafe.} =
  ## The active mark region as display rune offsets [a, b).
  result = (0, 0, false)
  if not s.markActive: return
  let caret = s.caretDisplayOffset()
  result = (min(s.markOffset, caret), max(s.markOffset, caret), true)

proc killRegion(s: TreeEditorState; frame: int): string =
  ## Kills the mark region as one display-range edit (the region
  ## survives a rejected kill, so it can be adjusted and retried).
  let (a, b, active) = s.regionRange()
  if not active or a == b: return ""
  result = s.applyDisplayRange(a, b, "", frame, true)

proc deleteHorizontalSpace(s: TreeEditorState; frame: int): string =
  ## M-\\: delete the run of spaces/tabs around the caret (the
  ## whitespace-only edit that leaf-hopping motions cannot express).
  s.ensureCache()
  let caret = s.caretDisplayOffset()
  let runes = s.displayRunes()
  var a = clamp(caret, 0, runes.len)
  var b = a
  while a > 0 and (runes[a - 1].ord == 32 or runes[a - 1].ord == 9):
    dec a
  while b < runes.len and (runes[b].ord == 32 or runes[b].ord == 9):
    inc b
  if a == b: return ""
  result = s.applyDisplayRange(a, b, "", frame, true)

proc killSubtree(s: TreeEditorState; frame: int): string =
  ## Ctrl+K: kill the pill subtree (expand the selection to it first
  ## with Alt+Up / Ctrl+Alt+U), remembering it for Ctrl+Y.
  let node = s.pillNode()
  if node.isNil: return "nothing to kill"
  s.killAnchorIdx = s.pillIndices()
  s.killNode = deepCopy(node)
  try:
    s.killText = s.renderForSplice(node)
  except CatchableError:
    s.killText = ""
  let r = s.deletePillNode(frame)
  result = if r.ok: "" else: r.msg

proc yankSubtree(s: TreeEditorState; frame: int): string =
  ## Ctrl+Y after a subtree kill: reinsert the killed node where it
  ## was killed (before the node now at its old position, else after
  ## its parent's last child).
  if s.killNode.isNil:
    let (ra, rb, rActive) = s.regionRange()
    if rActive and rb > ra:
      if s.killText.len == 0: return ""
      return s.applyDisplayRange(ra, rb, s.killText, frame, false)
    return s.yankText(frame)
  s.markActive = false
  s.mouseAnchor = false
  let clone = deepCopy(s.killNode)
  let anchor = s.killAnchorIdx
  if not nodeAtIndices(s.cursor.rootNode, anchor).isNil:
    s.selIdx = anchor; s.selActive = true
    let r = s.structuralOnPill(frame,
      proc(c: Cursor) = c.insertBefore(clone), skInsertBefore)
    return if r.ok: "" else: r.msg
  if anchor.len == 0: return "cannot yank here"
  let parentIdx = anchor[0 ..< anchor.len - 1]
  let parent = nodeAtIndices(s.cursor.rootNode, parentIdx)
  if parent.isNil or parent.children.len == 0:
    return "cannot yank here"
  s.selIdx = parentIdx & (parent.children.len - 1); s.selActive = true
  let r = s.structuralOnPill(frame,
    proc(c: Cursor) = c.insertAfter(clone), skInsertAfter)
  result = if r.ok: "" else: r.msg

proc leafAcceptsNewline(s: TreeEditorState): bool =
  ## Whether inserting a newline into the caret leaf can validate:
  ## string/comment leaves hold multiline text, but unit-suffix
  ## string parts (the "i8" of 5'i8) are single tokens that do not.
  let n = s.caretNode()
  if n.isNil or n.kind != String: return false
  if s.caretIdx.len == 0: return true
  let parent = nodeAtIndices(s.cursor.rootNode,
    s.caretIdx[0 ..< s.caretIdx.len - 1])
  if parent.isNil: return true
  if parent.nodeType == "suf" and parent.children.len >= 2:
    let sufText = parent.children[1].text
    return sufText == "T" or sufText == "R"
  result = true

proc enterKey(s: TreeEditorState; frame: int): string =
  ## RET/C-j: newline in the caret leaf where the leaf accepts one
  ## (string/comment text), otherwise open a pending line below —
  ## the structured-editor reading of Emacs newline. Never a dead
  ## rejected keystroke in an ordinary leaf.
  if not s.selActive and s.leafAcceptsNewline():
    let r = s.insertAtCaret("\n", frame)
    if r.len == 0: return ""
    s.message = ""
  s.markActive = false
  s.mouseAnchor = false
  result = s.openLine(frame, above = false)

proc processPendingKey(s: TreeEditorState; stroke: KeyEvent; frame: int):
    tuple[handled: bool, msg: string] =
  ## While a pending line is open: text extends it, Enter materializes
  ## (and opens the next line), Backspace edits it (empty cancels),
  ## Esc/Ctrl-G discards it. Any other key first tries to materialize,
  ## discards the pending line if incomplete, then acts normally.
  if not s.pending: return (false, "")
  case stroke.kind
  of Text:
    s.insertPendingText(stroke.text.replace("\n", " ").replace("\r", ""))
    return (true, "")
  of Enter:
    if s.tryMaterialize():
      discard s.openLine(frame, above = false)
      return (true, "")
    return (true, "line incomplete")
  of Backspace:
    s.backspacePending()
    return (true, "")
  of Escape:
    s.cancelPending()
    return (true, "")
  of Letter:
    if not stroke.ctrl and not stroke.alt:
      # The corresponding Text event supplies the typed character.
      return (true, "")
    if stroke.ctrl and not stroke.alt and stroke.ch == 'g':
      s.cancelPending()
      return (true, "")
  else: discard
  if not s.tryMaterialize():
    s.cancelPending()
  result = (false, "")

proc moveLine(s: TreeEditorState; frame: int; dir: int): string =
  ## Transposes the caret's line node with its next/previous sibling;
  ## the caret follows the moved line.
  s.ensureCache()
  let lineIdx = s.lineNodeIndices()
  if lineIdx.len == 0: return "no line to move"
  let rel = s.caretIdx[lineIdx.len ..< s.caretIdx.len]
  let oldOff = s.caretInNode
  discard s.cursor.gotoIndices(lineIdx)
  let r = s.structuralEdit(frame,
    if dir > 0:
      proc(c: Cursor) = c.swapWithNext()
    else:
      proc(c: Cursor) = c.swapWithPrev(),
    if dir > 0: skSwapNext else: skSwapPrev)
  if r.ok:
    var newLineIdx = lineIdx
    newLineIdx[^1] += dir
    s.selIdx = @[]; s.selActive = false
    s.syncCaretTo(newLineIdx & rel, oldOff)
    s.recordHistory()
    result = ""
  else:
    result = r.msg

# ------------------------------------------------------------- completion
##
## Code-aware completion over the live tree, in the spirit of (but
## much cheaper than) an LSP round-trip: candidates come from the
## driver (Driver.complete / slotOf, see niftree/driver.nim) plus
## generic gatherers (schema tags for a tag stop, definition and
## type names collected from the tree, string values for string
## leaves). Every candidate is trial-validated in place before it
## is offered — tree-copy edits for leaf tokens, splice + reparse
## for tags, forms and type forms — so the popup only ever lists
## replacements that keep the document valid syntax. Ranking is
## context-first: in a type slot every ckType outranks every other
## kind; on a pending line ckForm forms come first; within a kind
## the typed query's match quality decides.
##
## Keys while open (M-/ or C-/ opens; typing on a tag stop or as
## the first character of a pending line opens automatically):
##   Text        append to the filter query (no tree edit)
##   C-n/C-p, M-n/M-p  move the selection (wrapping)
##   Tab, M-/, C-/    accept the selected candidate
##   Enter       accept (except on a pending line without arrow
##               navigation, where it materializes the line as
##               typed, as before)
##   Backspace   edit the filter; empty filter closes and falls
##               through to the normal delete
##   Esc/C-g     close (on a pending line, also cancels the line)
##   anything else  close and fall through to its normal action
## On a pending line, typed characters mirror into the pending
## text as they filter, so closing the popup keeps them.

proc closeCompletion(s: TreeEditorState) {.gcsafe.} =
  s.complActive = false
  s.complItems = @[]
  s.complAll = @[]
  s.complSelected = 0
  s.complFilter = ""
  s.complNavigated = false
  s.complIdx = @[]
  s.complRange = (0, 0)

proc completionState*(s: TreeEditorState):
    tuple[active: bool, items: seq[CompletionItem], selected: int,
          filter: string] {.gcsafe.} =
  ## Snapshot of the open completion popup (for status bars/tests).
  if s.isNil or not s.complActive: return (false, @[], 0, "")
  result = (true, s.complItems, s.complSelected, s.complFilter)

proc trailTo(s: TreeEditorState; idx: seq[int]): seq[Node] =
  result = @[s.cursor.rootNode]
  var n = s.cursor.rootNode
  for i in idx:
    if n.isNil or i < 0 or i >= n.children.len: return @[s.cursor.rootNode]
    n = n.children[i]
    result.add n

proc validNameText(t: string): bool =
  if t.len == 0: return false
  if t[0] notin Letters + {'_', '$'}: return false
  for c in t:
    if c notin Letters + Digits + {'_', '$'}: return false
  true

proc addUniqueName(names: var seq[string]; seen: var Table[string, bool];
                   t: string) =
  if t.len > 0 and not seen.getOrDefault(t):
    seen[t] = true
    names.add t

proc collectDefNames(root: Node): seq[string] =
  ## Definition-ish names in document order: first ident child of
  ## every compound (decl/routine/param/type names) plus symbol
  ## definitions. These are the generic ckName candidates.
  var seen = initTable[string, bool]()
  for n in root.descendants:
    if n.kind == Compound and n.children.len > 0:
      let c0 = n.children[0]
      if c0.kind in {Ident, SymbolDef} and validNameText(c0.text):
        addUniqueName(result, seen, c0.text)
    if n.kind == SymbolDef and validNameText(n.text):
      addUniqueName(result, seen, n.text)

proc collectTypeNames(root: Node): seq[string] =
  ## Names bound by type declarations (type-node first children).
  var seen = initTable[string, bool]()
  for n in root.descendants:
    if n.nodeType == "type" and n.children.len > 0:
      let c0 = n.children[0]
      if c0.kind in {Ident, SymbolDef} and validNameText(c0.text):
        addUniqueName(result, seen, c0.text)

proc collectStrings(root: Node): seq[string] =
  ## String leaf payloads in document order (generic candidates for
  ## a string leaf).
  var seen = initTable[string, bool]()
  for n in root.descendants:
    if n.kind == String and n.text.len > 0 and
        not seen.getOrDefault(n.text):
      seen[n.text] = true
      result.add n.text

proc fuzzyScore(text, filter: string): int =
  ## -1 no match; else exact > prefix > substring > subsequence.
  if filter.len == 0: return 0
  let t = text.toLowerAscii
  let f = filter.toLowerAscii
  if t == f: return 1000
  if t.startsWith(f): return 700 - (t.len - f.len)
  let at = t.find(f)
  if at >= 0: return 400 - at
  var ti = 0
  var gaps = 0
  var last = -2
  for fc in f:
    var found = false
    while ti < t.len:
      if t[ti] == fc:
        found = true
        if last >= 0: gaps += ti - last - 1
        last = ti
        inc ti
        break
      inc ti
    if not found: return -1
  200 - gaps - (t.len - f.len)

proc complFilterText(it: CompletionItem): string =
  if it.filterText.len > 0: it.filterText else: it.label

proc complKindBoost(slot: SlotKind; kind: CompletionKind): int =
  ## Context beats match quality across kinds: in a type slot every
  ## type outranks every non-type; on a pending line forms first.
  case slot
  of skType:
    if kind == ckType: 10000 else: 0
  of skStatement:
    if kind == ckForm: 10000 else: 0
  else:
    0

type ComplScored = tuple[score, ord: int, item: CompletionItem]

proc complRefilter(s: TreeEditorState) =
  var scored: seq[ComplScored] = @[]
  for i, it in s.complAll:
    let ms = fuzzyScore(complFilterText(it), s.complFilter)
    if ms < 0: continue
    scored.add (it.boost + complKindBoost(s.complSlot, it.kind) + ms,
      i, it)
  scored.sort(proc(a, b: ComplScored): int =
    if a.score != b.score: cmp(b.score, a.score) else: cmp(a.ord, b.ord))
  s.complItems = @[]
  for sc in scored:
    s.complItems.add sc.item
  s.complSelected = clamp(s.complSelected, 0, max(0, s.complItems.len - 1))

proc trialParseOk(s: TreeEditorState; source: string): bool =
  ## Parse + validate a trial source without touching the editor.
  var res: ParseResult
  try:
    res = callParse(s.driver, ParseInput(path: s.path, source: source,
      stage: Parse, limits: s.limits))
  except CatchableError:
    return false
  if res.tree.isNil or res.hasErrors: return false
  try:
    discard makeCursor(s.driver, res.tree)
  except CatchableError:
    return false
  true

proc complCacheKey(s: TreeEditorState; idx: seq[int]; what,
                     key: string): string =
  ## Trial results are cached per (version, anchor) in the state
  ## table; the version stamp in the key invalidates them on edit.
  $s.version & "|" & indicesKey(idx) & "|" & what & "|" & key

proc trialTagOk(s: TreeEditorState; idx: seq[int]; tag, label: string): bool =
  ## True when setting tag on the compound at idx keeps the tree
  ## valid (tree-copy trial) and, in splice mode, the rendered
  ## replacement spliced into the display still parses with the
  ## label as its first word (the accept path splices only the word).
  let key = s.complCacheKey(idx, "tag", tag & "|" & label)
  if s.complTrialCache.hasKey(key):
    return s.complTrialCache[key]
  var ok = false
  let copy = deepCopy(s.cursor.rootNode)
  try:
    let cur = makeCursor(s.driver, copy)
    if cur.gotoIndices(idx):
      cur.setTag(tag)
      ok = true
  except CatchableError:
    ok = false
  if ok and s.spliceMode:
    let nodeCopy = nodeAtIndices(copy, idx)
    var rendered = ""
    try:
      rendered = callRender(s.driver, nodeCopy)
    except CatchableError:
      rendered = ""
    if rendered.len == 0 or firstIdentWord(rendered) != label:
      ok = false
    else:
      let sp = s.spanForIndices(idx)
      ok = s.trialParseOk(spliceSpanText(s.displayText, sp, rendered))
  s.complTrialCache[key] = ok
  result = ok

proc trialLeafCheapOk(s: TreeEditorState; idx: seq[int];
                      payload: string): bool =
  ## Tree-copy replaceText trial for a leaf-token candidate.
  let copy = deepCopy(s.cursor.rootNode)
  try:
    let cur = makeCursor(s.driver, copy)
    if not cur.gotoIndices(idx): return false
    cur.replaceText(payload)
    result = true
  except CatchableError:
    discard

proc trialSpliceOk(s: TreeEditorState; a, b: int;
                   replacement: string): bool =
  ## Display-range trial: replace runes [a, b) and try to parse.
  let b0 = s.byteOffsetOfRune(a)
  let b1 = s.byteOffsetOfRune(b)
  s.trialParseOk(s.displayText[0 ..< b0] & replacement &
    s.displayText[b1 ..< s.displayText.len])

proc pendingFormSource(s: TreeEditorState; item: CompletionItem): string =
  ## The display text with the pending line replaced by the form's
  ## snippet (continuation lines prefixed with the line's indent).
  let ins = if item.insertText.len > 0: item.insertText else: item.label
  let ls = lineStartByteOf(s.displayText, s.pendingBytePos)
  let indent = s.displayText[ls ..< s.pendingBytePos]
  var lines = ins.split("\n")
  for i in 1 ..< lines.len:
    lines[i] = indent & lines[i]
  let joined = lines.join("\n")
  let b1 = s.pendingBytePos + runeStringOf(s.pendingText).len
  result = s.displayText[0 ..< s.pendingBytePos] & joined &
    s.displayText[b1 ..< s.displayText.len]

proc byteToRuneOffset(text: string; bytePos: int): int =
  result = 0
  var b = 0
  for ch in text.runes:
    if b >= bytePos: break
    b += ch.toUTF8.len
    inc result

type ComplBuild = tuple[ctx: CompletionContext, idx: seq[int], a, b: int]

proc buildComplContext(s: TreeEditorState): ComplBuild =
  ## The completion context for the current caret: pending line,
  ## tag stop, empty bracket gap, or leaf token. Driver slotOf
  ## refines the slot except for editor-determined statement/tag.
  s.ensureCache()
  var ctx: CompletionContext
  ctx.driverName = if s.driver.isNil: "" else: s.driver.name
  ctx.source = s.displayText
  let root = s.cursor.rootNode
  if s.pending:
    var idx = s.pendingSavedIdx
    while idx.len > 0:
      let n = nodeAtIndices(root, idx)
      if not n.isNil and n.nodeType == "stmts": break
      idx.setLen(idx.len - 1)
    ctx.slot = skStatement
    ctx.caretIdx = idx
    ctx.trail = s.trailTo(idx)
    ctx.childIndex = -1
    ctx.leafKind = Compound
    ctx.nodeType = if ctx.trail.len > 0: ctx.trail[^1].nodeType else: ""
    ctx.query = runeStringOf(s.pendingText)
    let startOff = byteToRuneOffset(s.displayText, s.pendingBytePos)
    result = (ctx, idx, startOff, startOff + s.pendingText.len)
  elif s.onTag:
    ctx.slot = skTag
    ctx.caretIdx = s.caretIdx
    ctx.trail = s.trailTo(s.caretIdx)
    if ctx.trail.len > 0:
      ctx.nodeType = ctx.trail[^1].nodeType
    if ctx.trail.len > 1:
      ctx.parentType = ctx.trail[^2].nodeType
    ctx.childIndex = if s.caretIdx.len > 0: s.caretIdx[^1] else: -1
    ctx.leafKind = Compound
    ctx.leafText = s.tagAtCaret()
    ctx.query = ctx.leafText
    var a = 0
    var b = 0
    let stop = s.tagStopAt(s.caretIdx)
    if stop.isSome:
      a = s.lineStarts[stop.get.seg.line] + stop.get.seg.c0
      b = s.lineStarts[stop.get.seg.line] + stop.get.seg.c1
    result = (ctx, s.caretIdx, a, b)
  elif s.inBracketGap():
    ctx.slot = skExpr
    ctx.caretIdx = s.caretIdx
    ctx.trail = s.trailTo(s.caretIdx)
    if ctx.trail.len > 0:
      ctx.nodeType = ctx.trail[^1].nodeType
    if ctx.trail.len > 1:
      ctx.parentType = ctx.trail[^2].nodeType
    ctx.childIndex = -1
    let node = s.caretNode()
    if not node.isNil:
      ctx.leafKind = node.kind
      ctx.leafText = node.text
    ctx.slot = callSlotOf(s.driver, ctx)
    let caret = s.caretDisplayOffset()
    result = (ctx, s.caretIdx, caret, caret)
  else:
    let node = s.caretNode()
    ctx.slot = skExpr
    ctx.caretIdx = s.caretIdx
    ctx.trail = s.trailTo(s.caretIdx)
    if ctx.trail.len > 1:
      ctx.parentType = ctx.trail[^2].nodeType
    if not node.isNil:
      ctx.nodeType = node.nodeType
      ctx.field = node.field
      ctx.leafKind = node.kind
      ctx.leafText = if node.kind in {Int, UInt, Float}:
        runeStringOf(s.caretLeafRunes()) else: node.text
    elif ctx.trail.len > 0:
      ctx.nodeType = ctx.trail[^1].nodeType
    ctx.childIndex = if s.caretIdx.len > 0: s.caretIdx[^1] else: -1
    ctx.query = ctx.leafText
    ctx.slot = callSlotOf(s.driver, ctx)
    var a = 0
    var b = 0
    let segs = s.segments.getOrDefault(indicesKey(s.caretIdx))
    if segs.len > 0:
      let (rs, re) = s.segRangeOffset(segs)
      a = rs
      b = re
    result = (ctx, s.caretIdx, a, b)

proc openCompletionInner(s: TreeEditorState; initialFilter: string): bool =
  ## Builds, trial-validates and ranks the candidate list for the
  ## current caret. Returns false (with a message) when nothing is
  ## offerable here.
  if s.complActive: return true
  if s.inComment() and not s.pending:
    # Comment text is plain editable text (typing works there);
    # completion would only quote-wrap it. Tags are never comments.
    s.message = "no completions in comments"
    return false
  if s.complTrialCache.len > 512:
    s.complTrialCache = initTable[string, bool]()
  s.ensureCache()
  let build = s.buildComplContext()
  let ctx = build.ctx
  var items: seq[CompletionItem] = @[]
  for it in callComplete(s.driver, ctx):
    items.add it
  let root = s.cursor.rootNode
  case ctx.slot
  of skTag:
    if not s.driver.isNil and not s.driver.schema.isNil:
      var specs: seq[NodeSpec] = @[]
      try:
        specs = s.driver.schema()
      except CatchableError:
        specs = @[]
      let (tags, _) = specTags(specs)
      for t in tags:
        if t.len > 0:
          items.add CompletionItem(label: t, kind: ckTag, detail: "keyword",
            caretOffset: -1, tag: t)
  of skType:
    for tn in collectTypeNames(root):
      items.add CompletionItem(label: tn, kind: ckType, detail: "type",
        caretOffset: -1, boost: 80)
    for nm in collectDefNames(root):
      items.add CompletionItem(label: nm, kind: ckName, detail: "name",
        caretOffset: -1, boost: 10)
  of skName, skExpr:
    if ctx.childIndex >= 0 and ctx.leafKind == String:
      for st in collectStrings(root):
        if st != ctx.leafText:
          items.add CompletionItem(label: st, kind: ckName,
            detail: "string", caretOffset: -1, boost: 20)
    elif ctx.childIndex >= 0:
      for nm in collectDefNames(root):
        if nm != ctx.leafText:
          items.add CompletionItem(label: nm, kind: ckName,
            detail: "name", caretOffset: -1, boost: 20)
    else:
      # Bracket gap: names and types to insert between the brackets.
      for nm in collectDefNames(root):
        items.add CompletionItem(label: nm, kind: ckName, detail: "name",
          caretOffset: -1, boost: 20)
      for tn in collectTypeNames(root):
        items.add CompletionItem(label: tn, kind: ckType, detail: "type",
          caretOffset: -1, boost: 15)
  of skStatement:
    for nm in collectDefNames(root):
      items.add CompletionItem(label: nm, kind: ckName, detail: "name",
        insertText: nm, caretOffset: -1, boost: 5)
  var seen = initTable[string, bool]()
  var dedup: seq[CompletionItem] = @[]
  for it in items:
    let k = $it.kind & "|" & it.label & "|" & it.tag & "|" & it.insertText
    if not seen.getOrDefault(k):
      seen[k] = true
      dedup.add it
  s.complIdx = build.idx
  s.complRange = (build.a, build.b)
  s.complSlot = ctx.slot
  let isGap = ctx.slot == skExpr and ctx.childIndex < 0 and
    not s.pending and not s.onTag
  let isOperatorCtx = ctx.parentType in ["infix", "prefix", "postfix"] and
    ctx.childIndex == 0
  var kept: seq[CompletionItem] = @[]
  for it in dedup:
    let payload = if it.insertText.len > 0: it.insertText else: it.label
    var ok = false
    case it.kind
    of ckTag:
      ok = s.trialTagOk(build.idx, it.tag, it.label)
    of ckForm:
      if ctx.slot == skStatement:
        let key = s.complCacheKey(build.idx, "form", it.label)
        if s.complTrialCache.hasKey(key):
          ok = s.complTrialCache[key]
        else:
          ok = s.trialParseOk(s.pendingFormSource(it))
          s.complTrialCache[key] = ok
    else:
      if isGap:
        ok = s.trialSpliceOk(build.a, build.a, payload)
      elif it.insertText.len > 0 and it.insertText != it.label:
        ok = s.trialSpliceOk(build.a, build.b, payload)
      else:
        ok = s.trialLeafCheapOk(build.idx, payload)
        if ok and isOperatorCtx:
          ok = s.trialSpliceOk(build.a, build.b, payload)
    if ok:
      kept.add it
  if kept.len == 0:
    s.message = "no completions here"
    s.complIdx = @[]
    s.complRange = (0, 0)
    return false
  s.complAll = kept
  s.complActive = true
  s.complFilter = initialFilter
  s.complSelected = 0
  s.complNavigated = false
  s.complRefilter()
  if ctx.slot == skStatement and s.pending and initialFilter.len > 0:
    s.insertPendingText(initialFilter)
  s.message = ""
  result = true

proc openCompletion(s: TreeEditorState; initialFilter: string): bool {.gcsafe.} =
  {.cast(gcsafe).}:
    result = s.openCompletionInner(initialFilter)

proc acceptPendingForm(s: TreeEditorState; item: CompletionItem;
                       frame: int): string =
  ## Replaces the pending line with a form snippet: parses the
  ## result, commits it like tryMaterialize, and lands the caret at
  ## the snippet's caret offset (its placeholder).
  let newDisplay = s.pendingFormSource(item)
  var res: ParseResult
  try:
    res = callParse(s.driver, ParseInput(path: s.path, source: newDisplay,
      stage: Parse, limits: s.limits))
  except CatchableError:
    return "form rejected: result does not parse"
  if res.tree.isNil or res.hasErrors:
    return "form rejected: result does not parse"
  try:
    discard makeCursor(s.driver, res.tree)
  except CatchableError:
    return "form rejected: result does not parse"
  let ins = if item.insertText.len > 0: item.insertText else: item.label
  let startOff = byteToRuneOffset(s.displayText, s.pendingBytePos)
  let caretOff = startOff + (if item.caretOffset >= 0: item.caretOffset
    else: ins.toRunes.len)
  s.cursor.root = res.tree
  s.cursor.path = @[res.tree]
  s.displayText = newDisplay
  s.pending = false
  s.pendingText = @[]
  s.markActive = false
  s.mouseAnchor = false
  inc s.version
  s.ensureCache()
  let (ln, bc) = s.offsetToLineByteCol(caretOff)
  discard s.gotoRenderedPoint(ln, bc)
  # Land with the placeholder token selected, so typing replaces
  # it outright instead of needing a kill first (a kill may also
  # succeed where the placeholder is deletable, e.g. a proc name).
  if not s.onTag and s.caretInNode == 0:
    discard s.selectCaretLeafToken()
  s.recordHistory()
  result = ""

proc acceptSelectedCompletion(s: TreeEditorState; frame: int): string =
  ## Applies the selected candidate as one validated edit (one
  ## history revision) and closes the popup.
  if not s.complActive or s.complItems.len == 0:
    return "no completion selected"
  let item = s.complItems[clamp(s.complSelected, 0, s.complItems.len - 1)]
  let idx = s.complIdx
  let (ra, rb) = s.complRange
  s.closeCompletion()
  case item.kind
  of ckTag:
    discard s.cursor.gotoIndices(idx)
    let r = s.structuralEdit(frame,
      proc(c: Cursor) = c.setTag(item.tag), skTagText, item.label)
    if r.ok:
      s.caretIdx = idx
      s.onTag = true
      s.caretInNode = item.label.toRunes.len
      s.selIdx = @[]
      s.selActive = false
      s.markActive = false
      s.mouseAnchor = false
      s.message = ""
    result = if r.ok: "" else: r.msg
  of ckForm:
    result = s.acceptPendingForm(item, frame)
  else:
    var ins = if item.insertText.len > 0: item.insertText else: item.label
    let anchor = nodeAtIndices(s.cursor.rootNode, idx)
    if not anchor.isNil and anchor.kind == String and not s.inComment():
      let q = $chr(34)
      let bs = $chr(92)
      ins = q & ins.replace(bs, bs & bs).replace(q, bs & q) & q
    result = s.applyDisplayRange(ra, rb, ins, frame, false)
    if result.len == 0 and item.caretOffset >= 0:
      let (ln, bc) = s.offsetToLineByteCol(ra + item.caretOffset)
      discard s.gotoRenderedPoint(ln, bc)
      if not s.onTag and s.caretInNode == 0:
        discard s.selectCaretLeafToken()

proc processCompletionKey(s: TreeEditorState; stroke: KeyEvent;
                         frame: int): tuple[handled: bool, msg: string] =
  ## Keys while the popup is open; see the section header. Returns
  ## handled=false to let the key fall through after closing.
  if not s.complActive: return (false, "")
  if stroke.kind == Letter and stroke.ch in ['n', 'p'] and
      (stroke.ctrl xor stroke.alt):
    # C-M-n/C-M-p (both modifiers) keep their list-motion meaning.
    if s.complItems.len > 0:
      let dir = if stroke.ch == 'n': 1 else: -1
      s.complNavigated = true
      s.complSelected = (s.complSelected + dir) mod s.complItems.len
      if s.complSelected < 0:
        s.complSelected += s.complItems.len
    return (true, "")
  let isBackspace = stroke.kind == Backspace or
    (stroke.kind == Letter and stroke.ch == 'h' and stroke.ctrl and
     not stroke.alt)
  let isCancel = stroke.kind == Escape or
    (stroke.kind == Letter and stroke.ch == 'g' and stroke.ctrl and
     not stroke.alt)
  if isBackspace:
    if s.complFilter.len > 0:
      let rs = s.complFilter.toRunes()
      s.complFilter = runeStringOf(rs[0 ..< rs.len - 1])
      if s.complSlot == skStatement and s.pending and
          s.pendingText.len > 0:
        s.backspacePending()
      s.complSelected = 0
      s.complNavigated = false
      s.complRefilter()
      return (true, "")
    s.closeCompletion()
    return (false, "")
  if isCancel:
    let wasPending = s.pending
    s.closeCompletion()
    # On a pending line Escape also cancels the line itself.
    if wasPending: return (false, "")
    return (true, "")
  case stroke.kind
  of Text:
    if not stroke.ctrl and not stroke.alt:
      s.complFilter &= stroke.text
      if s.complSlot == skStatement and s.pending:
        s.insertPendingText(stroke.text)
      s.complSelected = 0
      s.complNavigated = false
      s.complRefilter()
      return (true, "")
    s.closeCompletion()
    return (false, "")
  of Tab:
    if s.complItems.len > 0:
      return (true, s.acceptSelectedCompletion(frame))
    s.closeCompletion()
    return (true, "")
  of Enter:
    if s.complSlot != skStatement or s.complNavigated:
      if s.complItems.len > 0:
        return (true, s.acceptSelectedCompletion(frame))
      s.closeCompletion()
      return (true, "")
    # Pending line, no navigation: Enter keeps its meaning
    # (materialize the line as typed; the filter already mirrors
    # into the pending text).
    s.closeCompletion()
    return (false, "")
  of Letter:
    if stroke.ch == '/' and (stroke.ctrl or stroke.alt):
      if s.complItems.len > 0:
        return (true, s.acceptSelectedCompletion(frame))
      s.closeCompletion()
      return (true, "")
    s.closeCompletion()
    return (false, "")
  else:
    s.closeCompletion()
    return (false, "")

proc classifyHistoryInput(s: TreeEditorState; stroke: KeyEvent): HistoryInput =
  if s.pending or s.selActive or s.markActive or stroke.alt:
    return HistorySeparate
  case stroke.kind
  of Text: HistoryTyping
  of Backspace: HistoryBackspace
  of Delete: HistoryDelete
  of Letter:
    if stroke.ctrl and stroke.ch == 'h': HistoryBackspace
    elif stroke.ctrl and stroke.ch == 'd': HistoryDelete
    else: HistorySeparate
  else: HistorySeparate

proc beginHistoryInput(s: TreeEditorState; stroke: KeyEvent) =
  let h = s.cursor.history
  if h.isNil: return
  s.historyInput = s.classifyHistoryInput(stroke)
  if s.historyInput == HistorySeparate:
    s.endHistoryGroup()
  elif s.lastHistoryInput != HistorySeparate:
    let view = s.revisionViews[h.current]
    if view.caret != s.caretIdx or view.offset != s.caretInNode or
        view.gap != s.caretGap:
      s.endHistoryGroup()

proc processKeys(ui: var WidgetUi; s: TreeEditorState):
    tuple[moved, changed: bool, rejected: string] =
  ## Single-mode editing, like a regular text editor: the caret always
  ## sits in a leaf and typing/deleting acts there (validated); motions
  ## move the caret through the text, hopping leaves at edges. Alt+arrows
  ## grow/shrink/move the structural selection the pill outlines, and
  ## structural ops (Ctrl+Alt+D/N/P, Delete on a compound selection)
  ## act on that selection. Rejected edits set `rejected` and flash.
  let frame = ui.gui.frameIndex
  let beforeKey = indicesKey(s.caretIdx) & "|" & $s.caretInNode &
    "|" & indicesKey(s.selIdx) & "|" & $s.selActive &
    "|" & $s.pending & "|" & $s.version
  template note(msg: string) =
    if msg.len > 0: result.rejected = sanitizeMsg(msg)
    else: result.changed = true
  template noteOp(r: tuple[ok: bool, msg: string]) =
    if r.ok: result.changed = true
    else: result.rejected = sanitizeMsg(r.msg)
  for stroke in ui.input.keys:
    # SDL emits a letter key before its text event for ordinary typing.
    if stroke.kind != Letter or stroke.ctrl or stroke.alt:
      s.beginHistoryInput(stroke)
    let ck = s.processCompletionKey(stroke, frame)
    if ck.handled:
      if ck.msg.len > 0: result.rejected = sanitizeMsg(ck.msg)
      else: result.changed = true
      continue
    if s.pending and not s.complActive and stroke.kind == Text and
        not stroke.ctrl and not stroke.alt:
      # The first character of a fresh pending line opens form
      # completion: it filters the forms (mirrored into the pending
      # text) instead of merely extending the line.
      let trs = stroke.text.toRunes()
      if trs.len == 1 and isWordRune(trs[0]) and s.pendingText.len == 0:
        if s.openCompletion(stroke.text):
          result.changed = true
          continue
    if s.pending and not s.complActive and stroke.kind == Letter and
        stroke.ch == '/' and (stroke.ctrl or stroke.alt):
      # Open form completion on the pending line before
      # processPendingKey gets a chance to discard the empty line.
      if s.openCompletion(""):
        result.changed = true
        continue
    let pk = s.processPendingKey(stroke, frame)
    if pk.handled:
      if pk.msg.len > 0: result.rejected = pk.msg else: result.changed = true
      continue
    case stroke.kind
    of Letter:
      if stroke.ctrl and stroke.alt:
        ## Emacs list motions: C-M-u backward-up, C-M-d down-list,
        ## C-M-n/p next/previous list. Shift variants keep the
        ## structural edit ops (duplicate/swap) on the same letters.
        case stroke.ch
        of 'f':
          if not stroke.shift: discard s.siblingSel(1, false)
        of 'b':
          if not stroke.shift: discard s.siblingSel(-1, false)
        of 'u':
          if not stroke.shift: discard s.expandSel()
        of 'd':
          if stroke.shift:
            noteOp(s.structuralOnPill(frame,
              proc(c: Cursor) = c.duplicateCurrent(), skDuplicate))
          else:
            discard s.downList()
        of 'n':
          if stroke.shift:
            noteOp(s.structuralOnPill(frame,
              proc(c: Cursor) = c.swapWithNext(), skSwapNext))
          else:
            discard s.siblingSel(1, true)
        of 'p':
          if stroke.shift:
            noteOp(s.structuralOnPill(frame,
              proc(c: Cursor) = c.swapWithPrev(), skSwapPrev))
          else:
            discard s.siblingSel(-1, true)
        else: discard
      elif stroke.ctrl:
        case stroke.ch
        of 'f': discard s.moveChar(1)
        of 'b': discard s.moveChar(-1)
        of 'n': s.moveLineBy(1)
        of 'p': s.moveLineBy(-1)
        of 'a': s.moveToLineStartEnd(false)
        of 'e': s.moveToLineStartEnd(true)
        of 'h':
          let (ra, rb, rActive) = s.regionRange()
          if rActive and rb > ra:
            note(s.killRegion(frame))
          elif s.selActive and not s.pillNode().isNil and
              s.pillNode().kind == Compound:
            noteOp(s.deletePillNode(frame))
          else:
            note(s.deleteCharLeft(frame))
        of 'd':
          let (ra, rb, rActive) = s.regionRange()
          if rActive and rb > ra:
            note(s.killRegion(frame))
          elif s.selActive and not s.pillNode().isNil and
              s.pillNode().kind == Compound:
            noteOp(s.deletePillNode(frame))
          else:
            note(s.deleteCharRight(frame))
        of 'k':
          let (ra, rb, rActive) = s.regionRange()
          if rActive and rb > ra:
            note(s.killRegion(frame))
          elif s.selActive and not s.pillNode().isNil and
              s.pillNode().kind == Compound:
            note(s.killSubtree(frame))
          else:
            note(s.killToLineEnd(frame))
        of 'u':
          let (ra, rb, rActive) = s.regionRange()
          if rActive and rb > ra:
            note(s.killRegion(frame))
          elif s.selActive and not s.pillNode().isNil and
              s.pillNode().kind == Compound:
            note(s.killSubtree(frame))
          else:
            note(s.killToLineStart(frame))
        of 'w':
          let (ra, rb, rActive) = s.regionRange()
          if rActive and rb > ra:
            note(s.killRegion(frame))
          elif s.selActive and not s.pillNode().isNil and
              s.pillNode().kind == Compound:
            note(s.killSubtree(frame))
          else:
            note(s.killWord(frame, -1))
        of 't':
          note(s.transposeChars(frame))
        of 'j':
          note(s.enterKey(frame))
        of 'v':
          s.moveLineBy(10)
        of ' ', '@':
          s.markOffset = s.caretDisplayOffset()
          s.markActive = true
          s.mouseAnchor = false
        of 'y':
          note(s.yankSubtree(frame))
        of 'o':
          note(s.openLine(frame, above = true))
        of 'g':
          s.selIdx = @[]; s.selActive = false
        of '/':
          if s.openCompletion(""):
            result.changed = true
          else:
            result.rejected = sanitizeMsg(s.message)
        else: discard
      elif stroke.alt:
        case stroke.ch
        of 'b': discard s.moveWord(-1)
        of 'f': discard s.moveWord(1)
        of 'd':
          note(s.killWord(frame, 1))
        of 'v':
          s.moveLineBy(-10)
        of '\\':
          note(s.deleteHorizontalSpace(frame))
        of 'o':
          note(s.openLine(frame, above = false))
        of ',':
          if stroke.shift:
            let stops = s.visibleLeafStops()
            if stops.len > 0:
              s.syncCaretTo(stops[0].idx, 0)
        of '.':
          if stroke.shift:
            let stops = s.visibleLeafStops()
            if stops.len > 0:
              s.syncCaretTo(stops[^1].idx, textRuneLen(stops[^1].node))
        of '/':
          if s.openCompletion(""):
            result.changed = true
          else:
            result.rejected = sanitizeMsg(s.message)
        else: discard
      else: discard
    of Text:
      let typed = stroke.text.replace("\n", " ").replace("\r", "")
      let (ra, rb, rActive) = s.regionRange()
      if rActive and rb > ra:
        note(s.applyDisplayRange(ra, rb, typed, frame, false))
      elif s.onTag:
        # Typing on a keyword tag searches its replacements.
        if s.openCompletion(typed):
          result.changed = true
        else:
          result.rejected = sanitizeMsg(s.message)
      else:
        note(s.insertAtCaret(typed, frame))
    of Enter:
      note(s.enterKey(frame))
    of Escape:
      s.selIdx = @[]; s.selActive = false
    of Left:
      if stroke.ctrl:
        discard s.moveWord(-1)
      elif stroke.alt:
        discard s.siblingSel(-1, false)
      else:
        discard s.moveChar(-1)
    of Right:
      if stroke.ctrl:
        discard s.moveWord(1)
      elif stroke.alt:
        discard s.siblingSel(1, false)
      else:
        discard s.moveChar(1)
    of Up:
      if stroke.alt and stroke.shift:
        note(s.moveLine(frame, -1))
      elif stroke.alt:
        discard s.expandSel()
      else:
        s.moveLineBy(-1)
    of Down:
      if stroke.alt and stroke.shift:
        note(s.moveLine(frame, 1))
      elif stroke.alt and stroke.ctrl:
        discard s.downList()
      elif stroke.alt:
        discard s.shrinkSel()
      else:
        s.moveLineBy(1)
    of Home:
      if stroke.ctrl:
        let stops = s.visibleLeafStops()
        if stops.len > 0:
          s.syncCaretTo(stops[0].idx, 0)
      elif stroke.alt:
        discard s.cursor.gotoIndices(s.pillIndices())
        if s.cursor.firstSibling():
          s.selIdx = @[]; s.selActive = false
          s.caretIdx = s.firstVisibleStopOf(s.cursorIndices())
          s.caretInNode = 0
          s.goalCol = -1
      else:
        s.moveToLineStartEnd(false)
    of End:
      if stroke.ctrl:
        let stops = s.visibleLeafStops()
        if stops.len > 0:
          s.syncCaretTo(stops[^1].idx, textRuneLen(stops[^1].node))
      elif stroke.alt:
        discard s.cursor.gotoIndices(s.pillIndices())
        if s.cursor.lastSibling():
          s.selIdx = @[]; s.selActive = false
          s.caretIdx = s.firstVisibleStopOf(s.cursorIndices())
          s.caretInNode = 0
          s.goalCol = -1
      else:
        s.moveToLineStartEnd(true)
    of PageUp: s.moveLineBy(-10)
    of PageDown: s.moveLineBy(10)
    of Backspace:
      let (ra, rb, rActive) = s.regionRange()
      if rActive and rb > ra:
        note(s.killRegion(frame))
      elif s.selActive and not s.pillNode().isNil and
          s.pillNode().kind == Compound:
        noteOp(s.deletePillNode(frame))
      elif stroke.alt:
        note(s.killWord(frame, -1))
      else:
        note(s.deleteCharLeft(frame))
    of Delete:
      let (ra, rb, rActive) = s.regionRange()
      if rActive and rb > ra:
        note(s.killRegion(frame))
      elif s.selActive and not s.pillNode().isNil and
          s.pillNode().kind == Compound:
        noteOp(s.deletePillNode(frame))
      elif stroke.alt:
        note(s.killWord(frame, 1))
      else:
        note(s.deleteCharRight(frame))
    of Tab:
      # Tab accepts a completion when the popup is open (handled
      # earlier); otherwise it (re)opens completion here. Focus
      # traversal only reaches this widget when focus stayed put.
      note(if s.openCompletion(""): "" else: s.message)
    else: discard
  let afterKey = indicesKey(s.caretIdx) & "|" & $s.caretInNode &
    "|" & indicesKey(s.selIdx) & "|" & $s.selActive &
    "|" & $s.pending & "|" & $s.version
  if result.rejected.len == 0 and
      (result.changed or afterKey != beforeKey):
    s.message = ""

proc ensureVisible(s: TreeEditorState; shownRows: int) =
  if shownRows <= 0 or s.lines.len == 0: return
  var target = 0
  let segs = s.segments.getOrDefault(indicesKey(s.pillIndices()))
  if segs.len > 0:
    target = segs[0].line
  elif not s.selActive:
    target = s.caretRenderedPos().line
  if target < s.scrollLine:
    s.scrollLine = target
  elif target >= s.scrollLine + shownRows:
    s.scrollLine = target - shownRows + 1
  s.scrollLine = clamp(s.scrollLine, 0, max(0, s.lines.len - shownRows))

proc findIndices(root, target: Node; cur: seq[int]; res: var seq[int]): bool =
  if sameNode(root, target):
    res = cur
    return true
  for i, c in root.children:
    if findIndices(c, target, cur & i, res): return true
  false

proc gotoRenderedPoint*(s: TreeEditorState; line, byteCol: int): bool {.gcsafe.} =
  ## Moves the caret to the leaf at a rendered-text point (0-based line,
  ## byte column), nearest stop when the point is between leaves.
  if s.isNil or s.cursor.isNil: return false
  s.ensureCache()
  if s.lines.len == 0: return false
  let ln = clamp(line, 0, s.lines.len - 1)
  let runeCol = byteColToRuneCol(s.lines[ln],
    clamp(byteCol, 0, s.lines[ln].len))
  let target = s.lineStarts[ln] + runeCol
  let ts = s.tagStopAtOffset(target)
  if ts.isSome:
    let (ts0, _) = s.segRangeOffset(@[ts.get.seg])
    s.syncCaretToTag(ts.get.idx,
      clamp(target - ts0, 0, ts.get.word.runeLen))
    discard s.cursor.gotoIndices(s.caretIdx)
    s.markActive = false
    s.mouseAnchor = false
    s.message = ""
    return true
  let (idx, node, inLeaf) = s.leafForOffset(target)
  if node.isNil: return false
  s.syncCaretTo(idx, inLeaf)
  if bracketGapAt(s, target):
    s.caretGap = target - s.caretBaseOffset()
  discard s.cursor.gotoIndices(s.caretIdx)
  s.markActive = false
  s.mouseAnchor = false
  s.message = ""
  result = true

proc cursorRuneOffset*(s: TreeEditorState): int =
  ## Rune offset of the caret in the rendered text (for find).
  if s.isNil or s.cursor.isNil: return 0
  s.ensureCache()
  let (line, col) = s.caretRenderedPos()
  if line < 0 or line >= s.lineStarts.len: return 0
  result = s.lineStarts[line] + col

proc caretFromPoint(ui: var WidgetUi; s: TreeEditorState; id: WidgetId;
                    point: Vec2): tuple[placed, moved: bool] =
  ## Places the caret at a widget-local pointer point (click/drag).
  let area = ui.gui.widgetBounds(id)
  if area.isNone or s.lines.len == 0: return (false, false)
  let line = clamp(s.scrollLine +
    int((point.y - area.get.y - treePadTop) / treeLineHeight),
    0, s.lines.len - 1)
  let runes = s.lineRunes[line]
  let targetX = max(0'f32, point.x - area.get.x - treePadX)
  var col = 0
  var best = high(float32)
  for c in 0 .. runes.len:
    let w = ui.font.textWidthRunes(runes[0 ..< c], treeFontSize)
    let d = abs(w - targetX)
    if d < best:
      best = d
      col = c
  let target = s.lineStarts[line] + col
  let ts = s.tagStopAtOffset(target)
  let (idx, node, inLeaf) = s.leafForOffset(target)
  if node.isNil and ts.isNone: return (false, false)
  let beforeIdx = s.caretIdx
  let beforeOff = s.caretInNode
  let beforeGap = s.caretGap
  let beforeSel = s.selIdx
  let beforeActive = s.selActive
  let beforeOnTag = s.onTag
  if ts.isSome:
    let (ts0, _) = s.segRangeOffset(@[ts.get.seg])
    s.syncCaretToTag(ts.get.idx,
      clamp(target - ts0, 0, ts.get.word.runeLen))
  else:
    s.syncCaretTo(idx, inLeaf)
    if bracketGapAt(s, target):
      s.caretGap = target - s.caretBaseOffset()
  discard s.cursor.gotoIndices(s.caretIdx)
  result = (true, beforeIdx != s.caretIdx or beforeOff != s.caretInNode or
    beforeGap != s.caretGap or beforeOnTag != s.onTag or
    beforeSel != s.selIdx or beforeActive != s.selActive)
  if result.moved:
    s.message = ""

proc handleClick(ui: var WidgetUi; s: TreeEditorState; id: WidgetId): bool =
  ## Click places the caret like a regular editor and anchors the
  ## mark there, so a following drag selects a region.
  let press = ui.input.pressed
  if press.isNone or not ui.over(id, press.get): return false
  s.closeCompletion()
  if s.pending:
    discard s.tryMaterialize()
    if s.pending: s.cancelPending()
  let placed = caretFromPoint(ui, s, id, press.get)
  if not placed.placed: return false
  # Anchor only: the region activates if the drag actually moves.
  s.markOffset = s.caretDisplayOffset()
  s.markActive = false
  s.mouseAnchor = true
  result = placed.moved

proc handleDrag(ui: var WidgetUi; s: TreeEditorState; id: WidgetId): bool =
  ## While the button is held after a click, move the caret with
  ## the pointer, extending the click-anchored region.
  if not s.mouseAnchor or not ui.input.held: return false
  if s.pending:
    discard s.tryMaterialize()
    if s.pending: s.cancelPending()
  let placed = caretFromPoint(ui, s, id, ui.input.pointer)
  result = placed.moved
  if result:
    s.markActive = true

# ------------------------------------------------------------------ paint

proc paintCompletionPopup(artist: Artist2D; bounds: Rect;
                          caretPos: Vec2;
                          items: seq[CompletionItem]; selected, rows: int;
                          panelW: float32; theme: WidgetTheme;
                          font: WidgetFont) =
  ## The completion popup: a panel under the caret line (above it
  ## when the widget bottom would clip it), selected row lit.
  if rows <= 0: return
  let rowH = 19'f32
  let panelH = rowH * rows.float32 + 6'f32
  var px = bounds.x + caretPos.x
  px = clamp(px, bounds.x + 2'f32,
    max(bounds.x + 2'f32, bounds.x + bounds.w - panelW - 2'f32))
  var py = bounds.y + caretPos.y + treeLineHeight + 2'f32
  if py + panelH > bounds.y + bounds.h - 2'f32:
    py = max(bounds.y + 2'f32, bounds.y + caretPos.y - panelH - 2'f32)
  artist.fillRect(rect(px, py, panelW, panelH), theme.field)
  artist.fillRect(rect(px, py, panelW, panelH),
    color(theme.accent.r, theme.accent.g, theme.accent.b, 0.16'f32))
  artist.fillRect(rect(px, py, panelW, 1'f32), theme.accent)
  artist.fillRect(rect(px, py + panelH - 1'f32, panelW, 1'f32),
    theme.accent)
  artist.fillRect(rect(px, py, 1'f32, panelH), theme.accent)
  artist.fillRect(rect(px + panelW - 1'f32, py, 1'f32, panelH),
    theme.accent)
  for i in 0 ..< rows:
    let it = items[i]
    let top = py + 3'f32 + i.float32 * rowH
    if i == selected:
      artist.fillRect(rect(px + 2'f32, top, panelW - 4'f32,
        rowH - 1'f32),
        color(theme.accent.r, theme.accent.g, theme.accent.b, 0.35'f32))
    if it.label.len > 0:
      font.drawWidgetRunes(artist, it.label.toRunes(),
        rect(px + 8'f32, top, max(0'f32, panelW - 16'f32), rowH),
        treeFontSize, theme.text)
    if it.detail.len > 0:
      let dw = font.textWidthRunes(it.detail.toRunes(), treeFontSize)
      font.drawWidgetRunes(artist, it.detail.toRunes(),
        rect(px + panelW - 8'f32 - dw, top, dw, rowH),
        treeFontSize, theme.muted)

proc captureColor(theme: WidgetTheme; capture: string): Color =
  ## Theme syntax palette first; a zero palette entry falls back to the
  ## built-in dark defaults below (heading/comment to accent/muted), so
  ## themes without syntax colors still highlight sensibly.
  proc pick(c: Color; fallback: Color): Color =
    if c.r == 0 and c.g == 0 and c.b == 0 and c.a == 0: fallback else: c
  let syn = theme.syntax
  case capture
  of "@string": pick(syn.string, color(0.9, 0.78, 0.42))
  of "@number": pick(syn.number, color(0.55, 0.85, 0.6))
  of "@constant": pick(syn.constant, color(0.72, 0.62, 1.0))
  of "@keyword": pick(syn.keyword, color(0.42, 0.74, 1.0))
  of "@property": pick(syn.property, color(0.96, 0.62, 0.45))
  of "@function": pick(syn.function, color(0.65, 0.78, 1.0))
  of "@variable": pick(syn.variable, color(0.78, 0.86, 0.96))
  of "@type": pick(syn.typ, color(0.45, 0.9, 0.85))
  of "@punctuation": pick(syn.punctuation, color(0.62, 0.68, 0.78))
  of "@operator": pick(syn.operator, color(0.85, 0.8, 0.95))
  of "@heading": pick(syn.heading, theme.accent)
  of "@comment": pick(syn.comment, theme.muted)
  else: theme.text

widget TreeEditor(ui: var WidgetUi, state: var TreeEditorState,
                            width = 640'f32, height = 0'f32, minRows = 6,
                            grow = 0'f32) -> WidgetNode {.Focusable.}:
  ## Renders `state`'s tree as source (via its driver's renderer) with a
  ## pill-shaped border around the cursor node's rendered extent.
  emits CursorMoved
  emits TreeChanged
  emits EditRejected
  let s = state
  s.ensureCache()
  let isFocused = focused(id)
  var changed = false
  var rejected = ""
  let beforeKey = indicesKey(s.caretIdx) & "|" & $s.caretInNode &
    "|" & (indicesKey(s.selIdx) & "|" & $s.selActive)
  if isFocused:
    let r = ui.processKeys(s)
    changed = r.changed
    rejected = r.rejected
    if ui.handleClick(s, id): s.endHistoryGroup()
    if ui.handleDrag(s, id): s.endHistoryGroup()
    if s.mouseAnchor and not ui.input.held:
      s.mouseAnchor = false
  else:
    s.endHistoryGroup()
    s.closeCompletion()
  ui.tabClaimed = isFocused and s.complActive
  let moved = indicesKey(s.caretIdx) & "|" & $s.caretInNode &
    "|" & (indicesKey(s.selIdx) & "|" & $s.selActive) != beforeKey
  let area = ui.gui.widgetBounds(id)
  var shownRows = max(1, minRows)
  if area.isSome:
    shownRows = max(1, int((area.get.h - 12'f32) / treeLineHeight))
  let wheel = ui.takeWheelOver(id)
  if wheel.y != 0:
    s.scrollLine = clamp(s.scrollLine - int(round(wheel.y * 2)), 0,
      max(0, s.lines.len - shownRows))
  s.ensureVisible(shownRows)
  if changed: emit TreeChanged(id: id)
  if moved:
    emit CursorMoved(id: id,
      path: pathStringFor(s.cursor.rootNode, s.pillIndices()))
  if rejected.len > 0: emit EditRejected(id: id, message: rejected)

  let theme = ui.theme
  let font = ui.font
  let snapRunes = s.lineRunes
  let snapRuns = s.runsByLine
  let snapScroll = s.scrollLine
  let snapLineStarts = s.lineStarts
  let (regA, regB, regActive) = s.regionRange()
  var snapSegs = s.segments.getOrDefault(indicesKey(s.pillIndices()))
  if s.onTag:
    # The pill hugs the keyword itself, not the whole compound.
    let ts = s.tagStopAt(s.caretIdx)
    if ts.isSome: snapSegs = @[ts.get.seg]
  var snapSegsPx: seq[PillSeg] = @[]
  if s.pending:
    snapSegsPx = @[PillSeg(line: s.pendingLine, x0: treePadX, x1: treePadX)]
  for seg in (if s.broken or s.pending: @[] else: snapSegs):
    if seg.line < 0 or seg.line >= snapRunes.len: continue
    let runes = snapRunes[seg.line]
    let c0 = clamp(seg.c0, 0, runes.len)
    let c1 = clamp(seg.c1, c0, runes.len)
    let x0 = treePadX + font.textWidthRunes(runes[0 ..< c0], treeFontSize)
    let x1 = treePadX + font.textWidthRunes(runes[0 ..< c1], treeFontSize)
    snapSegsPx.add PillSeg(line: seg.line, x0: x0, x1: max(x1, x0))
  let (caretLine, caretCol) =
    if s.pending: (s.pendingLine, s.pendingCaretCol())
    elif s.selActive: (-1, -1)
    else: s.caretRenderedPos()
  let frameNow = ui.gui.frameIndex
  let flashing = isFocused and frameNow - s.rejectFrame >= 0 and
    frameNow - s.rejectFrame <= 24
  # Animated highlight: the pill's per-line rects morph from the old
  # node's extents to the new node's (matched by line order from the
  # top; lines that appear grow from the previous line's edge, lines
  # that vanish collapse in place), and the caret damps to its spot
  # while growing in. animStep keeps this widget's region awake next
  # tick while either moves, and snaps instantly when animations are
  # disabled.
  let pillPaintRows = if area.isSome:
    max(1, int((area.get.h - 12'f32) / treeLineHeight))
  else:
    shownRows
  var pillTargetRects: seq[Rect] = @[]
  var pillFirstLine = snapScroll
  block:
    var firstSeg = true
    for seg in snapSegsPx:
      if seg.line < snapScroll or seg.line >= snapScroll + pillPaintRows:
        continue
      if firstSeg:
        pillFirstLine = seg.line
        firstSeg = false
      pillTargetRects.add rect(seg.x0,
        (seg.line - pillFirstLine).float32 * treeLineHeight,
        max(0'f32, seg.x1 - seg.x0), treeLineHeight)
  if not s.pillMorphInit:
    s.pillFromRects = pillTargetRects
    s.pillToRects = pillTargetRects
    s.pillCurRects = pillTargetRects
    s.pillMorph = initAnimated(1'f32, amDamp, rate = 18,
      epsilon = 0.005'f32)
    s.pillMorphInit = true
  elif pillTargetRects != s.pillToRects:
    var pureScroll = pillTargetRects.len == s.pillToRects.len and
      pillTargetRects.len > 0
    if pureScroll:
      let dy = pillTargetRects[0].y - s.pillToRects[0].y
      if dy == 0:
        pureScroll = false
      else:
        for i in 0 ..< pillTargetRects.len:
          let a = pillTargetRects[i]
          let b = s.pillToRects[i]
          if a.x != b.x or a.w != b.w or a.h != b.h or a.y - b.y != dy:
            pureScroll = false
            break
    if pureScroll:
      # Same extents, shifted by scrolling: ride the text, no morph.
      s.pillFromRects = pillTargetRects
      s.pillMorph.snapTo(1'f32)
    else:
      s.pillFromRects = s.pillCurRects
      s.pillMorph.snapValue(0'f32)
    s.pillToRects = pillTargetRects
  let morphT = ui.animStep(s.pillMorph, 1'f32)
  let snapMorphRects = morphPillRects(s.pillFromRects, s.pillToRects, morphT)
  s.pillCurRects = snapMorphRects
  var morphHash = 0
  for r in snapMorphRects:
    morphHash = hash((morphHash, int(r.x * 4), int(r.y * 4),
      int(r.w * 4), int(r.h * 4)))
  var caretTargetPos = vec2(treePadX, treePadTop)
  var caretTargetValid = false
  if caretLine >= snapScroll and caretLine < snapScroll + pillPaintRows and
      caretLine >= 0 and caretLine < snapRunes.len and caretCol >= 0:
    let crunes = snapRunes[caretLine]
    let cc = clamp(caretCol, 0, crunes.len)
    caretTargetPos = vec2(
      treePadX + font.textWidthRunes(crunes[0 ..< cc], treeFontSize),
      treePadTop + (caretLine - snapScroll).float32 * treeLineHeight)
    caretTargetValid = true
  var snapCaretPos = caretTargetPos
  var snapCaretGrow = 1'f32
  if caretTargetValid:
    if not s.caretAnimInit:
      s.caretPosAnim = initAnimated(caretTargetPos, amDamp, rate = 24,
        rateB = 48, epsilon = 0.25'f32)
      s.caretGrowAnim = initAnimated(0'f32, amSpring, stiffness = 320,
        damping = 36)
      s.caretAnimInit = true
    snapCaretPos = ui.animStep(s.caretPosAnim, caretTargetPos)
    snapCaretGrow = ui.animStep(s.caretGrowAnim, 1'f32)
  else:
    s.caretAnimInit = false
    s.caretPosAnim.snapTo(caretTargetPos)
    s.caretGrowAnim.snapTo(0'f32)
  let complSnapItems = if s.complActive: s.complItems else: @[]
  let complSnapSel = s.complSelected
  let complSnapFilter = s.complFilter
  let complRows = min(complSnapItems.len, 8)
  var complSnapW = 0'f32
  var complHash = 0
  for i in 0 ..< complRows:
    let it = complSnapItems[i]
    complHash = hash((complHash, it.label, it.detail, i == complSnapSel))
    complSnapW = max(complSnapW, font.textWidthRunes(
      (it.label & "  " & it.detail).toRunes(), treeFontSize))
  complSnapW += 20'f32
  complHash = hash((complHash, complSnapFilter))
  let command = CustomDraw(signature: hash((s.version, snapScroll, regA, regB,
      regActive, isFocused,
      flashing, caretLine, caretCol, snapSegsPx.len,
      indicesKey(s.pillIndices()), s.caretInNode, theme.accent.r,
      theme.danger.r, theme.syntax.string.r, theme.syntax.number.r,
      theme.syntax.constant.r, theme.syntax.keyword.r,
      theme.syntax.property.r, theme.syntax.function.r,
      theme.syntax.variable.r, theme.syntax.typ.r,
      theme.syntax.comment.r, theme.syntax.heading.r,
      theme.syntax.punctuation.r, theme.syntax.operator.r,
      morphHash,
      int(snapCaretPos.x * 8),
      int(snapCaretPos.y * 8), int(snapCaretGrow * 100),
      complHash, complSnapSel, complRows)),
    paint: proc(artist: Artist2D; bounds: Rect;
      options: DrawOptions) =
    let paintRows = max(1, int((bounds.h - 12'f32) / treeLineHeight))
    if snapMorphRects.len > 0:
      var mrects: seq[RectF] = @[]
      for r in snapMorphRects:
        mrects.add (r.x - pillPadX, r.y - pillPadY,
          r.x + r.w + pillPadX, r.y + r.h + pillPadY)
      let outline = outlineFromRects(mrects)
      if outline.len > 1:
        let lineOff = bounds.y + treePadTop +
          (pillFirstLine - snapScroll).float32 * treeLineHeight
        let ink = if flashing: theme.danger else: theme.accent
        # Absolute points for the outline shifted by (dx, dy), clamped
        # inside the widget and deduped (clamping long lines at the
        # right edge would otherwise stack up zero-length edges).
        proc absPts(dx, dy: float32): seq[Vec2] =
          for p in outline:
            let q = vec2(
              clamp(bounds.x + p.x + dx, bounds.x + 1'f32,
                bounds.x + bounds.w - 1'f32),
              clamp(lineOff + p.y + dy, bounds.y + 1'f32,
                bounds.y + bounds.h - 1'f32))
            if result.len == 0 or vecLen(q - result[^1]) > 0.01'f32:
              result.add q
          if result.len > 1 and vecLen(result[0] - result[^1]) <= 0.01'f32:
            result.setLen(result.len - 1)
        # Drop shadow under the band (so the selected expression
        # lifts off the field): a soft halo from a thick stroke,
        # then the darker cast offset by a few pixels. Text is
        # drawn after this, on top of fill and outline alike.
        artist.strokePolygon(absPts(1.5'f32, 2.5'f32),
          color(0, 0, 0, 0.16'f32), 5'f32)
        try:
          artist.fillPolygon(absPts(2'f32, 3'f32),
            color(0, 0, 0, 0.30'f32))
        except ValueError:
          discard  # a degenerate outline must never crash the editor
        let pts = absPts(0, 0)
        try:
          artist.fillPolygon(pts, color(ink.r, ink.g, ink.b, 0.20'f32))
        except ValueError:
          discard  # a degenerate outline must never crash the editor
        artist.strokePolygon(pts, ink, 2'f32)
    template drawSeg(c0, c1: int; inkCol: Color; runes: seq[Rune];
                     widths: seq[float32]; top: float32) =
      if c1 > c0:
        font.drawWidgetRunes(artist, runes[c0 ..< c1],
          rect(bounds.x + treePadX + widths[c0], top,
            max(0'f32, widths[c1] - widths[c0]), treeLineHeight),
          treeFontSize, inkCol)
    for row in 0 ..< paintRows:
      let ln = snapScroll + row
      if ln >= snapRunes.len: break
      let runes = snapRunes[ln]
      let top = bounds.y + treePadTop + row.float32 * treeLineHeight
      var widths = newSeq[float32](runes.len + 1)
      for i in 0 ..< runes.len:
        widths[i + 1] = font.textWidthRunes(runes[0 ..< i + 1], treeFontSize)
      if regActive and regB > regA and ln < snapLineStarts.len:
        let lsOff = snapLineStarts[ln]
        let rc0 = clamp(regA - lsOff, 0, runes.len)
        let rc1 = clamp(regB - lsOff, rc0, runes.len)
        if rc1 > rc0:
          artist.fillRect(rect(bounds.x + treePadX + widths[rc0], top,
            max(0'f32, widths[rc1] - widths[rc0]), treeLineHeight),
            color(theme.accent.r, theme.accent.g, theme.accent.b, 0.35'f32))
      var col = 0
      if ln < snapRuns.len:
        for run in snapRuns[ln]:
          let r0 = clamp(run.c0, 0, runes.len)
          let r1 = clamp(run.c1, r0, runes.len)
          if r0 > col: drawSeg(col, r0, theme.text, runes, widths, top)
          if r1 > r0:
            drawSeg(r0, r1, captureColor(theme, run.capture), runes, widths, top)
          col = max(col, r1)
      if col < runes.len: drawSeg(col, runes.len, theme.text, runes, widths, top)
      if ln == caretLine and caretCol >= 0 and snapCaretGrow > 0.01'f32:
        let grow = clamp(snapCaretGrow, 0'f32, 1.25'f32)
        let cx = bounds.x + snapCaretPos.x + 0.9'f32
        let midY = bounds.y + snapCaretPos.y + treeLineHeight / 2
        # Caret bar (dark halo, accent glow, white core) grown
        # around its centre by the spring - reads against the
        # field, the glyphs and the same-accent pill border.
        artist.fillRect(rect(cx - 2.25'f32 * grow,
          midY - (treeLineHeight - 2) * grow / 2, 4.5'f32 * grow,
          (treeLineHeight - 2) * grow), color(0, 0, 0, 0.45'f32))
        artist.fillRect(rect(cx - 1.75'f32 * grow,
          midY - (treeLineHeight - 4) * grow / 2, 3.5'f32 * grow,
          (treeLineHeight - 4) * grow),
          color(theme.accent.r, theme.accent.g, theme.accent.b, 0.45'f32))
        artist.fillRect(rect(cx - 1'f32 * grow,
          midY - (treeLineHeight - 4) * grow / 2, 2'f32 * grow,
          (treeLineHeight - 4) * grow), color(1, 1, 1, 0.95'f32))
    paintCompletionPopup(artist, bounds, snapCaretPos, complSnapItems, complSnapSel, complRows, complSnapW, theme, font))
  let boxHeight = if height > 0:
    height
  elif grow > 0:
    max(36'f32, treeLineHeight * minRows.float32 + 12)
  else:
    max(36'f32, treeLineHeight * clamp(s.lines.len, minRows, 40).float32 + 12)
  let node = ui.gui.build:
    box(id, id = id, width = px(width), height = px(boxHeight)):
      fill(theme.field)
      outline(ui.controlBorder(id))
      command
  if grow > 0:
    node.withSizing(grow = grow, limits = SizeLimits(min: 34'px))
  else:
    node
