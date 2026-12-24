## NIF/BIF text to spanned Node conversion, and Node back to canonical NIF.

import std/[strutils]
import nifkit
import nifkit/line_info
import ./tree

type
  NifParser = object
    source: string
    pos: int
    limits: CodecLimits
    lineStarts: seq[int]
    fileOverride: string

proc fail(p: NifParser; msg: string) {.noreturn.} =
  raise newException(ValueError, msg & " at offset " & $p.pos)

proc skipSpace(p: var NifParser) =
  while p.pos < p.source.len and p.source[p.pos] in {' ', '\t', '\r', '\n'}:
    inc p.pos

proc byteAtLineCol(p: NifParser; line, col: int): int =
  if line < 1 or line > p.lineStarts.len:
    result = -1
    return
  result = p.lineStarts[line - 1] + col
  if result < 0 or result > p.source.len: result = -1

proc spanFrom(p: NifParser; info: LineInfo; leafLen: int): Span =
  result.file = if p.fileOverride.len > 0: p.fileOverride else: info.filename
  result.startLine = int(info.line)
  result.startCol = int(info.column)
  result.startByte = p.byteAtLineCol(result.startLine, result.startCol)
  if result.startByte >= 0:
    result.endByte = result.startByte + leafLen

type Suffix = object
  present: bool
  info: LineInfo
  comment: string

proc takeSuffix(p: var NifParser; parent: LineInfo): Suffix =
  if p.pos >= p.source.len: return
  if p.source[p.pos] == '@' or p.source[p.pos] == '~':
    result.present = true
    try:
      result.info = parseLineInfo(p.source, p.pos, parent)
    except ValueError as e:
      p.fail(e.msg)
    result.comment = result.info.comment
  elif p.source[p.pos] == '#':
    result.present = true
    result.info = parent
    inc p.pos
    try:
      result.comment = unescapeNifData(p.source, p.pos, {'#'})
    except ValueError as e:
      p.fail(e.msg)
    if p.pos >= p.source.len or p.source[p.pos] != '#':
      p.fail("unterminated suffix comment")
    inc p.pos

proc readEscaped(p: var NifParser; terminators: set[char]): string =
  try:
    result = unescapeNifData(p.source, p.pos, terminators)
  except ValueError as e:
    p.fail(e.msg)

proc readQuoted(p: var NifParser): string =
  ## Quoted string body at p.pos (after opening quote); allows raw # and :.
  while p.pos < p.source.len:
    let c = p.source[p.pos]
    if c == '"': return
    if c == '\\':
      try:
        result.add readNifEscape(p.source, p.pos)
      except ValueError as e:
        p.fail(e.msg)
      continue
    if c in {'(', ')', '[', ']', '{', '}', '~', '\'', '@'}:
      p.fail("unescaped NIF control character in string literal")
    if ord(c) < 32 and c notin {' ', '\t', '\r', '\n'}:
      p.fail("unescaped NIF control byte in string literal")
    result.add c
    inc p.pos
  p.fail("unterminated string")

proc classifyBare(text: string; hasUnescapedDot: bool): NodeKind =
  result = if hasUnescapedDot: Symbol else: Ident
  if text == ".":
    result = Empty
    return
  let start = if text.len > 1 and text[0] in {'~', '-'} and
      text[1] in Digits: 1 else: 0
  if start < text.len and text[start] in Digits:
    var isFloat = false
    for i in start ..< text.len:
      if text[i] == '.' or text[i] in {'e', 'E'}: isFloat = true
    result = Int
    if isFloat:
      result = Float
    elif text.endsWith("u"):
      result = UInt

proc readBare(p: var NifParser): tuple[text: string, kind: NodeKind, rawLen: int] =
  let start = p.pos
  var dot = false
  var i = p.pos
  while i < p.source.len and p.source[i] notin {' ', '\t', '\r', '\n', '(', ')', '@', '#'}:
    if p.source[i] == '~' and i > start: break
    if p.source[i] == '\\':
      i += 2
      continue
    if p.source[i] == '.': dot = true
    inc i
  let rawLen = i - start
  let text = p.readEscaped({' ', '\t', '\r', '\n', '(', ')', '@', '#', '~'})
  (text, classifyBare(text, dot), rawLen)

proc parseNode(p: var NifParser; parent: LineInfo; depth: int): Node =
  if depth > p.limits.maxNestingDepth:
    p.fail("NIF nesting exceeds limit")
  p.skipSpace()
  if p.pos >= p.source.len:
    p.fail("unexpected end of NIF")
  let c = p.source[p.pos]
  if c == '(':
    inc p.pos
    p.skipSpace()
    var tag = ""
    if p.pos < p.source.len and p.source[p.pos] != ')':
      let (t, _, _) = p.readBare()
      tag = t
    let tagSuffix = p.takeSuffix(parent)
    let childParent = if tagSuffix.present: tagSuffix.info else: parent
    result = newCompound(tag)
    while true:
      p.skipSpace()
      if p.pos >= p.source.len:
        p.fail("unterminated compound")
      if p.source[p.pos] == ')':
        inc p.pos
        break
      result.children.add p.parseNode(childParent, depth + 1)
    let suf = p.takeSuffix(parent)
    if suf.present:
      result.span = p.spanFrom(suf.info, 0)
      result.comment = suf.comment
    elif tagSuffix.present:
      result.span = p.spanFrom(tagSuffix.info, 0)
      result.comment = tagSuffix.comment
    finishSpan(result)
    return
  if c == '"':
    inc p.pos
    let text = p.readQuoted()
    if p.pos >= p.source.len or p.source[p.pos] != '"':
      p.fail("unterminated string")
    inc p.pos
    result = newLeaf(String, text)
  elif c == '\'':
    inc p.pos
    let text = p.readEscaped({'\''})
    if p.pos >= p.source.len or p.source[p.pos] != '\'':
      p.fail("unterminated char literal")
    inc p.pos
    result = newLeaf(Char, text)
  elif c == ':':
    inc p.pos
    let (text, _, _) = p.readBare()
    result = newLeaf(SymbolDef, text)
  else:
    let (text, kind, _) = p.readBare()
    result = newLeaf(kind, text)
  let suf = p.takeSuffix(parent)
  if suf.present:
    result.span = p.spanFrom(suf.info, leafTextLen(result))
    if result.span.startByte >= 0:
      result.span.endLine = result.span.startLine
      result.span.endCol = result.span.startCol + leafTextLen(result)
    result.comment = suf.comment

proc lineStartsOf(source: string): seq[int] =
  result = @[0]
  for i, c in source:
    if c == '\n':
      result.add i + 1

proc decodeAll*(text: string; limits = defaultCodecLimits();
    source = ""; file = ""; checked = true): seq[Node] =
  ## Validates with nifkit (unless checked=false), then parses all top-level
  ## forms with spans. `source` (the original document the line-info refers
  ## to) enables byte offsets; `file` overrides span filenames. Compiler
  ## dialects (nim2) emit atoms the strict codec rejects; pass checked=false
  ## for those - the parser still enforces structure and limits.
  if checked:
    discard nifToBif(text, limits)
  var p = NifParser(source: text, limits: limits, fileOverride: file)
  if source.len > 0:
    p.lineStarts = lineStartsOf(source)
  var parent = LineInfo()
  while true:
    p.skipSpace()
    if p.pos >= text.len: break
    result.add p.parseNode(parent, 0)

proc isDirective(n: Node): bool =
  result = n.kind == Compound and n.tag.len > 0 and n.tag[0] == '.'

proc decodeNifTree*(text: string; limits = defaultCodecLimits();
    source = ""; file = ""; checked = true): Node =
  ## First non-directive top-level form (directives such as .nif27 skipped).
  ## Falls back to a document compound when only directives are present.
  let forms = decodeAll(text, limits, source, file, checked)
  result = newCompound("document", forms)
  for f in forms:
    if not f.isDirective:
      result = f
      break

proc decodeBifTree*(data: string; limits = defaultCodecLimits();
    source = ""; file = ""): Node =
  ## BIF bytes to spanned tree, via nifkit canonical NIF text.
  result = decodeNifTree(bifToNif(data, limits), limits, source, file)

proc escapePayload(text: string; symbol = false): string =
  for i, c in text:
    let ok = c in Letters + Digits + {'_'} or
      (symbol and c == '.' and i > 0) or
      (i > 0 and c == '.')
    if ok:
      result.add c
    else:
      result.add escapeNifData($c)

proc renderInto(n: Node; parent: LineInfo; dst: var string) =
  if n.isNil:
    dst.add '.'
    return
  case n.kind
  of Compound:
    dst.add '('
    dst.add escapePayload(n.tag)
    var childParent = parent
    let own = LineInfo(column: int64(n.span.startCol), line: int64(n.span.startLine),
      filename: if n.span.file.len > 0: n.span.file else: parent.filename,
      comment: n.comment)
    let hasInfo = n.span.startLine > 0 or n.span.file.len > 0
    if hasInfo and (own != parent):
      dst.add renderLineInfo(own, parent)
      childParent = own
    for c in n.children:
      dst.add ' '
      renderInto(c, childParent, dst)
    dst.add ')'
  of String:
    dst.add '"'
    dst.add escapeNifData(n.text)
    dst.add '"'
  of Char:
    dst.add '\''
    dst.add escapeNifData(n.text)
    dst.add '\''
  of SymbolDef:
    dst.add ':'
    dst.add escapePayload(n.text, symbol = true)
  of Symbol:
    dst.add escapePayload(n.text, symbol = true)
  of Ident:
    dst.add escapePayload(n.text)
  of Empty:
    dst.add '.'
  of Int, UInt, Float, Error:
    dst.add n.text
  if n.kind != Compound and n.comment.len > 0 and n.span.startLine == 0:
    dst.add '#'
    dst.add escapeNifData(n.comment)
    dst.add '#'

proc toNif*(n: Node): string =
  ## Canonical NIF text for a tree. Validating with nifkit is the caller's job.
  renderInto(n, LineInfo(), result)
