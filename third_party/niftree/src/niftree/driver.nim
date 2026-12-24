## Driver interface and registry. A driver turns source text into a Node tree.

import std/[strutils, tables]
import nifkit
import ./tree

type
  ParseStage* = enum Parse, Semchecked, Custom

  Severity* = enum Hint, Info, Warning, Error

  Diagnostic* = object
    span*: Span
    message*: string
    severity*: Severity

  TextEdit* = object
    startByte*, endByte*: int
    newText*: string

  ParseInput* = object
    path*: string
    source*: string
    stage*: ParseStage
    limits*: CodecLimits
    options*: Table[string, string]

  ParseResult* = object
    tree*: Node
    diagnostics*: seq[Diagnostic]
    driver*: string
    stage*: ParseStage

  Driver* = ref object
    name*: string
    extensions*: seq[string]
    languageIds*: seq[string]
    parse*: proc(input: ParseInput): ParseResult {.closure.}
    reparse*: proc(prev: Node; edit: TextEdit; input: ParseInput): ParseResult {.closure.}
    schema*: proc(): seq[NodeSpec] {.closure.}
    captureOf*: proc(n: Node): string {.closure.}
    highlightQuery*: string
      ## Optional NIF query document (see queries.nim) assigning captures
      ## such as "@keyword" to nodes. Editors prefer it over captureOf;
      ## captureOf remains the per-node fallback (e.g. CSV numbers).
    render*: proc(n: Node): string {.closure.}
    complete*: proc(ctx: CompletionContext): seq[CompletionItem] {.closure.}
      ## Optional code-aware completion candidates for a caret context
      ## (see CompletionContext). Editors merge these with generic
      ## candidates derived from the schema and the tree, trial-validate
      ## each candidate in place, and rank by context plus the typed
      ## query. Nil means the driver offers no candidates of its own.
    slotOf*: proc(ctx: CompletionContext): SlotKind {.closure.}
      ## Optional slot classifier: which syntactic position the caret
      ## occupies (type, name, expression, statement, tag). Editors fall
      ## back to a generic guess when nil. The classifier receives the
      ## context with the editor's guess in ctx.slot; statement and tag
      ## contexts (childIndex < 0 / onTag) are editor-determined and a
      ## driver should echo them back unchanged.
    tagWordOf*: proc(n: Node): string {.closure.}
      ## Optional keyword word rendered as the first token of a compound
      ## (Nim: "var" for tag var, "return" for tag ret), or "" when the
      ## node has no editable keyword head. Editors use it to offer a
      ## caret stop on the tag itself, so keywords encoded as tags
      ## (unreachable as leaves) become ordinary editable tokens.

  NodeSpec* = object
    tag*: string
    kind*: NodeKind
    minChildren*: int
    maxChildren*: int
    childSpecs*: seq[NodeSpec]
    alts*: seq[NodeSpec]
    allowExtra*: bool
    optional*: bool

  CompletionKind* = enum
    ## Semantic class of a completion candidate. Editors rank by class
    ## in context (in a type slot every ckType outranks every other
    ## class; on a blank line ckForm forms come first).
    ckTag,      ## replaces a compound's tag (let/var/const, proc/func)
    ckType,     ## a type expression (int, seq[int], a user type name)
    ckName,     ## an identifier from the document (decl, param, field)
    ckKeyword,  ## a keyword usable as a leaf (true, nil, ...)
    ckForm,     ## a whole statement/form snippet for a pending line
    ckLiteral,  ## a literal value (number, bool, null)
    ckOperator  ## an operator leaf (+, div, ==, ...)

  CompletionItem* = object
    label*: string
      ## Display text; for ckForm the snippet's first line.
    kind*: CompletionKind
    detail*: string
      ## Short annotation shown beside the label ("type", "form", ...).
    insertText*: string
      ## Text inserted on accept; empty means insert label. For ckForm
      ## this is the whole snippet (continuation lines carry their own
      ## relative indent; editors prefix them with the line's indent).
    caretOffset*: int
      ## Rune offset inside insertText where the caret lands after
      ## accept (typically on a placeholder); -1 means the end.
    tag*: string
      ## ckTag only: the node tag to set on the context node.
    filterText*: string
      ## Text matched against the typed query; empty means label.
    boost*: int
      ## Driver rank bias (0 neutral); editors add context and
      ## match-quality scores on top.

  SlotKind* = enum
    skExpr,       ## ordinary expression/value position
    skType,       ## a type-expression position (decl/param/return type)
    skName,       ## a definition-name position (decl/param/for name)
    skTag,        ## the caret is on a compound's keyword tag
    skStatement   ## a pending/blank line: a new statement goes here

  CompletionContext* = object
    ## Everything a driver (or the editor's generic candidate gatherer)
    ## needs to offer candidates for one caret position. Built by the
    ## editor per completion request; drivers should treat it as
    ## read-only input.
    driverName*: string
    slot*: SlotKind     ## editor guess; refined through slotOf
    caretIdx*: seq[int] ## child indices of the caret node (statement:
                        ## the containing compound)
    trail*: seq[Node]   ## root..caret node (tag: ..compound;
                        ## statement: ..containing compound)
    parentType*: string ## caret node's parent type (empty at root or
                        ## for statement contexts)
    nodeType*: string   ## caret node type
    field*: string      ## caret node's field within its parent
    childIndex*: int    ## caret node's index in its parent (-1 root,
                        ## statement contexts, bracket gaps)
    leafKind*: NodeKind
    leafText*: string   ## current token text (tag word for skTag)
    query*: string      ## text being completed (token or pending text)
    source*: string     ## full displayed source

var registry* {.global.}: seq[Driver] = @[]

proc registerDriver*(d: Driver) =
  for i, x in registry:
    if x.name == d.name:
      registry[i] = d
      return
  registry.add d

proc allDrivers*(): seq[Driver] =
  result = registry

proc driverByName*(name: string): Driver =
  result = nil
  for d in registry:
    if d.name == name:
      result = d
      break

proc driverForPath*(path: string): Driver =
  result = nil
  let ext = path.toLowerAscii
  for d in registry:
    if not result.isNil: break
    for e in d.extensions:
      if ext.endsWith(e.toLowerAscii):
        result = d
        break

proc driverForLanguage*(languageId: string): Driver =
  result = nil
  for d in registry:
    if languageId in d.languageIds:
      result = d
      break

proc parseWith*(d: Driver; input: ParseInput): ParseResult =
  if d.isNil:
    result = ParseResult(tree: nil, driver: "", stage: input.stage,
      diagnostics: @[Diagnostic(message: "no driver for path: " & input.path,
        severity: Error)])
    return
  if d.parse.isNil:
    result = ParseResult(tree: nil, driver: d.name, stage: input.stage,
      diagnostics: @[Diagnostic(message: "driver " & d.name & " has no parse proc",
        severity: Error)])
    return
  result = d.parse(input)
  if result.driver.len == 0: result.driver = d.name

proc renderSource*(d: Driver; n: Node): string =
  ## Renders a tree back to source text via the driver's render proc.
  if d.isNil or d.render.isNil:
    raise newException(ValueError, "driver has no render proc")
  result = d.render(n)

proc parseSource*(input: ParseInput): ParseResult =
  ## Dispatches by extension, then languageId option, then name option.
  var d = driverForPath(input.path)
  if d.isNil and input.options.hasKey("languageId"):
    d = driverForLanguage(input.options["languageId"])
  if d.isNil and input.options.hasKey("driver"):
    d = driverByName(input.options["driver"])
  result = parseWith(d, input)

proc hasErrors*(r: ParseResult): bool =
  result = false
  for dg in r.diagnostics:
    if dg.severity == Error:
      result = true
      break

proc driverCompletions*(d: Driver; ctx: CompletionContext): seq[CompletionItem] =
  ## The driver's own completion candidates for ctx (empty when the
  ## driver has no complete proc).
  if not d.isNil and not d.complete.isNil:
    result = d.complete(ctx)

proc driverSlot*(d: Driver; ctx: CompletionContext): SlotKind =
  ## The slot for ctx: the driver's slotOf verdict when it has one,
  ## else the editor's generic guess already in ctx.slot.
  result = ctx.slot
  if not d.isNil and not d.slotOf.isNil:
    result = d.slotOf(ctx)

proc driverTagWord*(d: Driver; n: Node): string =
  ## The keyword word rendered at the head of n per the driver's
  ## tagWordOf, or "" when the node has no editable tag stop.
  if not d.isNil and not d.tagWordOf.isNil:
    result = d.tagWordOf(n)

proc errorResult*(driver: string; stage: ParseStage; message: string): ParseResult =
  result = ParseResult(driver: driver, stage: stage,
    diagnostics: @[Diagnostic(message: message, severity: Error)])
