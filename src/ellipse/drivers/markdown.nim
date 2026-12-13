## Markdown driver: a hand-written, line-based parser for a deliberate
## subset of Markdown (ATX + setext headings, paragraphs, flat lists,
## fenced code, blockquotes, thematic breaks).
##
## A simple grammar driver cannot express this: the simple-driver lexer
## discards whitespace tokens (newlines included), so blank-line paragraph
## breaks and line-start constructs are invisible to its parser. Hence a
## complex driver in Nim, shaped like niftree's json/nim drivers: parse,
## schema, captureOf and render procs on one Driver object.

import std/[sequtils, strutils]
import niftree/[tree, driver]

type
  MdLine = object
    text: string        ## without trailing CR/LF
    startByte: int      ## byte offset of the line start in the source

proc isBlank(s: string): bool =
  for c in s:
    if c notin {' ', '\t'}: return false
  true

proc splitMdLines(source: string): seq[MdLine] =
  result = @[]
  var start = 0
  var i = 0
  while i <= source.len:
    if i == source.len or source[i] == '\n':
      var stop = i
      if stop > start and source[stop - 1] == '\r': dec stop
      result.add MdLine(text: source[start ..< stop], startByte: start)
      start = i + 1
    inc i

proc spanOf(lines: seq[MdLine]; first, last: int; firstCol, lastCol: int): Span =
  ## Lines are 0-based; lastCol is the column just past the content.
  result = Span(startLine: first, startCol: firstCol,
    startByte: lines[first].startByte + firstCol,
    endLine: last, endCol: lastCol,
    endByte: lines[last].startByte + lastCol)

proc strLeaf(text, tag, field: string): Node =
  result = newLeaf(String, text, tag)
  result.field = field

proc finish(n: Node; lines: seq[MdLine]; first, last: int) =
  n.span = spanOf(lines, first, last, 0, lines[last].text.len)
  n.finishSpan()

proc headingLevel(line: string): int =
  ## ATX level when the line is "# ..." style, else 0.
  var i = 0
  while i < line.len and line[i] == '#': inc i
  if i == 0 or i > 6: return
  if i < line.len and line[i] notin {' ', '\t'}: return
  result = i

proc headingText(line: string; level: int): string =
  var s = line[level .. ^1].strip()
  while s.len > 0 and s[^1] == '#':
    s = s[0 ..< s.len - 1].strip()
  result = s

proc isThematicBreak(line: string): bool =
  let s = line.strip().replace(" ", "").replace("\t", "")
  result = s.len >= 3 and (s == repeat("-", s.len) or s == repeat("*", s.len) or
    s == repeat("_", s.len))

proc setextLevel(line: string): int =
  ## 1 for ===, 2 for --- under a paragraph line, else 0.
  let s = line.strip()
  if s.len == 0: return
  if s == repeat("=", s.len): result = 1
  elif s == repeat("-", s.len): result = 2

proc fenceStart(line: string): tuple[info: string, isFence: bool] =
  let s = line.strip()
  if s.startsWith("```"):
    result = (s[3 .. ^1].strip(), true)

proc listItemText(line: string): tuple[text: string, isItem: bool] =
  ## Flat list items: "- ", "* ", "+ ", "1. ", "1) " with any indent.
  var i = 0
  while i < line.len and line[i] in {' ', '\t'}: inc i
  if i >= line.len: return
  if line[i] in {'-', '*', '+'} and i + 1 < line.len and line[i + 1] in {' ', '\t'}:
    return (line[i + 2 .. ^1].strip(), true)
  var j = i
  while j < line.len and line[j].isDigit: inc j
  if j > i and j + 1 < line.len and line[j] in {'.', ')'} and
      line[j + 1] in {' ', '\t'}:
    return (line[j + 2 .. ^1].strip(), true)

proc startsBlock(lines: seq[MdLine]; i: int): bool =
  ## True when line i begins a non-paragraph block.
  if isBlank(lines[i].text): return true
  if headingLevel(lines[i].text) > 0: return true
  if fenceStart(lines[i].text).isFence: return true
  if isThematicBreak(lines[i].text): return true
  if listItemText(lines[i].text).isItem: return true
  let s = lines[i].text.strip(leading = true)
  if s.startsWith(">"): return true
  false

proc paragraph(text: string; lines: seq[MdLine]; first, last: int): Node =
  let leaf = strLeaf(text, "text", "text")
  leaf.span = spanOf(lines, first, last, 0, lines[last].text.len)
  result = newCompound("paragraph", [leaf])
  result.span = leaf.span
  result.finishSpan()

proc parseMarkdown*(source: string; path = ""): tuple[tree: Node, diagnostics: seq[Diagnostic]] =
  let lines = splitMdLines(source)
  var children: seq[Node] = @[]
  var i = 0
  while i < lines.len:
    let line = lines[i].text
    if isBlank(line):
      inc i
      continue
    let (infoText, isFence) = fenceStart(line)
    if isFence:
      let first = i
      var contentLines: seq[string] = @[]
      inc i
      while i < lines.len and not fenceStart(lines[i].text).isFence:
        contentLines.add lines[i].text
        inc i
      let lastContent = if contentLines.len > 0: i - 1 else: first
      let last = min(i, lines.len - 1)
      let infoLeaf = strLeaf(infoText, "info", "info")
      infoLeaf.span = spanOf(lines, first, first, line.find(infoText).max(0),
        line.len)
      let contentLeaf = strLeaf(contentLines.join("\n"), "content", "content")
      contentLeaf.span = spanOf(lines, first + 1, max(first + 1, lastContent), 0,
        if contentLines.len > 0: contentLines[^1].len else: 0)
      let node = newCompound("codeblock", [infoLeaf, contentLeaf])
      node.finish(lines, first, last)
      children.add node
      if i < lines.len: inc i      # consume the closing fence
      continue
    let level = headingLevel(line)
    if level > 0:
      let lvl = newLeaf(Int, $level, "level")
      lvl.field = "level"
      lvl.span = spanOf(lines, i, i, 0, level)
      let txt = strLeaf(headingText(line, level), "headingtext", "text")
      txt.span = spanOf(lines, i, i, line.find(headingText(line, level)).max(0),
        line.len)
      let node = newCompound("heading", [lvl, txt])
      node.finish(lines, i, i)
      children.add node
      inc i
      continue
    if isThematicBreak(line):
      let node = newCompound("thematicBreak", [])
      node.finish(lines, i, i)
      children.add node
      inc i
      continue
    let (_, isItem) = listItemText(line)
    if isItem:
      let first = i
      var items: seq[Node] = @[]
      while i < lines.len:
        let (t, ok) = listItemText(lines[i].text)
        if not ok: break
        let leaf = strLeaf(t, "text", "text")
        leaf.span = spanOf(lines, i, i, 0, lines[i].text.len)
        let item = newCompound("item", [leaf])
        item.finish(lines, i, i)
        items.add item
        inc i
      let node = newCompound("list", items)
      node.finish(lines, first, i - 1)
      children.add node
      continue
    let strippedLead = line.strip(leading = true)
    if strippedLead.startsWith(">"):
      let first = i
      var inner: seq[string] = @[]
      while i < lines.len:
        let s = lines[i].text.strip(leading = true)
        if not s.startsWith(">"): break
        var t = s[1 .. ^1]
        if t.startsWith(" "): t = t[1 .. ^1]
        inner.add t
        inc i
      var paras: seq[Node] = @[]
      var run: seq[string] = @[]
      var runFirst = first
      for j, t in inner:
        if isBlank(t):
          if run.len > 0:
            paras.add paragraph(run.join(" "), lines, first + runFirst, first + j - 1)
            run = @[]
        else:
          if run.len == 0: runFirst = j
          run.add t.strip()
      if run.len > 0:
        paras.add paragraph(run.join(" "), lines, first + runFirst, first + inner.len - 1)
      let node = newCompound("blockquote", paras)
      node.finish(lines, first, i - 1)
      children.add node
      continue
    # Setext heading: one plain line followed by === or ---.
    if i + 1 < lines.len and setextLevel(lines[i + 1].text) > 0 and
        not startsBlock(lines, i):
      let lvl = setextLevel(lines[i + 1].text)
      let lvlLeaf = newLeaf(Int, $lvl, "level")
      lvlLeaf.field = "level"
      lvlLeaf.span = spanOf(lines, i + 1, i + 1, 0, lines[i + 1].text.len)
      let txt = strLeaf(line.strip(), "headingtext", "text")
      txt.span = spanOf(lines, i, i, 0, line.len)
      let node = newCompound("heading", [lvlLeaf, txt])
      node.finish(lines, i, i + 1)
      children.add node
      i += 2
      continue
    # Paragraph: consecutive plain lines, joined with single spaces.
    let first = i
    var run: seq[string] = @[]
    while i < lines.len and not startsBlock(lines, i):
      # A setext underline ends a one-line paragraph as a heading instead;
      # the check above handles it before we get here for run length 1.
      run.add lines[i].text.strip()
      inc i
    children.add paragraph(run.join(" "), lines, first, i - 1)
  result.tree = newCompound("document", children)
  if children.len > 0:
    result.tree.finishSpan()
    result.tree.span.file = path

proc textOf(n: Node; field: string): string =
  let c = n.childByField(field)
  if not c.isNil: return c.text
  for ch in n.children:
    if ch.kind != Compound: return ch.text
  ""

proc renderBlock(n: Node): string

proc renderBlock(n: Node): string =
  case n.nodeType
  of "heading":
    let level = parseInt(textOf(n, "level")).clamp(1, 6)
    result = repeat("#", level) & " " & textOf(n, "text")
  of "paragraph":
    result = textOf(n, "text")
  of "list":
    var parts: seq[string] = @[]
    for item in n.children:
      parts.add "- " & textOf(item, "text")
    result = parts.join("\n")
  of "codeblock":
    var content = textOf(n, "content")
    if content.len > 0 and not content.endsWith("\n"): content.add "\n"
    result = "```" & textOf(n, "info") & "\n" & content & "```"
  of "blockquote":
    var parts: seq[string] = @[]
    for p in n.children: parts.add renderBlock(p)
    result = parts.join("\n\n").splitLines().mapIt(
      if it.len == 0: ">" else: "> " & it).join("\n")
  of "thematicBreak":
    result = "---"
  else:
    raise newException(ValueError, "cannot render node as Markdown: " & n.nodeType)

proc renderMarkdown*(n: Node): string =
  ## Regenerates Markdown source from a Markdown-shaped tree.
  if n.isNil:
    raise newException(ValueError, "cannot render nil node as Markdown")
  if n.kind != Compound:
    return n.text
  if n.nodeType == "document":
    var parts: seq[string] = @[]
    for b in n.children: parts.add renderBlock(b)
    if parts.len == 0: return ""
    result = parts.join("\n\n") & "\n"
  else:
    result = renderBlock(n)

proc mdSpecs(): seq[NodeSpec] =
  let textSpec = NodeSpec(tag: "text", kind: String)
  let headingTextSpec = NodeSpec(tag: "headingtext", kind: String)
  let levelSpec = NodeSpec(tag: "level", kind: Int)
  let blockAlts = NodeSpec(alts: @[
    NodeSpec(tag: "heading", kind: Compound,
      childSpecs: @[levelSpec, headingTextSpec]),
    NodeSpec(tag: "paragraph", kind: Compound, childSpecs: @[textSpec]),
    NodeSpec(tag: "list", kind: Compound, childSpecs: @[
      NodeSpec(maxChildren: -1, optional: true, childSpecs: @[
        NodeSpec(tag: "item", kind: Compound, childSpecs: @[textSpec])])]),
    NodeSpec(tag: "codeblock", kind: Compound, childSpecs: @[
      NodeSpec(tag: "info", kind: String), NodeSpec(tag: "content", kind: String)]),
    NodeSpec(tag: "blockquote", kind: Compound, childSpecs: @[
      NodeSpec(maxChildren: -1, optional: true, childSpecs: @[
        NodeSpec(tag: "paragraph", kind: Compound, childSpecs: @[textSpec])])]),
    NodeSpec(tag: "thematicBreak", kind: Compound)])
  result = @[
    NodeSpec(tag: "document", kind: Compound, childSpecs: @[
      NodeSpec(maxChildren: -1, optional: true, childSpecs: @[blockAlts])]),
    # Root must match a spec; the block specs double as entry points for
    # validateTree callers that check subtrees.
    NodeSpec(tag: "heading", kind: Compound,
      childSpecs: @[levelSpec, headingTextSpec]),
    NodeSpec(tag: "paragraph", kind: Compound, childSpecs: @[textSpec]),
    NodeSpec(tag: "list", kind: Compound, childSpecs: @[
      NodeSpec(maxChildren: -1, optional: true, childSpecs: @[
        NodeSpec(tag: "item", kind: Compound, childSpecs: @[textSpec])])]),
    NodeSpec(tag: "codeblock", kind: Compound, childSpecs: @[
      NodeSpec(tag: "info", kind: String), NodeSpec(tag: "content", kind: String)]),
    NodeSpec(tag: "blockquote", kind: Compound, childSpecs: @[
      NodeSpec(maxChildren: -1, optional: true, childSpecs: @[
        NodeSpec(tag: "paragraph", kind: Compound, childSpecs: @[textSpec])])]),
    NodeSpec(tag: "thematicBreak", kind: Compound)]

const MarkdownHighlightQuery* = """
(query
  (capture (headingtext) "\40heading")
  (capture (level) "\40punctuation")
  (capture (info) "\40keyword")
  (capture (content) "\40string"))
"""

proc registerMarkdownDriver*() =
  var d = Driver(name: "markdown",
    extensions: @[".md", ".markdown"], languageIds: @["markdown"])
  d.parse = proc(input: ParseInput): ParseResult {.closure.} =
    let (tree, diags) = parseMarkdown(input.source, input.path)
    result = ParseResult(tree: tree, diagnostics: diags, driver: "markdown",
      stage: Custom)
  d.schema = proc(): seq[NodeSpec] {.closure.} =
    result = mdSpecs()
  d.captureOf = proc(n: Node): string {.closure.} =
    result = case n.nodeType
      of "headingtext": "@heading"
      of "heading": "@heading"
      of "content": "@string"
      of "info": "@keyword"
      of "level": "@number"
      else: ""
  d.render = proc(n: Node): string {.closure.} =
    result = renderMarkdown(n)
  d.highlightQuery = MarkdownHighlightQuery
  d.complete = proc(ctx: CompletionContext): seq[CompletionItem] {.closure.} =
    if ctx.slot == skStatement:
      result.add CompletionItem(label: "# heading", kind: ckForm,
        detail: "form", insertText: "# heading", caretOffset: 2, boost: 50)
      result.add CompletionItem(label: "## heading", kind: ckForm,
        detail: "form", insertText: "## heading", caretOffset: 3, boost: 45)
      result.add CompletionItem(label: "- item", kind: ckForm,
        detail: "form", insertText: "- item", caretOffset: 2, boost: 40)
      result.add CompletionItem(label: "code block", kind: ckForm,
        detail: "form",
        insertText: "\x60\x60\x60\n\n\x60\x60\x60",
        caretOffset: 4, boost: 35)
  registerDriver(d)
