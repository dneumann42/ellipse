## TOML driver: a simple grammar driver plus a hand-written renderer,
## shaped like niftree's json driver.
##
## Subset notes (v1): basic strings only (no literal '...' strings),
## no datetimes, dotted keys supported in headers and pairs. Newlines are
## whitespace to the simple-driver lexer, so the grammar cannot enforce
## "one pair per line"; the renderer always emits one pair per line.

import std/strutils
import niftree/[tree, driver, grammar, simpledriver]

const TomlGrammar* = """
(grammar
  (name "toml")
  (root document)
  (tokens
    (token ws (whitespace))
    (token comment (linecomment "#"))
    (token string (string))
    (token number (number))
    (token keyword (literal "true" "false"))
    (token barekey (charset "A-Za-z0-9_-" "A-Za-z0-9_-"))
    (token punct (literal "=" "," "\5B" "\5D" "\7B" "\7D" ".")))
  (rules
    (rule document (seq (repeat entry)))
    (rule entry (choice pair tableheader arrayheader))
    (rule pair (seq (field key key) "=" (field value value)))
    (rule key (choice dottedkey string barekey number))
    (rule dottedkey (repeat barekey (sep ".")))
    (rule tableheader (seq "\5B" (field key key) "\5D"))
    (rule arrayheader (seq "\5B" "\5B" (field key key) "\5D" "\5D"))
    (rule value (choice string number keyword array inlinetable))
    (rule array (seq "\5B" (opt (repeat value (sep ","))) "\5D"))
    (rule inlinetable (seq "\7B" (opt (repeat pair (sep ","))) "\7D")))
  (captures (string "\40string") (number "\40number") (keyword "\40constant"))
  (folds array inlinetable))
"""

proc escapeTomlString(s: string): string =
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
  result = n.kind != Compound and n.tag in ["=", ",", "[", "]", "{", "}", "."]

proc renderTomlValue(n: Node): string
proc renderTomlEntry(n: Node): string

proc renderTomlKey(n: Node): string =
  case n.nodeType
  of "dottedkey":
    var parts: seq[string] = @[]
    for c in n.children:
      if not c.isPunctLeaf: parts.add renderTomlKey(c)
    result = parts.join(".")
  of "string":
    result = escapeTomlString(n.text)
  else:
    result = n.text

proc nonPunct(n: Node): seq[Node] =
  for c in n.children:
    if not c.isPunctLeaf: result.add c

proc renderTomlValue(n: Node): string =
  if n.isNil:
    raise newException(ValueError, "cannot render nil node as TOML")
  case n.nodeType
  of "string":
    result = escapeTomlString(n.text)
  of "number", "keyword", "barekey":
    result = n.text
  of "array":
    var parts: seq[string] = @[]
    for c in n.nonPunct: parts.add renderTomlValue(c)
    result = "[" & parts.join(", ") & "]"
  of "inlinetable":
    var parts: seq[string] = @[]
    for c in n.nonPunct: parts.add renderTomlEntry(c)
    result = "{" & parts.join(", ") & "}"
  else:
    raise newException(ValueError, "cannot render node as TOML value: " & n.nodeType)

proc renderTomlEntry(n: Node): string =
  case n.nodeType
  of "pair":
    let key = n.childByField("key")
    let value = n.childByField("value")
    if key.isNil or value.isNil:
      raise newException(ValueError, "malformed pair node")
    result = renderTomlKey(key) & " = " & renderTomlValue(value)
  of "tableheader":
    result = "[" & renderTomlKey(n.childByField("key")) & "]"
  of "arrayheader":
    result = "[[" & renderTomlKey(n.childByField("key")) & "]]"
  else:
    raise newException(ValueError, "cannot render node as TOML entry: " & n.nodeType)

proc renderToml*(n: Node): string =
  ## Regenerates TOML source from a TOML-shaped tree, one pair per line.
  if n.isNil:
    raise newException(ValueError, "cannot render nil node as TOML")
  if n.nodeType == "document":
    var parts: seq[string] = @[]
    for c in n.children:
      if c.kind == Compound: parts.add renderTomlEntry(c)
    if parts.len == 0: return ""
    result = parts.join("\n") & "\n"
  else:
    result = renderTomlEntry(n)

const TomlHighlightQuery* = """
(query
  (field "key" (capture (dottedkey) "\40property"))
  (field "key" (capture (string) "\40property"))
  (field "key" (capture (barekey) "\40property"))
  (field "key" (capture (number) "\40property"))
  (capture (string) "\40string")
  (capture (number) "\40number")
  (capture (keyword) "\40constant")
  (capture "=" "\40punctuation")
  (capture "," "\40punctuation")
  (capture "." "\40punctuation")
  (capture "\5B" "\40punctuation")
  (capture "\5D" "\40punctuation")
  (capture "\7B" "\40punctuation")
  (capture "\7D" "\40punctuation"))
"""

proc registerTomlDriver*() =
  let g = loadGrammar(TomlGrammar)
  let d = makeSimpleDriver(g, [".toml"], ["toml"])
  d.highlightQuery = TomlHighlightQuery
  let baseCapture = d.captureOf
  d.captureOf = proc(n: Node): string {.closure.} =
    if n.field == "key":
      result = "@property"
      return
    result = baseCapture(n)
  d.render = proc(n: Node): string {.closure.} =
    result = if n.kind != Compound: renderTomlValue(n) else: renderToml(n)
  d.complete = proc(ctx: CompletionContext): seq[CompletionItem] {.closure.} =
    if ctx.slot == skStatement:
      result.add CompletionItem(label: "key = value", kind: ckForm,
        detail: "form", insertText: "key = value", caretOffset: 0, boost: 50)
      result.add CompletionItem(label: "[section]", kind: ckForm,
        detail: "form", insertText: "[section]", caretOffset: 1, boost: 45)
  registerDriver(d)
