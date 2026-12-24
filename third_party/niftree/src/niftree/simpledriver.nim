## Generic engine interpreting a Grammar into a spanned tree.

import std/[algorithm, sequtils, sets, strutils, tables, unicode]
import ./[tree, driver, grammar]

type
  Tok* = object
    spec*: string
    kind*: NodeKind
    text*: string
    span*: Span

  LexResult* = object
    tokens*: seq[Tok]
    comments*: seq[Tok]
    diagnostics*: seq[Diagnostic]

  Parser = object
    g: Grammar
    toks: seq[Tok]
    eofSpan: Span
    pos: int
    farthest: int
    expected: HashSet[string]
    depth: int

proc startsAt(s: string; prefix: string; pos: int): bool =
  pos + prefix.len <= s.len and s.substr(pos, pos + prefix.len - 1) == prefix

proc decodeStringToken(source: string; pos: var int): tuple[text: string, ok: bool] =
  var i = pos + 1
  result.ok = true
  while i < source.len:
    let c = source[i]
    if c == '"':
      pos = i + 1
      return
    if c == '\n':
      result.ok = false
      pos = i
      return
    if c == '\\':
      if i + 1 >= source.len:
        result.ok = false
        pos = i
        return
      let e = source[i + 1]
      case e
      of '"': result.text.add '"'
      of '\\': result.text.add '\\'
      of '/': result.text.add '/'
      of 'b': result.text.add '\b'
      of 'f': result.text.add '\f'
      of 'n': result.text.add '\n'
      of 'r': result.text.add '\r'
      of 't': result.text.add '\t'
      of 'u':
        if i + 5 < source.len:
          var v = 0
          var good = true
          for k in 0 .. 3:
            let h = source[i + 2 + k]
            v *= 16
            if h in Digits: v += ord(h) - ord('0')
            elif h in {'a'..'f'}: v += ord(h) - ord('a') + 10
            elif h in {'A'..'F'}: v += ord(h) - ord('A') + 10
            else: good = false
          if good:
            result.text.add Rune(v).toUTF8
            i += 4
          else:
            result.ok = false
        else:
          result.ok = false
      else:
        result.ok = false
      i += 2
      continue
    result.text.add c
    inc i
  result.ok = false
  pos = i

proc numberEnd(source: string; pos: int): int =
  var i = pos
  if i < source.len and source[i] == '-': inc i
  let intStart = i
  while i < source.len and source[i] in Digits: inc i
  if i == intStart:
    result = pos
    return
  if i < source.len and source[i] == '.':
    var j = i + 1
    if j < source.len and source[j] in Digits:
      while j < source.len and source[j] in Digits: inc j
      i = j
  if i < source.len and source[i] in {'e', 'E'}:
    var j = i + 1
    if j < source.len and source[j] in {'+', '-'}: inc j
    if j < source.len and source[j] in Digits:
      while j < source.len and source[j] in Digits: inc j
      i = j
  result = i

proc lex*(g: Grammar; source: string; path: string): LexResult =
  ## Tokenizes `source` per the grammar's token specs.
  var pos = 0
  var line = 0
  var lineStart = 0
  proc advanceTo(newPos: int) =
    while pos < newPos:
      if source[pos] == '\n':
        inc line
        lineStart = pos + 1
      inc pos
  proc mkSpan(startPos, endPos: int): Span =
    Span(file: path, startByte: startPos, endByte: endPos)
  while pos < source.len:
    let startPos = pos
    let startLine = line
    let startCol = pos - lineStart
    var matched = false
    for spec in g.tokens:
      let savePos = pos
      let saveLine = line
      let saveLineStart = lineStart
      var tokText = ""
      var tokKind = Ident
      var endPos = pos
      var ok = true
      case spec.kind
      of Whitespace:
        while pos < source.len and source[pos] in {' ', '\t', '\r', '\n'}:
          advanceTo(pos + 1)
        endPos = pos
        if endPos == savePos: ok = false
      of String:
        if pos < source.len and source[pos] == '"':
          advanceTo(pos)
          let (text, good) = decodeStringToken(source, pos)
          tokText = text
          tokKind = String
          endPos = pos
          ok = good
          advanceTo(pos)
        else: ok = false
      of Number:
        endPos = numberEnd(source, pos)
        ok = endPos > pos
        if ok:
          tokText = source[pos ..< endPos]
          tokKind = Float
          if tokText.find('.') < 0 and tokText.find('e') < 0 and
              tokText.find('E') < 0:
            tokKind = Int
      of Literals:
        var best = 0
        for lit in spec.literals:
          if startsAt(source, lit, pos) and lit.len > best:
            let after = pos + lit.len
            let wordy = lit.len > 0 and lit[0] in Letters
            if wordy and after < source.len and source[after] in Letters + Digits + {'_'}:
              continue
            best = lit.len
            tokText = lit
        ok = best > 0
        endPos = pos + best
        tokKind = Ident
      of Charset:
        if pos < source.len and source[pos] in spec.startSet:
          endPos = pos + 1
          while endPos < source.len and source[endPos] in spec.contSet:
            inc endPos
          tokText = source[pos ..< endPos]
          ok = true
        else: ok = false
      of LineComment:
        if startsAt(source, spec.commentStart, pos):
          endPos = pos
          while endPos < source.len and source[endPos] != '\n': inc endPos
          tokText = source[pos ..< endPos]
          ok = true
        else: ok = false
      of BlockComment:
        if startsAt(source, spec.commentStart, pos):
          let closeAt = source.find(spec.commentEnd, pos + spec.commentStart.len)
          if closeAt >= 0:
            endPos = closeAt + spec.commentEnd.len
            tokText = source[pos ..< endPos]
            ok = true
          else: ok = false
        else: ok = false
      of ErrorLit:
        ok = false
      if ok:
        matched = true
        advanceTo(endPos)
        let sp = Span(file: path, startByte: startPos, endByte: endPos,
          startLine: startLine, startCol: startCol,
          endLine: line, endCol: endPos - lineStart)
        case spec.kind
        of Whitespace: discard
        of LineComment, BlockComment:
          result.comments.add Tok(spec: spec.name, kind: String, text: tokText, span: sp)
        else:
          result.tokens.add Tok(spec: spec.name, kind: tokKind, text: tokText, span: sp)
        break
      else:
        pos = savePos
        line = saveLine
        lineStart = saveLineStart
    if not matched:
      var sp = mkSpan(startPos, startPos + 1)
      sp.startLine = startLine
      sp.startCol = startCol
      sp.endLine = startLine
      sp.endCol = startCol + 1
      result.diagnostics.add Diagnostic(span: sp,
        message: "unexpected character: " & $source[startPos], severity: Error)
      advanceTo(startPos + 1)

proc noteFailure(p: var Parser; what: string) =
  if p.pos > p.farthest:
    p.farthest = p.pos
    p.expected = initHashSet[string]()
    p.expected.incl what
  elif p.pos == p.farthest:
    p.expected.incl what

proc cur(p: Parser): Tok =
  result = if p.pos < p.toks.len: p.toks[p.pos]
    else: Tok(spec: "<eof>", span: p.eofSpan)

proc matchExpr(p: var Parser; e: RuleExpr): Node

proc matchToken(p: var Parser; name: string): Node =
  let t = cur(p)
  if t.spec == name:
    result = newLeaf(t.kind, t.text, name)
    result.span = t.span
    inc p.pos
  else:
    p.noteFailure(name)

proc parseRule(p: var Parser; name: string): Node =
  inc p.depth
  if p.depth > 512:
    p.noteFailure("recursion limit")
    dec p.depth
    result = nil
    return
  let body = p.g.rules[name]
  result = p.matchExpr(body)
  if not result.isNil and body.kind in {Seq, Repeat}:
    let wrapped = newCompound(name, result.children)
    wrapped.field = result.field
    wrapped.span = result.span
    result = wrapped
  dec p.depth

proc matchLiteral(p: var Parser; lit: string): Node =
  let t = cur(p)
  if t.text == lit and p.pos < p.toks.len:
    result = newLeaf(t.kind, t.text, lit)
    result.span = t.span
    inc p.pos
  else:
    p.noteFailure("\"" & lit & "\"")

proc matchExpr(p: var Parser; e: RuleExpr): Node =
  case e.kind
  of Ref:
    if e.name in p.g.tokenByName:
      result = p.matchToken(e.name)
    elif e.name in p.g.rules:
      let save = p.pos
      result = p.parseRule(e.name)
      if result.isNil: p.pos = save
    else:
      p.noteFailure(e.name)
  of Literal:
    result = p.matchLiteral(e.name)
  of Seq:
    let start = p.pos
    result = newCompound("")
    for child in e.children:
      let item = p.matchExpr(child)
      if item.isNil:
        p.pos = start
        result = nil
        return
      if child.kind == Opt and item.kind == Empty:
        continue
      if child.kind in {Repeat, Opt} and item.kind == Compound and
          item.tag.len == 0:
        result.children.add item.children
      else:
        result.children.add item
    if result.children.len > 0:
      result.span = result.children[0].span
      result.span.endByte = result.children[^1].span.endByte
      result.span.endLine = result.children[^1].span.endLine
      result.span.endCol = result.children[^1].span.endCol
  of Choice:
    for alt in e.children:
      let save = p.pos
      let farSave = p.farthest
      result = p.matchExpr(alt)
      if not result.isNil: return
      p.pos = save
      p.farthest = farSave
    result = nil
  of Repeat:
    result = newCompound("")
    while true:
      let save = p.pos
      if result.children.len > 0 and not e.sep.isNil:
        discard p.matchExpr(e.sep)
        if p.pos == save: break
      let itemSave = p.pos
      let item = p.matchExpr(e.children[0])
      if item.isNil:
        p.pos = if result.children.len > 0 and not e.sep.isNil: save else: itemSave
        break
      result.children.add item
      if p.pos == itemSave: break
    if result.children.len > 0:
      result.span = result.children[0].span
      result.span.endByte = result.children[^1].span.endByte
      result.span.endLine = result.children[^1].span.endLine
      result.span.endCol = result.children[^1].span.endCol
  of Opt:
    let save = p.pos
    result = p.matchExpr(e.children[0])
    if result.isNil:
      p.pos = save
      result = newLeaf(Empty, "", "")
  of Field:
    result = p.matchExpr(e.children[0])
    if not result.isNil:
      result.field = e.name

proc parseWithGrammar*(g: Grammar; source: string; path: string): tuple[tree: Node, diagnostics: seq[Diagnostic], tokens: seq[Tok], comments: seq[Tok]] =
  ## Lexes and parses; on failure returns a flat (error ...) token tree.
  let lx = lex(g, source, path)
  var eofLine = 0
  var eofCol = 0
  for i, c in source:
    discard i
    if c == '\n':
      inc eofLine
      eofCol = 0
    else:
      inc eofCol
  var p = Parser(g: g, toks: lx.tokens, farthest: -1, expected: initHashSet[string](),
    eofSpan: Span(file: path, startByte: source.len, endByte: source.len,
      startLine: eofLine, startCol: eofCol, endLine: eofLine, endCol: eofCol))
  var tree = p.parseRule(g.root)
  var diags = lx.diagnostics
  if tree.isNil and lx.tokens.len > 0 and g.tokenByName.hasKey(g.root):
    tree = p.matchToken(g.root)
  if tree.isNil:
    let errNode = newCompound("error")
    for t in lx.tokens:
      let leaf = newLeaf(t.kind, t.text, t.spec)
      leaf.span = t.span
      errNode.children.add leaf
    tree = errNode
    let at = if p.farthest >= 0 and p.farthest < lx.tokens.len: lx.tokens[p.farthest].span
      else: p.eofSpan
    let wants = sorted(toSeq(p.expected)).join(" | ")
    diags.add Diagnostic(span: at,
      message: "expected " & (if wants.len > 0: wants else: g.root),
      severity: Error)
  elif p.pos < lx.tokens.len:
    let at = lx.tokens[p.pos].span
    diags.add Diagnostic(span: at, message: "trailing input", severity: Error)
  result = (tree, diags, lx.tokens, lx.comments)

proc specForExpr(g: Grammar; e: RuleExpr; depth: int): NodeSpec

proc specsForRule(g: Grammar; name: string; depth: int): seq[NodeSpec] =
  if depth > 32:
    result = @[]
    return
  let body = g.rules[name]
  case body.kind
  of Seq:
    var spec = NodeSpec(tag: name, kind: Compound, allowExtra: true)
    for c in body.children:
      let sub = specForExpr(g, c, depth + 1)
      if sub.tag.len > 0 or sub.alts.len > 0 or sub.childSpecs.len > 0:
        spec.childSpecs.add sub
    result = @[spec]
  of Repeat:
    var spec = NodeSpec(tag: name, kind: Compound, allowExtra: true, maxChildren: -1)
    let sub = specForExpr(g, body.children[0], depth + 1)
    if sub.tag.len > 0 or sub.alts.len > 0:
      spec.childSpecs.add sub
    result = @[spec]
  of Choice:
    for alt in body.children:
      result.add specForExpr(g, alt, depth + 1)
  of Ref:
    if body.name in g.rules:
      result = specsForRule(g, body.name, depth + 1)
    else:
      result = @[NodeSpec(tag: body.name, kind: Ident)]
  of Literal:
    result = @[NodeSpec(tag: body.name, kind: Ident)]
  of Opt:
    var sub = specForExpr(g, body.children[0], depth + 1)
    sub.optional = true
    result = @[sub]
  of Field:
    result = @[specForExpr(g, body.children[0], depth + 1)]

proc specForExpr(g: Grammar; e: RuleExpr; depth: int): NodeSpec =
  case e.kind
  of Ref:
    if e.name in g.rules:
      let alts = specsForRule(g, e.name, depth + 1)
      result = if alts.len == 1: alts[0] else: NodeSpec(alts: alts)
    else:
      result = NodeSpec(tag: e.name, kind: Ident)
  of Literal:
    result = NodeSpec(tag: e.name, kind: Ident)
  of Seq:
    var spec = NodeSpec(kind: Compound, allowExtra: true)
    for c in e.children:
      let sub = specForExpr(g, c, depth + 1)
      if sub.tag.len > 0 or sub.alts.len > 0 or sub.childSpecs.len > 0:
        spec.childSpecs.add sub
    result = spec
  of Choice:
    var alts: seq[NodeSpec] = @[]
    for a in e.children:
      alts.add specForExpr(g, a, depth + 1)
    result = NodeSpec(alts: alts)
  of Repeat:
    var spec = NodeSpec(kind: Compound, allowExtra: true, maxChildren: -1)
    let sub = specForExpr(g, e.children[0], depth + 1)
    if sub.tag.len > 0 or sub.alts.len > 0:
      spec.childSpecs.add sub
    result = spec
  of Opt:
    result = specForExpr(g, e.children[0], depth + 1)
    result.optional = true
  of Field:
    result = specForExpr(g, e.children[0], depth + 1)

proc grammarSpecs*(g: Grammar): seq[NodeSpec] =
  for name in g.rules.keys:
    result.add specsForRule(g, name, 0)

proc highlightQueryFromCaptures*(caps: Table[string, string]): string =
  ## Builds a highlight query document from a grammar's (captures ...) map:
  ## one (capture (nodeType) "@name") pattern per entry, keys sorted for a
  ## deterministic document. Non-identifier node types are skipped (they
  ## cannot be written as bare pattern tags); drivers needing field or
  ## punctuation patterns override Driver.highlightQuery after creation.
  var keys: seq[string]
  for k in caps.keys:
    keys.add k
  keys.sort()
  var pats: seq[string]
  for k in keys:
    if k.len == 0 or k.anyIt(it notin Letters + Digits + {'_'}):
      continue
    pats.add "(capture (" & k & ") \"" &
      caps[k].replace("@", "\\40") & "\")"
  result = "(query" & (if pats.len > 0: " " & pats.join(" ") else: "") & ")"

proc makeSimpleDriver*(g: Grammar; extensions: openArray[string];
    languageIds: openArray[string] = []): Driver =
  ## Builds a Driver from a loaded Grammar.
  result = Driver(name: g.name, extensions: @extensions,
    languageIds: @languageIds)
  result.parse = proc(input: ParseInput): ParseResult {.closure.} =
    let (tree, diags, _, _) = parseWithGrammar(g, input.source, input.path)
    let caps = g.captures
    result = ParseResult(tree: tree, diagnostics: diags, driver: g.name, stage: Custom)
    discard caps
  result.schema = proc(): seq[NodeSpec] {.closure.} =
    result = grammarSpecs(g)
  result.captureOf = proc(n: Node): string {.closure.} =
    result = if g.captures.hasKey(n.nodeType): g.captures[n.nodeType] else: ""
  result.highlightQuery = highlightQueryFromCaptures(g.captures)

proc foldRanges*(root: Node; folds: HashSet[string]): seq[Node] =
  for n in root.descendants:
    if n.nodeType in folds:
      result.add n
