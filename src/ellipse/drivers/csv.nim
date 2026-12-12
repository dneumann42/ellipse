## CSV/TSV driver: a small hand-written line driver.
##
## Tree shape: (document (table (row (cell "...") ...)+)). Blank lines are
## skipped (documented subset); a trailing newline does not add a row.
## The delimiter is a tab for .tsv paths, a comma otherwise, overridable
## with options["delimiter"].

import std/[strutils, tables]
import niftree/[tree, driver]

proc parseCsv*(source: string; path: string; delim: char):
    tuple[tree: Node, diagnostics: seq[Diagnostic]] =
  var rows: seq[Node] = @[]
  var i = 0
  var line = 0
  var lineStart = 0
  proc span(a, b, la, lb: int): Span =
    Span(file: path, startByte: a, endByte: b, startLine: la, startCol: a - lineStart,
      endLine: lb, endCol: b - lineStart)
  while i < source.len:
    # Skip blank lines (a lone newline or CRLF).
    if source[i] == '\n':
      inc i; inc line; lineStart = i
      continue
    if source[i] == '\r' and i + 1 < source.len and source[i + 1] == '\n':
      i += 2; inc line; lineStart = i
      continue
    var cells: seq[Node] = @[]
    let rowLine = line
    let rowStart = i
    var rowEnd = i
    while true:
      let cellStart = i
      let cellLine = line
      var text = ""
      if i < source.len and source[i] == '"':
        inc i
        while i < source.len:
          if source[i] == '"':
            if i + 1 < source.len and source[i + 1] == '"':
              text.add '"'
              i += 2
            else:
              inc i
              break
          else:
            if source[i] == '\n':
              inc line; lineStart = i + 1
            text.add source[i]
            inc i
        # Anything up to the delimiter/newline after a closing quote is
        # skipped (lenient subset).
        while i < source.len and source[i] != delim and source[i] != '\n' and
            source[i] != '\r':
          inc i
      else:
        while i < source.len and source[i] != delim and source[i] != '\n':
          if source[i] == '\r' and i + 1 < source.len and source[i + 1] == '\n':
            break
          text.add source[i]
          inc i
      let cell = newLeaf(String, text, "cell")
      cell.span = span(cellStart, i, cellLine, line)
      cells.add cell
      rowEnd = i
      if i < source.len and source[i] == delim:
        inc i
        continue
      break
    if i < source.len and source[i] == '\r' and i + 1 < source.len and
        source[i + 1] == '\n':
      i += 2
    elif i < source.len and source[i] == '\n':
      inc i
    if i > rowStart:
      inc line
      lineStart = i
    let row = newCompound("row", cells)
    row.span = span(rowStart, rowEnd, rowLine, line - 1)
    rows.add row
  if rows.len > 1:
    # First row is the header: mark its cells so highlight queries (and
    # captureOf) can tell them from data cells. Rendering ignores field.
    for cell in rows[0].children:
      cell.field = "header"
  let table = newCompound("table", rows)
  if rows.len > 0:
    table.span = rows[0].span
    table.span.endByte = rows[^1].span.endByte
    table.span.endLine = rows[^1].span.endLine
    table.span.endCol = rows[^1].span.endCol
  result.tree = newCompound("document", [table])
  result.tree.finishSpan()

proc escapeCell(s: string; delim: char): string =
  if s.find(delim) < 0 and s.find('"') < 0 and s.find('\n') < 0 and
      s.find('\r') < 0:
    return s
  result = "\""
  for c in s:
    if c == '"': result.add "\"\""
    else: result.add c
  result.add "\""

proc renderCsv*(n: Node; delim = ','): string =
  ## Regenerates CSV source from a (document (table (row (cell)*)*)) tree.
  if n.isNil:
    raise newException(ValueError, "cannot render nil node as CSV")
  if n.nodeType == "cell":
    return escapeCell(n.text, delim)
  let table = if n.nodeType == "document":
    (if n.children.len > 0: n.children[0] else: nil)
  else:
    n
  if table.isNil: return ""
  var rows: seq[string] = @[]
  for row in table.children:
    var cells: seq[string] = @[]
    for cell in row.children:
      cells.add escapeCell(cell.text, delim)
    rows.add cells.join($delim)
  if rows.len == 0: return ""
  result = rows.join("\n") & "\n"

proc csvSpecs(): seq[NodeSpec] =
  let cellSpec = NodeSpec(tag: "cell", kind: String)
  let rowSpec = NodeSpec(tag: "row", kind: Compound, childSpecs: @[
    NodeSpec(maxChildren: -1, optional: true, childSpecs: @[cellSpec])])
  let tableSpec = NodeSpec(tag: "table", kind: Compound, childSpecs: @[
    NodeSpec(maxChildren: -1, optional: true, childSpecs: @[rowSpec])])
  result = @[
    NodeSpec(tag: "document", kind: Compound, childSpecs: @[tableSpec]),
    tableSpec, rowSpec]

proc isNumberText(s: string): bool =
  let t = s.strip()
  if t.len == 0: return false
  try:
    discard parseFloat(t)
    return true
  except ValueError:
    return false

const CsvHighlightQuery* =
  "(query (field \"header\" (capture (cell) \"\\40property\")))"

proc registerCsvDriver*() =
  var d = Driver(name: "csv", extensions: @[".csv", ".tsv"],
    languageIds: @["csv", "tsv"])
  d.parse = proc(input: ParseInput): ParseResult {.closure.} =
    var delim = if input.path.toLowerAscii.endsWith(".tsv"): '\t' else: ','
    if input.options.len > 0 and input.options.hasKey("delimiter") and
        input.options["delimiter"].len > 0:
      delim = input.options["delimiter"][0]
    let (tree, diags) = parseCsv(input.source, input.path, delim)
    result = ParseResult(tree: tree, diagnostics: diags, driver: "csv",
      stage: Custom)
  d.schema = proc(): seq[NodeSpec] {.closure.} =
    result = csvSpecs()
  d.captureOf = proc(n: Node): string {.closure.} =
    if n.field == "header":
      result = "@property"
    elif n.nodeType == "cell" and isNumberText(n.text):
      result = "@number"
  d.render = proc(n: Node): string {.closure.} =
    result = renderCsv(n)
  d.highlightQuery = CsvHighlightQuery
  registerDriver(d)
