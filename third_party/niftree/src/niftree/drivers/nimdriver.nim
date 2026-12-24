## Nim driver: phase A via the toolchain nifler (parse-stage NIF),
## phase B via `nim nif` (semchecked NIF). Both are subprocesses located
## in the Nim toolchain that owns the configured `nim` binary.

import std/[algorithm, hashes, os, sequtils, strutils, tables, times]
import ../[tree, driver, nifdecode, subprocess]
import ./nimrender

proc toolchainDirs(nimBinary: string): seq[string] =
  var dirs: seq[string] = @[]
  if nimBinary.len > 0 and isAbsolute(nimBinary):
    let binDir = parentDir(nimBinary)
    if binDir.endsWith("bin"):
      dirs.add parentDir(binDir)
    dirs.add binDir
  let root = getHomeDir() / ".choosenim" / "toolchains"
  if dirExists(root):
    for entry in walkDir(root):
      if entry.kind == pcDir:
        dirs.add entry.path
  proc verKey(d: string): (int, int, int) =
    var nums: seq[int] = @[]
    var cur = ""
    for c in splitFile(d).name:
      if c in Digits:
        cur.add c
      elif cur.len > 0:
        nums.add parseInt(cur)
        cur = ""
    if cur.len > 0: nums.add parseInt(cur)
    while nums.len < 3: nums.add 0
    result = (nums[0], nums[1], nums[2])
  dirs.sort(proc(a, b: string): int =
    let ka = verKey(a)
    let kb = verKey(b)
    if kb[0] != ka[0]:
      result = kb[0] - ka[0]
    elif kb[1] != ka[1]:
      result = kb[1] - ka[1]
    else:
      result = kb[2] - ka[2])
  discard dirs.deduplicate()
  result = dirs

proc findTool*(tool: string; nimBinary: string): string =
  ## Locates a toolchain companion binary (nifler, nifmake, nim) by version
  ## match, falling back to the newest toolchain, then to PATH lookup.
  result = tool
  let envName = "NIFTREE_" & tool.toUpperAscii
  if getEnv(envName).len > 0:
    result = getEnv(envName)
    return
  for d in toolchainDirs(nimBinary):
    for cand in [d / "bin" / tool, d / tool]:
      if fileExists(cand):
        result = cand
        return
  if nimBinary.len > 0:
    let sib = parentDir(nimBinary) / tool
    if fileExists(sib):
      result = sib

proc nimBinaryOf(input: ParseInput): string =
  result = findTool("nim", "")
  if input.options.hasKey("nim") and input.options["nim"].len > 0:
    result = input.options["nim"]
    return
  let envNim = getEnv("NIM")
  if envNim.len > 0:
    result = envNim

proc parseMicros(text: string): int64 =
  result = 0
  for c in text:
    result = result * 10 + (ord(c) - ord('0'))

proc compilerDiagnostics*(text: string; logicalPath: string): seq[Diagnostic] =
  ## Parses Nim compiler `path(line, col) Error: msg` lines (1-based col).
  for line in text.splitLines:
    let openParen = line.find('(')
    if openParen < 0: continue
    let comma = line.find(',', openParen)
    if comma < 0: continue
    let closeParen = line.find(')', comma)
    if closeParen < 0: continue
    let sevStr =
      if line.contains(" Error:"): "Error:"
      elif line.contains(" Warning:"): "Warning:"
      else: continue
    var ln, col: int64
    try:
      ln = parseMicros(line[openParen + 1 ..< comma].strip)
      col = parseMicros(line[comma + 1 ..< closeParen].strip)
    except CatchableError:
      continue
    let msgAt = line.find(sevStr)
    var sp = Span(file: logicalPath, startByte: -1, endByte: -1,
      startLine: int(ln), startCol: int(col) - 1,
      endLine: int(ln), endCol: int(col) - 1)
    result.add Diagnostic(span: sp,
      message: line[msgAt + sevStr.len .. ^1].strip,
      severity: if sevStr.startsWith("Error"): Error else: Warning)

proc remapFile(tree: Node; logicalPath: string) =
  let base = splitFile(logicalPath).name & ".nim"
  for n in tree.descendants:
    if n.span.file.len > 0 and splitFile(n.span.file).name & ".nim" == base:
      n.span.file = logicalPath

var tmpCounter {.global.}: int

proc materialize(input: ParseInput): tuple[file: string, cleanup: string] =
  ## Returns a real file holding input.source, reusing input.path untouched
  ## when it already matches.
  if input.source.len == 0 and fileExists(input.path):
    result = (absolutePath(input.path), "")
    return
  if fileExists(input.path):
    try:
      if readFile(input.path) == input.source:
        result = (absolutePath(input.path), "")
        return
    except CatchableError:
      discard
  inc tmpCounter
  let stem = splitFile(input.path).name
  let tag = ".niftree-" & $epochTime() & "-" & $getCurrentProcessId() &
    "-" & $tmpCounter
  let dir = parentDir(absolutePath(input.path))
  var target = dir / (stem & tag & ".nim")
  try:
    writeFile(target, input.source)
    result = (target, target)
    return
  except CatchableError:
    target = getTempDir() / (stem & tag & ".nim")
    writeFile(target, input.source)
    result = (target, target)

proc tokenTree*(source: string; path: string): Node =
  ## Fallback flat leaf tree when the compiler cannot produce NIF.
  result = newCompound("stmts")
  var pos = 0
  var line = 0
  var lineStart = 0
  proc spanOf(a, b: int; aLine, aCol: int): Span =
    let eLine = aLine + count(source[a ..< b], '\n')
    var eCol = aCol
    if eLine > aLine:
      eCol = b - (source.rfind('\n', a) + 1)
    Span(file: path, startByte: a, endByte: b, startLine: aLine,
      startCol: aCol, endLine: eLine, endCol: eCol)
  while pos < source.len:
    let c = source[pos]
    let aLine = line
    let aCol = pos - lineStart
    if c == '\n':
      inc line
      lineStart = pos + 1
      inc pos
      continue
    if c in {' ', '\t', '\r'}:
      inc pos
      continue
    var kind = Ident
    var text = ""
    var endPos = pos
    if c == '#':
      endPos = pos
      while endPos < source.len and source[endPos] != '\n': inc endPos
      text = source[pos ..< endPos]
      kind = String
    elif c == '"':
      if pos + 2 < source.len and source[pos .. pos + 2] == "\"\"\"":
        let closeAt = source.find("\"\"\"", pos + 3)
        endPos = if closeAt >= 0: closeAt + 3 else: source.len
      else:
        endPos = pos + 1
        while endPos < source.len and source[endPos] notin {'"', '\n'}:
          if source[endPos] == '\\' and endPos + 1 < source.len:
            endPos += 2
          else:
            inc endPos
        if endPos < source.len and source[endPos] == '"': inc endPos
      text = source[pos ..< endPos]
      kind = String
    elif c == '\'':
      endPos = pos + 1
      while endPos < source.len and source[endPos] != '\'' and
          source[endPos] != '\n':
        inc endPos
      if endPos < source.len: inc endPos
      text = source[pos ..< endPos]
      kind = Char
    elif c in Digits:
      endPos = pos
      while endPos < source.len and source[endPos] in Digits + {'_', '.', 'x', 'X', 'e', 'E', '+', '-'}:
        inc endPos
      text = source[pos ..< endPos]
      kind = Int
    elif c in Letters + {'_'}:
      endPos = pos
      while endPos < source.len and source[endPos] in Letters + Digits + {'_'}:
        inc endPos
      text = source[pos ..< endPos]
      kind = Ident
    else:
      endPos = pos + 1
      text = $c
      kind = Ident
    let leaf = newLeaf(kind, text)
    leaf.span = spanOf(pos, endPos, aLine, aCol)
    if c == '#':
      leaf.tag = "comment"
      leaf.kind = Compound
      leaf.text = ""
      let inner = newLeaf(String, text)
      inner.span = leaf.span
      leaf.children = @[inner]
    result.children.add leaf
    for cc in source[pos ..< endPos]:
      discard cc
    let nl = source.find('\n', pos)
    if nl >= 0 and nl < endPos:
      line = aLine + count(source[pos ..< endPos], '\n')
      lineStart = (source.rfind('\n', endPos - 1) + 1)
      if lineStart < 0: lineStart = 0
    pos = endPos
  if result.children.len > 0:
    result.span = result.children[0].span
    result.span.endByte = result.children[^1].span.endByte
    result.span.endLine = result.children[^1].span.endLine
    result.span.endCol = result.children[^1].span.endCol
  result.span.file = path
  result.span.startByte = 0

proc timeoutOf(input: ParseInput; dflt: int): int =
  result = dflt
  if input.options.hasKey("timeoutMs"):
    try:
      result = input.options["timeoutMs"].parseInt
    except CatchableError:
      discard

proc recoverComments(tree: Node; source: string) =
  ## The nifler bridge emits comment nodes with no text (consecutive
  ## comment lines merged into one block node). Recover each block's
  ## text from the source, assigning blocks to comment nodes in
  ## document order as a String leaf (tagged "comment" so captures
  ## classify it as a comment), so editors can show and edit comments.
  ## Only own-line comment blocks have nodes; trailing comments are
  ## not recovered. Spans use the bridge convention (1-based lines,
  ## byte columns) to match the rest of the tree.
  if tree.isNil: return
  var comments: seq[Node] = @[]
  for n in tree.descendants:
    if n.nodeType == "comment" and n.children.len == 0:
      comments.add n
  if comments.len == 0: return
  let sourceLines = source.splitLines()
  var lineStarts: seq[int] = @[0]
  for i, ch in source:
    if ch == '\n': lineStarts.add i + 1
  var blocks: seq[tuple[text: string, firstLine, lastLine, firstCol: int]] = @[]
  var curText = ""
  var curFirst = -1
  var curLast = -1
  var curCol = 0
  proc flush() =
    if curFirst >= 0:
      blocks.add (curText, curFirst, curLast, curCol)
      curText = ""
      curFirst = -1
  for i, line in sourceLines:
    var c = 0
    while c < line.len and line[c] in {' ', '\t'}: inc c
    if c < line.len and line[c] == '#':
      if curFirst < 0:
        curFirst = i
        curCol = c
        curText = line[c .. ^1]
      else:
        curText &= "\n" & line[c .. ^1]
      curLast = i
    else:
      flush()
  flush()
  for i, node in comments:
    if i >= blocks.len: break
    let b = blocks[i]
    let leaf = newLeaf(String, b.text, "comment")
    let startByte = lineStarts[b.firstLine] + b.firstCol
    let endByte = lineStarts[b.lastLine] + sourceLines[b.lastLine].len
    leaf.span = Span(file: tree.span.file, startByte: startByte,
      endByte: endByte, startLine: b.firstLine + 1, startCol: b.firstCol,
      endLine: b.lastLine + 1, endCol: sourceLines[b.lastLine].len)
    node.children = @[leaf]
    node.span = leaf.span

const nimKeywordTags* = ["var", "let", "const", "type", "proc", "func",
  "template", "method", "iterator", "macro", "converter", "if", "for",
  "while", "when", "try", "case", "import", "include", "export", "discard",
  "object", "tuple", "enum", "ret", "break", "continue", "of", "except",
  "finally", "yield"]

proc extendTagSpans(tree: Node; source: string) =
  ## Bridge spans for keyword-headed compounds are unreliable:
  ## declarations start at the first slot (or, for type, at the '='),
  ## excluding the keyword, and routine/ret nodes often have no span of
  ## their own. Extend the span start back over same-line whitespace to
  ## the keyword when it is there (ret's source keyword is "return"), so
  ## editors can trim @keyword captures to the keyword token and splices
  ## cover the whole declaration. Section-form decls (keyword on its own
  ## line) keep their per-declaration spans because only same-line
  ## whitespace is crossed.
  if tree.isNil: return
  for node in tree.descendants:
    if node.nodeType notin nimKeywordTags: continue
    let keyword = if node.nodeType == "ret": "return" else: node.nodeType
    var pos = node.span.startByte
    for c in node.children:
      if c.span.startByte >= 0 and (pos < 0 or c.span.startByte < pos):
        pos = c.span.startByte
    if pos < 0: continue
    var p = pos
    while p > 0 and source[p - 1] in {' ', '\t'}: dec p
    var w = p
    while w > 0 and source[w - 1] in Letters + Digits + {'_'}: dec w
    if w < p and source[w ..< p] == keyword:
      var lineStart = w
      while lineStart > 0 and source[lineStart - 1] != '\n': dec lineStart
      node.span.startByte = w
      node.span.startLine = count(source[0 ..< w], '\n') + 1
      node.span.startCol = w - lineStart

proc parsePhase(input: ParseInput): ParseResult =
  let nimBin = nimBinaryOf(input)
  let nifler = findTool("nifler", nimBin)
  let logicalSource = if input.source.len > 0: input.source
    else: readFile(input.path)
  if not fileExists(nifler):
    var r = ParseResult(tree: tokenTree(logicalSource, input.path),
      driver: "nim", stage: Parse)
    r.diagnostics.add Diagnostic(message: "nifler not found (nimBinary=" &
      nimBin & ")", severity: Warning)
    result = r
    return
  let (file, cleanup) = materialize(input)
  let outFile = getTempDir() / ("niftree-" & splitFile(input.path).name &
    "-" & $epochTime() & ".nif")
  defer:
    if cleanup.len > 0:
      try: removeFile(cleanup)
      except CatchableError: discard
    try: removeFile(outFile)
    except CatchableError: discard
  let dir = if cleanup.len > 0: parentDir(file) else: parentDir(absolutePath(input.path))
  let (ok, outp, errp, _) = runCmd(@[nifler, "--force", "p", file, outFile], workingDir = dir, timeoutMs = timeoutOf(input, 15000))
  var r = ParseResult(driver: "nim", stage: Parse)
  r.diagnostics.add compilerDiagnostics(outp & "\n" & errp, input.path)
  if fileExists(outFile):
    try:
      let text = readFile(outFile)
      r.tree = decodeNifTree(text, input.limits, source = logicalSource,
        file = "", checked = false)
      remapFile(r.tree, input.path)
      recoverComments(r.tree, logicalSource)
      extendTagSpans(r.tree, logicalSource)
    except CatchableError as e:
      r.diagnostics.add Diagnostic(message: "nifler output decode failed: " & e.msg,
        severity: Error)
  if r.tree.isNil:
    r.tree = tokenTree(logicalSource, input.path)
    if not ok and r.diagnostics.len == 0:
      r.diagnostics.add Diagnostic(message: "nifler failed", severity: Error)
  result = r

proc findMainNif(cacheDir: string; logicalStem: string; since: int64): string =
  var best = ""
  var bestScore = -1
  var bestTime: Time
  if not dirExists(cacheDir):
    result = ""
    return
  for entry in walkDirRec(cacheDir):
    if not entry.endsWith(".nim2.nif"): continue
    try:
      if getLastModificationTime(entry).toUnix < since: continue
    except CatchableError:
      discard
    var score = 0
    var stem = splitFile(entry).name
    if stem.endsWith(".nim2"): stem = stem[0 ..< stem.len - 5]
    let noExt = stem
    let parts = noExt.split('.')
    if parts.len >= 2 and parts[0] == parts[1]: score += 4
    try:
      let head = readFile(entry)
      if head.contains("(.original \"" & logicalStem & "\""): score += 2
    except CatchableError:
      discard
    let mt = getLastModificationTime(entry)
    if score > bestScore or (score == bestScore and mt > bestTime):
      best = entry
      bestScore = score
      bestTime = mt
  result = best

proc semPhase(input: ParseInput): ParseResult =
  let logicalSource = if input.source.len > 0: input.source
    else: readFile(input.path)
  let nimBin = nimBinaryOf(input)
  var cacheDir = getTempDir() / "niftree-nimcache" /
    $hash(absolutePath(input.path))
  if input.options.hasKey("nimcache"):
    cacheDir = input.options["nimcache"]
  let (file, cleanup) = materialize(input)
  defer:
    if cleanup.len > 0:
      try: removeFile(cleanup)
      except CatchableError: discard
  let started: int64 = getTime().toUnix - 2
  let dir = if cleanup.len > 0: parentDir(file) else: parentDir(absolutePath(input.path))
  let (ok, outp, errp, code) = runCmd(@[nimBin, "nif", "--nimcache:" & cacheDir, "--hints:off", "--warnings:off", file], workingDir = dir, timeoutMs = timeoutOf(input, 120000))
  var r = ParseResult(driver: "nim", stage: Semchecked)
  r.diagnostics.add compilerDiagnostics(outp & "\n" & errp, input.path)
  let main = findMainNif(cacheDir, splitFile(input.path).name, started)
  if main.len > 0:
    try:
      let text = readFile(main)
      r.tree = decodeNifTree(text, input.limits, source = logicalSource,
        file = "", checked = false)
      remapFile(r.tree, input.path)
    except CatchableError as e:
      r.diagnostics.add Diagnostic(message: "nim nif output decode failed: " & e.msg,
        severity: Error)
      r.tree = nil
  if r.tree.isNil and code != 0 and r.diagnostics.len == 0:
    r.diagnostics.add Diagnostic(message: "nim nif failed (exit " & $code &
      ")", severity: Error)
  discard ok
  result = r

proc nimSpecs*(): seq[NodeSpec] =
  let tags = ["stmts", "proc", "func", "template", "macro", "iterator",
    "method", "converter", "call", "infix", "prefix", "command", "asgn",
    "if", "when", "while", "for", "case", "block", "try", "object", "tuple",
    "type", "let", "var", "const", "param", "params", "import", "fromimport",
    "export", "include", "pragmas", "genericparams" ]
  for t in tags:
    result.add NodeSpec(tag: t, kind: Compound, allowExtra: true, maxChildren: -1)

proc mergeTrees*(parseTree: Node; sem: ParseResult): ParseResult =
  ## Semchecked tree wins when present; the parse tree is the fallback.
  if not sem.tree.isNil:
    result = sem
    return
  result = ParseResult(tree: parseTree, driver: "nim", stage: Parse)
  result.diagnostics = sem.diagnostics

proc buildNimHighlightQuery(): string =
  ## Highlight patterns, highest priority first (editors keep the first
  ## capture per node): routine def names and param names via (first ...)
  ## so later ident children (return/param types) fall through to @type.
  var pats: seq[string]
  let routines = ["proc", "func", "template", "method", "iterator",
    "macro", "converter"]
  for t in routines:
    pats.add "(" & t & " (first (capture (ident) \"\\40function\")))"
  for t in routines:
    pats.add "(" & t & " (capture (ident) \"\\40type\"))"
  pats.add "(param (first (capture (ident) \"\\40variable\")))"
  pats.add "(param (capture (ident) \"\\40type\"))"
  for t in ["infix", "prefix", "postfix"]:
    pats.add "(" & t & " (first (capture (ident) \"\\40operator\")))"
  for t in nimKeywordTags:
    pats.add "(capture (" & t & ") \"\\40keyword\")"
  pats.add "(capture (string) \"\\40string\")"
  pats.add "(capture (int) \"\\40number\")"
  pats.add "(capture (uint) \"\\40number\")"
  pats.add "(capture (float) \"\\40number\")"
  pats.add "(capture (char) \"\\40constant\")"
  pats.add "(capture \"true\" \"\\40constant\")"
  pats.add "(capture \"false\" \"\\40constant\")"
  pats.add "(capture \"nil\" \"\\40constant\")"
  pats.add "(capture (symboldef) \"\\40property\")"
  pats.add "(capture (symbol) \"\\40variable\")"
  pats.add "(capture (comment) \"\\40comment\")"
  pats.add "(capture (ident) \"\\40variable\")"
  result = "(query " & pats.join(" ") & ")"


proc nimTagWordOf(n: Node): string =
  ## The keyword this node renders as its first token (see
  ## Driver.tagWordOf): tag ret renders "return", itertype "iterator",
  ## proctype "proc"; other keyword tags render as themselves.
  case n.nodeType
  of "ret": result = "return"
  of "itertype": result = "iterator"
  of "proctype": result = "proc"
  else:
    if n.nodeType in nimKeywordTags: result = n.nodeType

proc nimDirectSlot(parent: Node; idx: int): SlotKind =
  ## Slot of child idx of parent by the bridge layouts (declarations
  ## and params are 5-slot [name, export, pragmas, type, value],
  ## routines are 9-slot with the return type at 5, type decls are
  ## 5-slot with the defined type at 4).
  let pt = parent.nodeType
  case pt
  of "let", "var", "const", "param", "fld", "typevar":
    if idx == 3: skType
    elif idx == 0: skName
    else: skExpr
  of "type":
    if idx == 4: skType
    elif idx == 0: skName
    else: skExpr
  of "proc", "func", "template", "macro", "iterator", "method",
     "converter":
    if idx == 5: skType
    elif idx == 0: skName
    else: skExpr
  of "proctype", "itertype":
    var paramsIdx = -1
    for i, c in parent.children:
      if c.tag == "params": paramsIdx = i
    if paramsIdx >= 0 and idx == paramsIdx + 1 and
        parent.children[idx].tag != "pragmas": skType
    else: skExpr
  of "efld":
    if idx == 0: skName
    else: skExpr
  of "import", "fromimport", "include", "export":
    if idx == 0: skName
    else: skExpr
  else: skExpr

const nimTypeFormTags = ["call", "at", "infix", "prefix", "postfix", "par",
  "tup", "tuple", "bracket", "distinct", "ref", "ptr", "object",
  "enum", "proctype", "itertype", "dot", "genericparams", "params",
  "param", "fld", "efld", "staticstmt"]

proc nimSlotOf(ctx: CompletionContext): SlotKind =
  ## Slot classification from the caret trail: the direct parent slot
  ## wins; otherwise a caret inside a type-slot subtree (through
  ## type-forming nodes only) is a type position.
  if ctx.slot in {skTag, skStatement}: return ctx.slot
  if ctx.trail.len < 2 or ctx.caretIdx.len != ctx.trail.len - 1:
    return skExpr
  let direct = nimDirectSlot(ctx.trail[^2], ctx.caretIdx[^1])
  if direct != skExpr: return direct
  for i in 1 ..< ctx.trail.len:
    if nimDirectSlot(ctx.trail[i - 1], ctx.caretIdx[i - 1]) == skType:
      var inType = true
      for j in i ..< ctx.trail.len - 1:
        if ctx.trail[j].nodeType notin nimTypeFormTags:
          inType = false
          break
      if inType: return skType
      break
  skExpr

proc nimTypeItems(): seq[CompletionItem] =
  let plain = [
    ("int", 100), ("string", 95), ("bool", 90), ("float", 85),
    ("float64", 80), ("float32", 75), ("char", 70), ("uint", 65),
    ("byte", 60), ("int64", 55), ("uint64", 50), ("RootObj", 45),
    ("void", 40), ("auto", 30), ("untyped", 25), ("typed", 20)]
  for (name, boost) in plain:
    result.add CompletionItem(label: name, kind: ckType, detail: "type",
      caretOffset: -1, boost: boost)
  let forms = [
    ("seq[T]", "seq[int]", 4), ("set[T]", "set[int]", 4),
    ("openArray[T]", "openArray[int]", 10),
    ("array[N, T]", "array[0, int]", 9), ("ptr T", "ptr int", 4),
    ("ref T", "ref int", 4), ("distinct T", "distinct int", 9),
    ("range[a .. b]", "range[0 .. 0]", 6),
    ("tuple[f: T]", "tuple[a: int]", 6),
    ("proc(x: T): R", "proc(x: int): int", 5)]
  for (label, ins, caret) in forms:
    result.add CompletionItem(label: label, kind: ckType, detail: "type",
      insertText: ins, caretOffset: caret, boost: 35)

proc nimFormItems(): seq[CompletionItem] =
  let forms = [
    ("let name = value", "let name = 0", 4, 100),
    ("var name = value", "var name = 0", 4, 95),
    ("proc name() =", "proc name() =\n  echo 1", 5, 90),
    ("if cond:", "if cond:\n  echo 1", 3, 85),
    ("func name() =", "func name() =\n  echo 1", 5, 80),
    ("const NAME = value", "const NAME = 0", 6, 75),
    ("while cond:", "while cond:\n  discard 0", 6, 70),
    ("for item in items:", "for item in items:\n  echo item", 4, 65),
    ("type Name = object",
      "type\n  Name = object\n    field: int", 7, 60),
    ("echo expr", "echo 0", 5, 55),
    ("try:", "try:\n  echo 1\nexcept:\n  echo 2", 4, 50),
    ("import module", "import module", 7, 45),
    ("case value:", "case value:\nof 0:\n  echo 1\nelse:\n  echo 2", 5, 40),
    ("return expr", "return 0", 7, 35),
    ("discard expr", "discard 0", 8, 30),
    ("template name() =", "template name() =\n  discard 0", 9, 25),
    ("when cond:", "when cond:\n  echo 1", 5, 20),
    ("block name:", "block name:\n  discard 0", 6, 15),
    ("from module import name", "from module import name", 5, 12),
    ("export module", "export module", 7, 10),
    ("defer:", "defer:\n  echo 1", 6, 8),
    ("# comment", "# comment", 2, 5)]
  for (label, ins, caret, boost) in forms:
    result.add CompletionItem(label: label, kind: ckForm, detail: "form",
      insertText: ins, caretOffset: caret, boost: boost)

proc nimTagItems(ctx: CompletionContext): seq[CompletionItem] =
  ## Keyword tags for the tag slot, boosted within their family
  ## (decl keywords among themselves, routines among themselves) so
  ## the likely replacements sort first; trial validation in the
  ## editor drops the rest.
  let families: seq[seq[string]] = @[
    @["let", "var", "const"],
    @["proc", "func", "template", "macro", "iterator", "method",
     "converter"],
    @["if", "when"]]
  var boost = 10
  for fam in families:
    if ctx.leafText in fam:
      for t in fam:
        boost = if t == ctx.leafText: 100 else: 60
        result.add CompletionItem(label: t, kind: ckTag, detail: "keyword",
          tag: t, boost: boost)
      break
  for t in nimKeywordTags:
    var seen = false
    for it in result:
      if it.tag == t: seen = true
    if not seen:
      result.add CompletionItem(label: t, kind: ckTag, detail: "keyword",
        tag: t, boost: 10)
  result.add CompletionItem(label: "return", kind: ckTag,
    detail: "keyword", tag: "ret", boost: 10)
  result.add CompletionItem(label: "static", kind: ckTag,
    detail: "keyword", tag: "staticstmt", boost: 10)

proc nimComplete(ctx: CompletionContext): seq[CompletionItem] =
  case ctx.slot
  of skType:
    result = nimTypeItems()
  of skStatement:
    result = nimFormItems()
  of skTag:
    result = nimTagItems(ctx)
  of skName:
    discard
  of skExpr:
    if ctx.parentType == "infix" and ctx.childIndex == 0:
      let ops = [("+", 100), ("-", 95), ("*", 90), ("/", 85),
        ("==", 80), ("!=", 78), ("<", 76), (">", 74), ("<=", 72),
        (">=", 70), ("&", 65), ("div", 60), ("mod", 58), ("and", 55),
        ("or", 52), ("in", 50), ("notin", 48), ("xor", 45),
        ("shl", 42), ("shr", 40), ("is", 38), ("isnot", 36),
        ("^", 34), ("..", 30)]
      for (op, boost) in ops:
        result.add CompletionItem(label: op, kind: ckOperator,
          detail: "operator", caretOffset: -1, boost: boost)
    elif ctx.parentType == "prefix" and ctx.childIndex == 0:
      for (op, boost) in [("-", 100), ("not", 90), ("addr", 60)]:
        result.add CompletionItem(label: op, kind: ckOperator,
          detail: "operator", caretOffset: -1, boost: boost)
    else:
      for (kw, boost) in [("true", 60), ("false", 58), ("nil", 40)]:
        result.add CompletionItem(label: kw, kind: ckLiteral,
          detail: "literal", caretOffset: -1, boost: boost)

proc registerNimDriver*() =
  var d = Driver(name: "nim", extensions: @[".nim", ".nims"],
    languageIds: @["nim"])
  d.parse = proc(input: ParseInput): ParseResult {.closure.} =
    if input.stage == Semchecked:
      let sem = semPhase(input)
      if not sem.tree.isNil:
        result = sem
        return
      let parsed = parsePhase(input)
      result = mergeTrees(parsed.tree, sem)
      for dg in parsed.diagnostics:
        result.diagnostics.add dg
    else:
      result = parsePhase(input)
  d.schema = proc(): seq[NodeSpec] {.closure.} =
    result = nimSpecs()
  d.render = proc(n: Node): string {.closure.} =
    result = renderNim(n)
  var caps = initTable[string, string]()
  for (k, v) in [("proc", "@function"), ("func", "@function"),
      ("template", "@function"), ("string", "@string"), ("int", "@number"),
      ("float", "@number"), ("comment", "@comment"), ("ident", "@variable"),
      ("symbol", "@variable"), ("symboldef", "@property"),
      ("char", "@constant")]:
    caps[k] = v
  d.captureOf = proc(n: Node): string {.closure.} =
    result = if caps.hasKey(n.nodeType): caps[n.nodeType] else: ""
  d.highlightQuery = buildNimHighlightQuery()
  d.complete = proc(ctx: CompletionContext): seq[CompletionItem] {.closure.} =
    result = nimComplete(ctx)
  d.slotOf = proc(ctx: CompletionContext): SlotKind {.closure.} =
    result = nimSlotOf(ctx)
  d.tagWordOf = proc(n: Node): string {.closure.} =
    result = nimTagWordOf(n)
  registerDriver(d)
