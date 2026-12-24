## Parse-stage Nim tree -> Nim source text.
##
## Layouts follow the nifler bridge shapes: routines are 9-slot
## [name, export, pattern, generics, params, return, pragmas, effects, body],
## declarations are 5-slot [name, export, pragmas, type, value], type nodes
## are [name, export, generics, pragmas, type]. Semchecked (nim2 dialect)
## trees render best-effort only.

import std/strutils
import ../tree

proc rnode(n: Node; level: int): string

proc isEmptyN(n: Node): bool =
  result = n.isNil or n.kind == Empty

proc childAt(n: Node; i: int): Node =
  result = nil
  if not n.isNil and i >= 0 and i < n.children.len:
    result = n.children[i]

proc ind(level: int): string =
  result = repeat("  ", level)

proc escapeStringBody(s: string): string =
  const Hex = "0123456789ABCDEF"
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\b': result.add "\\b"
    of '\f': result.add "\\f"
    of '\a': result.add "\\a"
    of '\v': result.add "\\v"
    else:
      if ord(c) < 32 or ord(c) == 127:
        result.add "\\x"
        result.add Hex[ord(c) shr 4]
        result.add Hex[ord(c) and 15]
      else:
        result.add c

proc escapeCharBody(s: string): string =
  const Hex = "0123456789ABCDEF"
  for c in s:
    case c
    of '\'': result.add "\\'"
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\b': result.add "\\b"
    of '\f': result.add "\\f"
    of '\a': result.add "\\a"
    of '\v': result.add "\\v"
    else:
      if ord(c) < 32 or ord(c) == 127:
        result.add "\\x"
        result.add Hex[ord(c) shr 4]
        result.add Hex[ord(c) and 15]
      else:
        result.add c

proc renderLeaf(n: Node): string =
  case n.kind
  of String:
    result = "\"" & escapeStringBody(n.text) & "\""
  of Char:
    result = "'" & escapeCharBody(n.text) & "'"
  of Int, UInt, Float, Ident, Symbol, SymbolDef:
    result = n.text
  of Empty:
    result = ""
  of Error:
    raise newException(ValueError, "cannot render error node")
  of Compound:
    result = ""

proc opPrec(op: string): int =
  result = 4
  case op
  of "..", "..<":
    result = 1
  of "==", "!=", "<", ">", "<=", ">=", "in", "notin", "is", "isnot", "as":
    result = 2
  of "&":
    result = 3
  of "+", "-", "or", "xor":
    result = 4
  of "*", "/", "div", "mod", "shl", "shr", "and":
    result = 5
  of "^":
    result = 6
  else:
    discard

proc isInfix(n: Node): bool =
  result = not n.isNil and n.kind == Compound and n.tag == "infix" and
    n.children.len == 3

proc infixNeedsParens(parentOp: string; child: Node; isRight: bool): bool =
  result = false
  if not child.isInfix: return
  let cp = opPrec(child.children[0].text)
  let pp = opPrec(parentOp)
  result = cp < pp or (isRight and cp == pp and parentOp != "^")

proc renderOperand(n: Node; level: int; parens: bool): string =
  result = rnode(n, level)
  if parens:
    result = "(" & result & ")"

proc calleeText(n: Node; level: int): string =
  result = rnode(n, level)
  if not n.isNil and n.kind == Compound and n.tag in ["infix", "prefix"]:
    result = "(" & result & ")"

proc pragmaItems(n: Node; level: int): seq[string] =
  result = @[]
  if n.isNil or n.kind != Compound: return
  if n.tag in ["pragmas", "effects"]:
    for c in n.children:
      result.add rnode(c, level)

proc pragmasSuffix(items: seq[string]): string =
  result = ""
  if items.len > 0:
    result = " {." & items.join(", ") & ".}"

proc isBlockOperand(n: Node): bool

proc renderedList(children: seq[Node]; level: int): seq[string] =
  result = @[]
  for c in children:
    if not c.isNil:
      if isBlockOperand(c):
        result.add "(" & rnode(c, level) & ")"
      else:
        result.add rnode(c, level)

proc declCore(n: Node; level: int; includeValue = true): string =
  var parts = ""
  let name = childAt(n, 0)
  if not name.isEmptyN:
    parts.add rnode(name, level)
  if not childAt(n, 1).isEmptyN:
    parts.add "*"
  parts.add pragmasSuffix(pragmaItems(childAt(n, 2), level))
  let typ = childAt(n, 3)
  if not typ.isEmptyN:
    parts.add ": " & rnode(typ, level)
  if includeValue:
    let val = childAt(n, 4)
    if not val.isEmptyN:
      parts.add " = " & rnode(val, level)
  result = parts

proc renderStmt(n: Node; level: int): string

proc renderBody(body: Node; level: int): string =
  result = ind(level) & "discard"
  if body.isNil or body.kind == Empty: return
  if body.tag == "stmts":
    var lines: seq[string] = @[]
    for c in body.children:
      if not c.isNil:
        lines.add ind(level) & renderStmt(c, level)
    if lines.len > 0:
      result = lines.join("\n")
    return
  result = ind(level) & renderStmt(body, level)

proc renderStmt(n: Node; level: int): string =
  if not n.isNil and n.tag == "call" and n.children.len == 2 and
      not n.children[1].isNil and n.children[1].tag == "stmts":
    result = rnode(n.children[0], level) & ":\n" &
      renderBody(n.children[1], level + 1)
    return
  result = rnode(n, level)

proc paramsText(params: Node; level: int): string =
  result = "("
  if not params.isEmptyN:
    result.add renderedList(params.children, level).join(", ")
  result.add ")"

proc genericsText(gen: Node; level: int): string =
  result = ""
  if not gen.isEmptyN and gen.tag == "typevars":
    result = "[" & renderedList(gen.children, level).join(", ") & "]"

proc routinePragmas(n: Node; level: int): string =
  var items: seq[string] = @[]
  for i in 6 .. 7:
    items.add pragmaItems(childAt(n, i), level)
  result = pragmasSuffix(items)

proc renderRoutine(n: Node; level: int): string =
  var s = n.tag
  let name = childAt(n, 0)
  if not name.isEmptyN:
    s.add " " & rnode(name, level)
    if not childAt(n, 1).isEmptyN:
      s.add "*"
  s.add genericsText(childAt(n, 3), level)
  s.add paramsText(childAt(n, 4), level)
  let ret = childAt(n, 5)
  if not ret.isEmptyN:
    s.add ": " & rnode(ret, level)
  s.add routinePragmas(n, level)
  let body = childAt(n, 8)
  if not body.isEmptyN:
    s.add " =\n" & renderBody(body, level + 1)
  result = s

proc renderProcType(n: Node; level: int): string =
  result = if n.tag == "itertype": "iterator" else: "proc"
  var paramsIdx = -1
  var pragItems: seq[string] = @[]
  for i, c in n.children:
    if c.tag == "params":
      paramsIdx = i
    elif c.tag == "pragmas":
      pragItems.add pragmaItems(c, level)
  let params = if paramsIdx >= 0: n.children[paramsIdx] else: nil
  result.add paramsText(params, level)
  if paramsIdx >= 0 and paramsIdx + 1 < n.children.len:
    let ret = n.children[paramsIdx + 1]
    if not ret.isEmptyN and ret.tag != "pragmas" and
        not (ret.kind == Symbol and ret.text.len > 0 and
          ret.text[0] == '.'):
      result.add ": " & rnode(ret, level)
  result.add pragmasSuffix(pragItems)

proc renderIf(n: Node; level: int; firstWord: string): string =
  var lines: seq[string] = @[]
  for i, br in n.children:
    if br.tag == "elif":
      let kw = if i == 0: firstWord else: "elif"
      lines.add ind(level) & kw & " " & rnode(childAt(br, 0), level) & ":"
      lines.add renderBody(childAt(br, 1), level + 1)
    elif br.tag == "else":
      lines.add ind(level) & "else:"
      lines.add renderBody(childAt(br, 0), level + 1)
    else:
      lines.add ind(level) & rnode(br, level)
  result = lines.join("\n")
  if result.startsWith(ind(level)):
    result = result[ind(level).len .. ^1]

proc renderCase(n: Node; level: int): string =
  var lines: seq[string] =
    @[ind(level) & "case " & rnode(childAt(n, 0), level) & ":"]
  for br in n.children[1 .. ^1]:
    if br.tag == "of":
      let ranges = childAt(br, 0)
      let pats = if ranges.isNil: "" else:
        renderedList(ranges.children, level).join(", ")
      lines.add ind(level) & "of " & pats & ":"
      lines.add renderBody(childAt(br, 1), level + 1)
    elif br.tag == "else":
      lines.add ind(level) & "else:"
      lines.add renderBody(childAt(br, 0), level + 1)
    else:
      lines.add ind(level) & rnode(br, level)
  result = lines.join("\n")
  if result.startsWith(ind(level)):
    result = result[ind(level).len .. ^1]

proc renderFor(n: Node; level: int): string =
  let unpack = childAt(n, 1)
  var names: seq[string] = @[]
  if not unpack.isNil:
    for d in unpack.children:
      names.add rnode(childAt(d, 0), level)
  var varPart = names.join(", ")
  if not unpack.isNil and unpack.tag == "unpacktup":
    varPart = "(" & varPart & ")"
  result = "for " & varPart & " in " & rnode(childAt(n, 0), level) &
    ":\n" & renderBody(childAt(n, 2), level + 1)

proc renderTry(n: Node; level: int): string =
  var lines: seq[string] = @[ind(level) & "try:"]
  if n.children.len > 0:
    lines.add renderBody(n.children[0], level + 1)
  for br in n.children[1 .. ^1]:
    if br.tag == "except":
      var header = ind(level) & "except"
      var bodyIdx = 0
      if br.children.len >= 2:
        header.add " " & rnode(br.children[0], level)
        bodyIdx = 1
      lines.add header & ":"
      lines.add renderBody(childAt(br, bodyIdx), level + 1)
    elif br.tag == "fin":
      lines.add ind(level) & "finally:"
      lines.add renderBody(childAt(br, 0), level + 1)
    else:
      lines.add ind(level) & rnode(br, level)
  result = lines.join("\n")
  if result.startsWith(ind(level)):
    result = result[ind(level).len .. ^1]

proc renderBlock(n: Node; level: int): string =
  var header = "block"
  let label = childAt(n, 0)
  if not label.isEmptyN:
    header.add " " & rnode(label, level)
  result = header & ":\n" & renderBody(childAt(n, 1), level + 1)

proc renderObject(n: Node; level: int): string =
  var base = ""
  var pragItems: seq[string] = @[]
  var fields: seq[string] = @[]
  for i, c in n.children:
    if c.tag == "fld":
      fields.add ind(level + 1) & declCore(c, level + 1)
    elif c.tag == "pragmas":
      pragItems.add pragmaItems(c, level)
    elif i == 0 and not c.isEmptyN:
      base = rnode(c, level)
    elif not c.isEmptyN:
      fields.add ind(level + 1) & rnode(c, level + 1)
  result = "object"
  if base.len > 0:
    result.add " of " & base
  result.add pragmasSuffix(pragItems)
  if fields.len > 0:
    result.add "\n" & fields.join("\n")

proc efldText(n: Node; level: int): string =
  result = rnode(childAt(n, 0), level)
  if not childAt(n, 1).isEmptyN:
    result.add "*"
  result.add pragmasSuffix(pragmaItems(childAt(n, 2), level))
  let val = childAt(n, 4)
  if not val.isEmptyN:
    result.add " = " & rnode(val, level)

proc renderEnum(n: Node; level: int): string =
  result = "enum"
  var fields: seq[string] = @[]
  for c in n.children[1 .. ^1]:
    fields.add efldText(c, level)
  if fields.len > 0:
    result.add "\n" & ind(level + 1) & fields.join(", ")

proc renderTypeDecl(n: Node; level: int): string =
  result = "type " & rnode(childAt(n, 0), level)
  if not childAt(n, 1).isEmptyN:
    result.add "*"
  result.add genericsText(childAt(n, 2), level)
  result.add pragmasSuffix(pragmaItems(childAt(n, 3), level))
  let typ = childAt(n, 4)
  if not typ.isEmptyN:
    result.add " = " & rnode(typ, level)

proc renderPath(n: Node; level: int): string =
  if not n.isNil and n.tag == "infix" and n.children.len == 3:
    let op = n.children[0].text
    if op == "/":
      let rhs = n.children[2]
      if not rhs.isNil and rhs.tag == "bracket":
        return renderPath(n.children[1], level) & "/[" &
          renderedList(rhs.children, level).join(", ") & "]"
      return renderPath(n.children[1], level) & "/" &
        renderPath(n.children[2], level)
    if op == "as":
      return renderPath(n.children[1], level) & " as " &
        rnode(n.children[2], level)
  result = rnode(n, level)

proc renderCall(n: Node; level: int): string =
  let callee = childAt(n, 0)
  var args: seq[Node] = @[]
  for i in 1 ..< n.children.len:
    args.add n.children[i]
  var doIdx = -1
  for i, a in args:
    if not a.isNil and a.tag == "do":
      doIdx = i
      break
  if doIdx >= 0:
    var s = calleeText(callee, level)
    if doIdx > 0:
      s.add "(" & renderedList(args[0 ..< doIdx], level).join(", ") & ")"
    let doNode = args[doIdx]
    s.add " do"
    let dparams = childAt(doNode, 0)
    let dret = childAt(doNode, 1)
    if not dparams.isEmptyN and (dparams.children.len > 0 or
        not dret.isEmptyN):
      s.add paramsText(dparams, level)
      if not dret.isEmptyN:
        s.add ": " & rnode(dret, level)
    result = s & ":\n" & renderBody(childAt(doNode, 2), level + 1)
    return
  if args.len > 0 and not args[^1].isNil and args[^1].tag == "stmts":
    let body = args[^1]
    let pre = args[0 ..< args.len - 1]
    if pre.len == 0:
      result = rnode(callee, level) & " do:\n" &
        renderBody(body, level + 1)
      return
    if pre.len == 1 and not pre[0].isNil and pre[0].tag == "infix" and
        pre[0].children.len == 3 and pre[0].children[0].text == "->":
      result = rnode(callee, level) & " " & rnode(pre[0], level) &
        ":\n" & renderBody(body, level + 1)
      return
    result = calleeText(callee, level) & "(" &
      renderedList(pre, level).join(", ") & "):\n" &
      renderBody(body, level + 1)
    return
  let argTexts = renderedList(args, level + 1)
  var multiline = false
  for t in argTexts:
    if t.contains('\n'):
      multiline = true
      break
  if multiline:
    var lines: seq[string] = @[]
    for t in argTexts:
      lines.add ind(level + 1) & t
    result = calleeText(callee, level) & "(\n" &
      lines.join(",\n") & ",\n" & ind(level) & ")"
    return
  result = calleeText(callee, level) & "(" & argTexts.join(", ") & ")"

proc renderCmd(n: Node; level: int): string =
  let callee = childAt(n, 0)
  result = rnode(callee, level)
  let lastIdx = n.children.len - 1
  if lastIdx >= 1 and not n.children[lastIdx].isNil and
      n.children[lastIdx].tag == "stmts":
    for i in 1 ..< lastIdx:
      result.add (if i == 1: " " else: ", ") & rnode(n.children[i], level)
    result.add ":\n" & renderBody(n.children[lastIdx], level + 1)
    return
  for i in 1 ..< n.children.len:
    result.add (if i == 1: " " else: ", ") & rnode(n.children[i], level)

proc isBlockOperand(n: Node): bool =
  result = false
  if n.isNil: return
  var eff = n
  if eff.tag == "expr" and eff.children.len >= 1 and
      eff.children[0].tag == "stmts" and eff.children[0].children.len == 0:
    eff = eff.children[^1]
  result = eff.tag in ["if", "when", "block"]

proc renderInfix(n: Node; level: int): string =
  let op = childAt(n, 0).text
  let lhs = childAt(n, 1)
  let rhs = childAt(n, 2)
  result = renderOperand(lhs, level,
      infixNeedsParens(op, lhs, false) or isBlockOperand(lhs)) &
    " " & op & " " &
    renderOperand(rhs, level,
      infixNeedsParens(op, rhs, true) or isBlockOperand(rhs))

proc renderPrefix(n: Node; level: int): string =
  let op = childAt(n, 0).text
  let operand = childAt(n, 1)
  var parens = isBlockOperand(operand)
  if operand.isInfix and op.len > 0 and op[0] notin Letters:
    parens = parens or opPrec(operand.children[0].text) <= 2
  result = renderOperand(operand, level, parens)
  result = (if op.len > 0 and op[0] in Letters: op & " " & result
    else: op & result)

proc renderAt(n: Node; level: int): string =
  let lhs = childAt(n, 0)
  result = rnode(lhs, level)
  if not lhs.isNil and lhs.kind == Compound and lhs.tag in ["infix", "prefix"]:
    result = "(" & result & ")"
  if n.children.len <= 1:
    result.add "[]"
    return
  var args: seq[Node] = @[]
  for i in 1 ..< n.children.len:
    args.add n.children[i]
  result.add "[" & renderedList(args, level).join(", ") & "]"

proc renderSuf(n: Node; level: int): string =
  let value = childAt(n, 0)
  let suffix = childAt(n, 1)
  let suf = if suffix.isNil: "" else: suffix.text
  if suf == "R" and not value.isNil and value.kind == String and
      '"' notin value.text:
    result = "r\"" & value.text & "\""
    return
  if suf == "T" and not value.isNil and value.kind == String and
      "\"\"\"" notin value.text:
    result = "\"\"\"" & value.text & "\"\"\""
    return
  result = rnode(value, level)
  if suf.len > 0 and suf[0] == 'u' and result.endsWith("u"):
    result = result[0 ..< result.len - 1]
  if suf.len > 0:
    result.add "'" & suf

proc renderCompound(n: Node; level: int): string =
  case n.tag
  of "stmts":
    var lines: seq[string] = @[]
    for c in n.children:
      if not c.isNil:
        lines.add ind(level) & renderStmt(c, level)
    result = lines.join("\n")
    let pre = ind(level)
    if result.startsWith(pre):
      result = result[pre.len .. ^1]
  of "comment":
    result = "#"
    for c in n.children:
      if c.kind != Compound and c.text.len > 0:
        result = c.text
        break
    if result == "#" and n.text.len > 0:
      result = n.text
  of "proc", "func", "template", "macro", "iterator", "method", "converter":
    result = renderRoutine(n, level)
  of "proctype", "itertype":
    result = renderProcType(n, level)
  of "let", "var", "const":
    result = n.tag & " " & declCore(n, level)
  of "type":
    result = renderTypeDecl(n, level)
  of "fld", "param", "typevar":
    result = declCore(n, level)
  of "efld":
    result = efldText(n, level)
  of "params":
    result = paramsText(n, level)
  of "typevars":
    result = genericsText(n, level)
  of "pragmas", "effects":
    result = "{." & pragmaItems(n, level).join(", ") & ".}"
  of "if":
    result = renderIf(n, level, "if")
  of "when":
    result = renderIf(n, level, "when")
  of "case":
    result = renderCase(n, level)
  of "while":
    result = "while " & rnode(childAt(n, 0), level) & ":\n" &
      renderBody(childAt(n, 1), level + 1)
  of "for":
    result = renderFor(n, level)
  of "try":
    result = renderTry(n, level)
  of "block":
    result = renderBlock(n, level)
  of "staticstmt":
    result = "static:\n" & renderBody(childAt(n, 0), level + 1)
  of "defer":
    result = "defer:\n" & renderBody(childAt(n, 0), level + 1)
  of "discard":
    result = "discard"
    if not childAt(n, 0).isEmptyN:
      result.add " " & rnode(childAt(n, 0), level)
  of "break", "continue":
    result = n.tag
    if not childAt(n, 0).isEmptyN:
      result.add " " & rnode(childAt(n, 0), level)
  of "ret":
    result = "return"
    if not childAt(n, 0).isEmptyN:
      result.add " " & rnode(childAt(n, 0), level)
  of "yld":
    result = "yield"
    if not childAt(n, 0).isEmptyN:
      result.add " " & rnode(childAt(n, 0), level)
  of "raise":
    result = "raise"
    for c in n.children:
      if not c.isEmptyN:
        result.add " " & rnode(c, level)
  of "asgn":
    result = rnode(childAt(n, 0), level) & " = " &
      rnode(childAt(n, 1), level)
  of "infix":
    result = renderInfix(n, level)
  of "prefix":
    result = renderPrefix(n, level)
  of "postfix":
    result = rnode(childAt(n, 0), level) & childAt(n, 1).text
  of "dot":
    let lhs = childAt(n, 0)
    let fld = childAt(n, 1)
    if not lhs.isNil and lhs.tag == "suf" and lhs.children.len >= 2 and
        not childAt(lhs, 1).isEmptyN and childAt(lhs, 1).text == "R" and
        not childAt(lhs, 0).isNil and not fld.isNil and
        fld.text.startsWith("'"):
      result = childAt(lhs, 0).text & fld.text
      return
    result = rnode(lhs, level)
    if not lhs.isNil and lhs.kind == Compound and
        lhs.tag in ["infix", "prefix"]:
      result = "(" & result & ")"
    result.add "." & rnode(childAt(n, 1), level)
  of "at":
    result = renderAt(n, level)
  of "call":
    result = renderCall(n, level)
  of "cmd":
    result = renderCmd(n, level)
  of "callstrlit":
    result = rnode(childAt(n, 0), level)
    for i in 1 ..< n.children.len:
      result.add rnode(n.children[i], level)
  of "oconstr", "objconstr":
    result = rnode(childAt(n, 0), level) & "(" &
      renderedList(n.children[1 .. ^1], level).join(", ") & ")"
  of "tabconstr":
    var items: seq[Node] = @[]
    for c in n.children:
      if not c.isNil and c.tag == "kv":
        items.add c
    result = "{" & renderedList(items, level).join(", ") & "}"
  of "curly":
    result = "{" & renderedList(n.children, level).join(", ") & "}"
  of "bracket":
    result = "[" & renderedList(n.children, level).join(", ") & "]"
  of "tup":
    result = "(" & renderedList(n.children, level).join(", ")
    if n.children.len == 1:
      result.add ","
    result.add ")"
  of "tuple":
    result = "tuple[" & renderedList(n.children, level).join(", ") & "]"
  of "kv":
    result = rnode(childAt(n, 0), level) & ": " &
      rnode(childAt(n, 1), level)
  of "vv":
    result = rnode(childAt(n, 0), level) & " = " &
      rnode(childAt(n, 1), level)
  of "cast":
    if childAt(n, 0).isEmptyN:
      result = "cast(" & rnode(childAt(n, 1), level) & ")"
    else:
      result = "cast[" & rnode(childAt(n, 0), level) & "](" &
        rnode(childAt(n, 1), level) & ")"
  of "addr":
    result = "addr " & rnode(childAt(n, 0), level)
  of "deref":
    result = rnode(childAt(n, 0), level) & "[]"
  of "par":
    result = "(" & rnode(childAt(n, 0), level) & ")"
  of "pragmax":
    if not childAt(n, 0).isNil and childAt(n, 0).tag == "pragmas":
      result = "{." & pragmaItems(childAt(n, 0), level).join(", ") & ".}:\n" &
        renderBody(childAt(n, 1), level + 1)
      return
    let v = childAt(n, 0)
    result = rnode(v, level)
    if not v.isNil and v.kind == Compound and v.tag == "infix":
      result = "(" & result & ")"
    result.add "{." & pragmaItems(childAt(n, 1), level).join(", ") & ".}"
  of "suf":
    result = renderSuf(n, level)
  of "nil":
    result = "nil"
  of "quoted":
    var parts: seq[string] = @[]
    for c in n.children:
      parts.add c.text
    result = "`" & parts.join(" ") & "`"
  of "mut":
    result = "var " & rnode(childAt(n, 0), level)
  of "lent", "sink", "out":
    result = n.tag & " " & rnode(childAt(n, 0), level)
  of "concept":
    result = "concept"
    let head = childAt(n, 0)
    if not head.isEmptyN and head.tag == "stmts" and head.children.len > 0:
      result.add " " & renderedList(head.children, level).join(", ")
    let conceptBody = childAt(n, 3)
    if not conceptBody.isEmptyN:
      result.add "\n" & renderBody(conceptBody, level + 1)
  of "distinct", "ref", "ptr":
    result = n.tag & " " & rnode(childAt(n, 0), level)
  of "array":
    if n.children.len == 2:
      result = "array[" & rnode(childAt(n, 1), level) & ", " &
        rnode(childAt(n, 0), level) & "]"
    else:
      raise newException(ValueError, "cannot render array node")
  of "object":
    result = renderObject(n, level)
  of "enum":
    result = renderEnum(n, level)
  of "import":
    var pathParts: seq[string] = @[]
    for c in n.children:
      pathParts.add renderPath(c, level)
    result = "import " & pathParts.join(", ")
  of "fromimport":
    var names: seq[string] = @[]
    for i in 1 ..< n.children.len:
      names.add rnode(n.children[i], level)
    result = "from " & renderPath(childAt(n, 0), level) &
      " import " & names.join(", ")
  of "importexcept":
    var names: seq[string] = @[]
    for i in 1 ..< n.children.len:
      names.add rnode(n.children[i], level)
    result = "from " & renderPath(childAt(n, 0), level) &
      " except " & names.join(", ")
  of "export":
    var pathParts: seq[string] = @[]
    for c in n.children:
      pathParts.add renderPath(c, level)
    result = "export " & pathParts.join(", ")
  of "include":
    result = "include " & renderPath(childAt(n, 0), level)
  of "using":
    result = "using " & declCore(childAt(n, 0), level)
  of "bind", "mixin":
    result = n.tag & " " & renderedList(n.children, level).join(", ")
  of "asm":
    result = "asm"
    if n.children.len > 0:
      result.add " " & rnode(n.children[0], level)
  of "do":
    let dparams = childAt(n, 0)
    let dret = childAt(n, 1)
    result = "do"
    if not dparams.isEmptyN and (dparams.children.len > 0 or
        not dret.isEmptyN):
      result.add paramsText(dparams, level)
      if not dret.isEmptyN:
        result.add ": " & rnode(dret, level)
    result.add ":\n" & renderBody(childAt(n, 2), level + 1)
  of "unpackdecl":
    let unpack = childAt(n, 1)
    var kindWord = "let"
    var names: seq[string] = @[]
    if not unpack.isNil and unpack.children.len > 0:
      kindWord = unpack.children[0].tag
      for d in unpack.children:
        names.add rnode(childAt(d, 0), level)
    result = kindWord & " (" & names.join(", ") & ") = " &
      rnode(childAt(n, 0), level)
  of "unpacktup", "unpackflat":
    var names: seq[string] = @[]
    for d in n.children:
      names.add rnode(childAt(d, 0), level)
    result = names.join(", ")
  of "ranges":
    result = renderedList(n.children, level).join(", ")
  of "expr":
    result = rnode(childAt(n, n.children.len - 1), level)
  of "static":
    result = rnode(childAt(n, 0), level)
  else:
    raise newException(ValueError, "cannot render node: " & n.tag)

proc rnode(n: Node; level: int): string =
  if n.isNil:
    result = ""
    return
  if n.kind == Compound:
    result = renderCompound(n, level)
  else:
    result = renderLeaf(n)

proc renderNim*(root: Node): string =
  ## Nim source text for a parse-stage tree (semchecked trees best-effort).
  result = ""
  if root.isNil: return
  result = rnode(root, 0)
