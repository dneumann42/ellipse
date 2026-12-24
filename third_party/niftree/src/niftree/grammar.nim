## Simple-driver grammar format: a plain NIF document describing tokens and rules.
##
## (grammar
##   (name "json") (root value)
##   (tokens
##     (token string (string))
##     (token number (number))
##     (token keyword (literal "true" "false" "null"))
##     (token punct (literal "{" "}" "[" "]" "," ":"))
##     (token ws (whitespace))
##     (token comment (linecomment "//")))
##   (rules
##     (rule value (choice string number object array keyword))
##     (rule object (seq "{" (repeat pair (sep ",")) "}"))
##     (rule pair (seq (field key string) ":" (field value value))))
##   (captures (string "@string") (number "@number"))
##   (folds object array))
##
## Rule bodies: bare ident = token or rule reference, string = literal token
## text, (seq ...), (choice ...), (repeat expr) / (repeat expr (sep expr)),
## (opt expr), (field name expr). seq/repeat rules produce a compound node
## tagged with the rule name; choice/ref rules are transparent.

import std/[sets, strutils, tables]
import ./[tree, nifdecode]

type
  TokenSpecKind* = enum
    String, Number, Literals, Charset, Whitespace,
    LineComment, BlockComment, ErrorLit

  TokenSpec* = object
    name*: string
    kind*: TokenSpecKind
    literals*: seq[string]
    startSet*: set[char]
    contSet*: set[char]
    commentStart*: string
    commentEnd*: string

  RuleExprKind* = enum Ref, Literal, Seq, Choice, Repeat, Opt, Field

  RuleExpr* = ref object
    kind*: RuleExprKind
    name*: string
    children*: seq[RuleExpr]
    sep*: RuleExpr

  Grammar* = ref object
    name*: string
    root*: string
    tokens*: seq[TokenSpec]
    tokenByName*: Table[string, TokenSpec]
    rules*: Table[string, RuleExpr]
    captures*: Table[string, string]
    folds*: HashSet[string]

proc grammarError(msg: string) {.noreturn.} =
  raise newException(ValueError, "grammar: " & msg)

proc parseCharset(s: string): set[char] =
  var i = 0
  while i < s.len:
    if i + 2 < s.len and s[i + 1] == '-':
      for c in s[i] .. s[i + 2]:
        result.incl c
      i += 3
    else:
      result.incl s[i]
      inc i

proc exprFrom(n: Node): RuleExpr =
  if n.kind == Ident:
    result = RuleExpr(kind: Ref, name: n.text)
    return
  if n.kind == String:
    result = RuleExpr(kind: Literal, name: n.text)
    return
  if n.kind != Compound or n.children.len == 0:
    grammarError("bad rule expression: " & n.nodeType)
  case n.tag
  of "seq", "choice":
    result = RuleExpr(kind: if n.tag == "seq": Seq else: Choice)
    for c in n.children:
      result.children.add exprFrom(c)
  of "repeat":
    result = RuleExpr(kind: Repeat)
    result.children.add exprFrom(n.children[0])
    for c in n.children[1 .. ^1]:
      if c.kind == Compound and c.tag == "sep" and c.children.len == 1:
        result.sep = exprFrom(c.children[0])
      else:
        grammarError("repeat expects (sep expr)")
  of "opt":
    result = RuleExpr(kind: Opt)
    result.children.add exprFrom(n.children[0])
  of "field":
    result = RuleExpr(kind: Field, name: n.children[0].text)
    result.children.add exprFrom(n.children[1])
  else:
    grammarError("unknown rule form: " & n.tag)

proc specFrom(n: Node): TokenSpec =
  result.name = n.children[0].text
  let body = n.children[1]
  if body.kind != Compound:
    grammarError("token body must be a compound")
  case body.tag
  of "string": result.kind = String
  of "number": result.kind = Number
  of "whitespace": result.kind = Whitespace
  of "literal":
    result.kind = Literals
    for c in body.children:
      result.literals.add c.text
  of "charset":
    result.kind = Charset
    result.startSet = parseCharset(body.children[0].text)
    result.contSet = if body.children.len > 1: parseCharset(body.children[1].text)
      else: result.startSet
  of "linecomment":
    result.kind = LineComment
    result.commentStart = body.children[0].text
  of "blockcomment":
    result.kind = BlockComment
    result.commentStart = body.children[0].text
    result.commentEnd = body.children[1].text
  else:
    grammarError("unknown token kind: " & body.tag)

proc loadGrammar*(text: string): Grammar =
  ## Parses and validates a grammar document. Raises ValueError on problems.
  let root = decodeNifTree(text)
  if root.tag != "grammar":
    grammarError("root must be (grammar ...)")
  result = Grammar(tokenByName: initTable[string, TokenSpec](),
    rules: initTable[string, RuleExpr](), captures: initTable[string, string](),
    folds: initHashSet[string]())
  for section in root.children:
    if section.kind != Compound: continue
    case section.tag
    of "name":
      result.name = section.children[0].text
    of "root":
      result.root = section.children[0].text
    of "tokens":
      for t in section.children:
        let spec = specFrom(t)
        if result.tokenByName.hasKey(spec.name):
          grammarError("duplicate token: " & spec.name)
        result.tokens.add spec
        result.tokenByName[spec.name] = spec
    of "rules":
      for r in section.children:
        let nm = r.children[0].text
        if result.rules.hasKey(nm):
          grammarError("duplicate rule: " & nm)
        result.rules[nm] = exprFrom(r.children[1])
    of "captures":
      for c in section.children:
        if c.children.len >= 2:
          result.captures[c.children[0].text] = c.children[1].text
        elif c.children.len == 1:
          result.captures[c.tag] = c.children[0].text
    of "folds":
      for c in section.children:
        result.folds.incl c.text
    else:
      discard
  if result.root.len == 0:
    grammarError("missing (root ...)")
  if not result.rules.hasKey(result.root) and not result.tokenByName.hasKey(result.root):
    grammarError("root rule not defined: " & result.root)
  let g = result
  var problems: seq[string] = @[]
  proc checkRef(e: RuleExpr; ctx: string) =
    case e.kind
    of Ref:
      if not g.tokenByName.hasKey(e.name) and not g.rules.hasKey(e.name):
        problems.add(ctx & ": undefined ref " & e.name)
    of Seq, Choice, Opt, Field, Repeat:
      for c in e.children: checkRef(c, ctx)
    of Literal: discard
    if not e.sep.isNil: checkRef(e.sep, ctx)
  for nm, e in result.rules:
    checkRef(e, nm)
  if problems.len > 0:
    grammarError(problems.join("; "))
