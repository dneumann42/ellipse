## The ONLY nimnif module that imports Nim compiler internals
## (compiler/[ast, parser, renderer, ...] from the active toolchain,
## which config.nims puts on the path). Everything above this layer
## sees plain NifNode trees. Compiler API drift is contained here:
## to port, adjust the two tag tables and this file only.

import std/[strutils]
import compiler/[ast, parser, renderer, options, idents, lineinfos]
import ./nifnode

type
  NimBridge* = object
    cache*: IdentCache
    conf*: ConfigRef
    errors*: seq[string]

var activeErrors: ptr seq[string]

proc newNimBridge*(): NimBridge =
  result.cache = newIdentCache()
  result.conf = newConfigRef()
  result.conf.errorMax = 1000

proc parseNim*(b: var NimBridge; src: string; filename = "input.nim"): PNode =
  ## parse-only (no semchecking, no import resolution): fast enough to
  ## run per edit in an editor. Errors accumulate in b.errors.
  b.errors = @[]
  activeErrors = addr b.errors
  proc handler(conf: ConfigRef; info: TLineInfo; msg: TMsgKind;
               arg: string) {.gcsafe.} =
    if activeErrors != nil:
      activeErrors[].add($info.line & ":" & $info.col & ": " & $msg &
        (if arg.len > 0: " " & arg else: ""))
  result = parseString(src, b.cache, b.conf, filename, 0, handler)
  activeErrors = nil
  if b.conf.errorCounter > b.errors.len:
    b.errors.add($b.conf.errorCounter & " parse error(s)")

proc renderNim*(b: NimBridge; n: PNode): string =
  renderTree(n)

proc kindToTag*(k: TNodeKind): string =
  ## bridge-style tags, with merged kinds split so the inverse is exact
  ## (procdef/funcdef/lambda, ifstmt/ifexpr, stmts/stmtsexpr, ...)
  case k
  of nkCommand: "cmd"
  of nkCall: "call"
  of nkCallStrLit: "callstrlit"
  of nkInfix: "infix"
  of nkPrefix: "prefix"
  of nkHiddenCallConv: "hiddencc"
  of nkExprEqExpr: "vv"
  of nkExprColonExpr: "kv"
  of nkPar: "par"
  of nkObjConstr: "oconst"
  of nkCurly: "curly"
  of nkCurlyExpr: "curlyat"
  of nkBracket: "bracket"
  of nkBracketExpr: "at"
  of nkPragmaExpr: "pragmax"
  of nkPragmaBlock: "pragmablock"
  of nkDotExpr: "dot"
  of nkAsgn: "asgn"
  of nkFastAsgn: "fastasgn"
  of nkIfStmt: "ifstmt"
  of nkIfExpr: "ifexpr"
  of nkWhenStmt: "whenstmt"
  of nkRecWhen: "when"
  of nkWhileStmt: "while"
  of nkCaseStmt: "casestmt"
  of nkRecCase: "case"
  of nkForStmt: "for"
  of nkDiscardStmt: "discard"
  of nkBreakStmt: "break"
  of nkReturnStmt: "ret"
  of nkElifBranch: "elif"
  of nkElifExpr: "elifexpr"
  of nkElse: "else"
  of nkElseExpr: "elseexpr"
  of nkOfBranch: "of"
  of nkCast: "cast"
  of nkLambda: "lambda"
  of nkAccQuoted: "quoted"
  of nkTableConstr: "tabconstr"
  of nkStmtList: "stmts"
  of nkStmtListExpr: "stmtsexpr"
  of nkStmtListType: "stmtstype"
  of nkRecList: "reclist"
  of nkArgList: "arglist"
  of nkBlockStmt: "blockstmt"
  of nkBlockExpr: "blockexpr"
  of nkBlockType: "blocktype"
  of nkStaticStmt: "staticstmt"
  of nkBind: "bind"
  of nkBindStmt: "bindstmt"
  of nkMixinStmt: "mixin"
  of nkAddr: "addr"
  of nkGenericParams: "typevars"
  of nkFormalParams: "params"
  of nkImportAs: "importas"
  of nkRaiseStmt: "raise"
  of nkContinueStmt: "continue"
  of nkYieldStmt: "yield"
  of nkProcDef: "procdef"
  of nkFuncDef: "funcdef"
  of nkMethodDef: "methoddef"
  of nkConverterDef: "converterdef"
  of nkMacroDef: "macrodef"
  of nkTemplateDef: "templatedef"
  of nkIteratorDef: "iteratordef"
  of nkExceptBranch: "except"
  of nkTypeOfExpr: "typeof"
  of nkFinally: "fin"
  of nkTryStmt: "try"
  of nkImportStmt: "import"
  of nkImportExceptStmt: "importexcept"
  of nkIncludeStmt: "include"
  of nkExportStmt: "export"
  of nkExportExceptStmt: "exportexcept"
  of nkFromStmt: "fromimport"
  of nkPragma: "pragmas"
  of nkAsmStmt: "asm"
  of nkDefer: "defer"
  of nkUsingStmt: "using"
  of nkCommentStmt: "comment"
  of nkObjectTy: "object"
  of nkTupleTy: "tuple"
  of nkTupleClassTy: "tupleclass"
  of nkTypeClassTy: "concept"
  of nkStaticTy: "statictype"
  of nkRefTy: "ref"
  of nkPtrTy: "ptr"
  of nkVarTy: "mut"
  of nkDistinctTy: "distinct"
  of nkIteratorTy: "iterty"
  of nkEnumTy: "enum"
  of nkTupleConstr: "tup"
  of nkOutTy: "out"
  of nkPostfix: "postfix"
  of nkIdentDefs: "identdefs"
  of nkVarTuple: "vartuple"
  of nkRange: "range"
  of nkDerefExpr: "deref"
  of nkCheckedFieldExpr: "checkeddot"
  of nkDo: "do"
  of nkConv: "conv"
  of nkStaticExpr: "staticexpr"
  of nkType: "type"
  of nkTypeSection: "typesection"
  of nkVarSection: "varsection"
  of nkLetSection: "letsection"
  of nkConstSection: "constsection"
  of nkConstDef: "constdef"
  of nkTypeDef: "typedef"
  of nkParForStmt: "parfor"
  of nkWith: "with"
  of nkWithout: "without"
  of nkConstTy: "constty"
  of nkProcTy: "procty"
  of nkEnumFieldDef: "enumfielddef"
  of nkPattern: "pattern"
  of nkOfInherit: "ofinherit"
  of nkIdent, nkSym: "ident"
  of nkStrLit: "strlit"
  of nkRStrLit: "rstrlit"
  of nkTripleStrLit: "tristrlit"
  of nkCharLit: "charlit"
  of nkIntLit: "intlit"
  of nkInt8Lit: "int8lit"
  of nkInt16Lit: "int16lit"
  of nkInt32Lit: "int32lit"
  of nkInt64Lit: "int64lit"
  of nkUIntLit: "uintlit"
  of nkUInt8Lit: "uint8lit"
  of nkUInt16Lit: "uint16lit"
  of nkUInt32Lit: "uint32lit"
  of nkUInt64Lit: "uint64lit"
  of nkFloatLit: "floatlit"
  of nkFloat32Lit: "float32lit"
  of nkFloat64Lit: "float64lit"
  of nkFloat128Lit: "float128lit"
  of nkNilLit: "nil"
  of nkEmpty: "empty"
  of nkNone: "none"
  else: "unknown:" & $k

proc tagToKind*(tag: string): TNodeKind =
  case tag
  of "cmd": nkCommand
  of "call": nkCall
  of "callstrlit": nkCallStrLit
  of "infix": nkInfix
  of "prefix": nkPrefix
  of "hiddencc": nkHiddenCallConv
  of "vv": nkExprEqExpr
  of "kv": nkExprColonExpr
  of "par": nkPar
  of "oconst": nkObjConstr
  of "curly": nkCurly
  of "curlyat": nkCurlyExpr
  of "bracket": nkBracket
  of "at": nkBracketExpr
  of "pragmax": nkPragmaExpr
  of "pragmablock": nkPragmaBlock
  of "dot": nkDotExpr
  of "asgn": nkAsgn
  of "fastasgn": nkFastAsgn
  of "ifstmt": nkIfStmt
  of "ifexpr": nkIfExpr
  of "whenstmt": nkWhenStmt
  of "when": nkRecWhen
  of "while": nkWhileStmt
  of "casestmt": nkCaseStmt
  of "case": nkRecCase
  of "for": nkForStmt
  of "discard": nkDiscardStmt
  of "break": nkBreakStmt
  of "ret": nkReturnStmt
  of "elif": nkElifBranch
  of "elifexpr": nkElifExpr
  of "else": nkElse
  of "elseexpr": nkElseExpr
  of "of": nkOfBranch
  of "cast": nkCast
  of "lambda": nkLambda
  of "quoted": nkAccQuoted
  of "tabconstr": nkTableConstr
  of "stmts": nkStmtList
  of "stmtsexpr": nkStmtListExpr
  of "stmtstype": nkStmtListType
  of "reclist": nkRecList
  of "arglist": nkArgList
  of "blockstmt": nkBlockStmt
  of "blockexpr": nkBlockExpr
  of "blocktype": nkBlockType
  of "staticstmt": nkStaticStmt
  of "bind": nkBind
  of "bindstmt": nkBindStmt
  of "mixin": nkMixinStmt
  of "addr": nkAddr
  of "typevars": nkGenericParams
  of "params": nkFormalParams
  of "importas": nkImportAs
  of "raise": nkRaiseStmt
  of "continue": nkContinueStmt
  of "yield": nkYieldStmt
  of "procdef": nkProcDef
  of "funcdef": nkFuncDef
  of "methoddef": nkMethodDef
  of "converterdef": nkConverterDef
  of "macrodef": nkMacroDef
  of "templatedef": nkTemplateDef
  of "iteratordef": nkIteratorDef
  of "except": nkExceptBranch
  of "typeof": nkTypeOfExpr
  of "fin": nkFinally
  of "try": nkTryStmt
  of "import": nkImportStmt
  of "importexcept": nkImportExceptStmt
  of "include": nkIncludeStmt
  of "export": nkExportStmt
  of "exportexcept": nkExportExceptStmt
  of "fromimport": nkFromStmt
  of "pragmas": nkPragma
  of "asm": nkAsmStmt
  of "defer": nkDefer
  of "using": nkUsingStmt
  of "comment": nkCommentStmt
  of "object": nkObjectTy
  of "tuple": nkTupleTy
  of "tupleclass": nkTupleClassTy
  of "concept": nkTypeClassTy
  of "statictype": nkStaticTy
  of "ref": nkRefTy
  of "ptr": nkPtrTy
  of "mut": nkVarTy
  of "distinct": nkDistinctTy
  of "iterty": nkIteratorTy
  of "enum": nkEnumTy
  of "tup": nkTupleConstr
  of "out": nkOutTy
  of "postfix": nkPostfix
  of "identdefs": nkIdentDefs
  of "vartuple": nkVarTuple
  of "range": nkRange
  of "deref": nkDerefExpr
  of "checkeddot": nkCheckedFieldExpr
  of "do": nkDo
  of "conv": nkConv
  of "staticexpr": nkStaticExpr
  of "type": nkType
  of "typesection": nkTypeSection
  of "varsection": nkVarSection
  of "letsection": nkLetSection
  of "constsection": nkConstSection
  of "constdef": nkConstDef
  of "typedef": nkTypeDef
  of "parfor": nkParForStmt
  of "with": nkWith
  of "without": nkWithout
  of "constty": nkConstTy
  of "procty": nkProcTy
  of "enumfielddef": nkEnumFieldDef
  of "pattern": nkPattern
  of "ofinherit": nkOfInherit
  of "ident": nkIdent
  of "strlit": nkStrLit
  of "rstrlit": nkRStrLit
  of "tristrlit": nkTripleStrLit
  of "charlit": nkCharLit
  of "intlit": nkIntLit
  of "int8lit": nkInt8Lit
  of "int16lit": nkInt16Lit
  of "int32lit": nkInt32Lit
  of "int64lit": nkInt64Lit
  of "uintlit": nkUIntLit
  of "uint8lit": nkUInt8Lit
  of "uint16lit": nkUInt16Lit
  of "uint32lit": nkUInt32Lit
  of "uint64lit": nkUInt64Lit
  of "floatlit": nkFloatLit
  of "float32lit": nkFloat32Lit
  of "float64lit": nkFloat64Lit
  of "float128lit": nkFloat128Lit
  of "nil": nkNilLit
  of "empty": nkEmpty
  of "none": nkNone
  else: nkEmpty

proc newPNode*(b: var NimBridge; nIn: NifNode): PNode =
  ## NifNode -> PNode (inverse of convert.toNif). Leaf atoms decode here.
  var n = nIn
  if n.tag == "cmd" and n.children.len >= 2 and
      n.children[1].tag == "infix" and n.children[1].children.len > 0 and
      n.children[1].children[^1].tag == "stmts":
    ## the parser attaches a widget macro body's stmts inside the
    ## arrow infix (cmd[ident, infix[..., stmts]]) for some head/body
    ## shapes; the renderer emits "do:" for that shape, which the
    ## widget macro then rejects on reparse. Lift the stmts out to
    ## command level: cmd[ident, infix, stmts].
    var infixKids: seq[NifNode]
    for i in 0 ..< n.children[1].children.len - 1:
      infixKids.add n.children[1].children[i]
    var infix = n.children[1]
    infix.children = infixKids
    var cmdKids: seq[NifNode]
    for i in 0 ..< n.children.len - 1:
      cmdKids.add(if i == 1: infix else: n.children[i])
    cmdKids.add n.children[1].children[^1]
    n.children = cmdKids
  let info = TLineInfo(line: uint16(n.line), col: int16(n.col),
                       fileIndex: InvalidFileIdx)
  result = newNodeI(tagToKind(n.tag), info)
  result.comment = n.comment
  case n.tag
  of "ident":
    result.ident = getIdent(b.cache, n.atom)
  of "strlit", "rstrlit", "tristrlit":
    result.strVal = n.atom
  of "comment":
    result.comment = n.atom
  of "charlit":
    result.intVal = parseBiggestInt(n.atom)
  of "intlit", "int8lit", "int16lit", "int32lit", "int64lit":
    result.intVal = parseBiggestInt(n.atom)
  of "uintlit", "uint8lit", "uint16lit", "uint32lit", "uint64lit":
    result.intVal = cast[BiggestInt](parseUInt(n.atom))
  of "floatlit", "float32lit", "float64lit", "float128lit":
    result.floatVal = cast[float](parseUInt(n.atom))
  else:
    for c in n.children:
      result.add newPNode(b, c)
    if n.tag in ["stmts", "stmtsexpr"] and result.len == 0:
      ## an empty block unparses to a bare ":" (invalid Nim); discard
      ## keeps emptied containers/bodies parseable
      result.add newNodeI(nkDiscardStmt, info)
