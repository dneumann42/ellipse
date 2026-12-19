## Translate between inspector field values and typed call arguments.
import std/[math, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup]

type Property* = object
  spec*: WidgetParamSpec
  kind*: PropKind
  argument*: int ## index in the original call, or -1 for an omitted argument
  value*: NifNode

const
  lengthUnits = ["px", "pt", "vw", "vh", "cw", "ch"]
  lengthConstructors = ["px", "pt", "viewportFraction", "viewportFraction",
                        "containerFraction", "containerFraction"]

proc lengthUnit(node: NifNode): int =
  if node.tag == "callstrlit" and node.children.len == 2:
    return lengthUnits.find(node.children[0].atom.strip(chars = {'\''}))
  lengthConstructors.find(isCallShaped(node))

proc propKind(typ: string; default: NifNode): PropKind =
  case typ
  of "string": pkText
  of "bool": pkBool
  of "int": pkInt
  of "float", "float64": pkFloat
  of "float32": pkFloat32
  of "Length": pkLength
  else:
    case default.tag
    of "strlit", "rstrlit", "tristrlit": pkText
    of "intlit": pkInt
    of "float32lit": pkFloat32
    of "floatlit", "float64lit": pkFloat
    of "ident":
      if default.atom in ["true", "false"]: pkBool else: pkSource
    of "prefix":
      if default.children.len == 2 and default.children[0].atom in ["-", "+"]:
        propKind("", default.children[1])
      else:
        pkSource
    else:
      if lengthUnit(default) >= 0 or isCallShaped(default) in ["Length", "autoLength"]:
        pkLength
      else:
        pkSource

proc callProperties*(m: EditorModel; elem: UiElem): seq[Property] =
  var params: seq[WidgetParamSpec]
  if m.defFileOf.hasKey(elem.callName):
    for p in projectWidgetParams(m, elem.callName):
      params.add WidgetParamSpec(name: p.name, typ: p.typeText,
        defaultText: p.defaultText, hasDefault: p.hasDefault)
  else:
    let (found, entry) = findWidget(elem.callName)
    if found:
      params = entry.params
  var arguments = newSeq[int](params.len)
  for argument in arguments.mitems:
    argument = -1
  var positional = 0
  for i in 1 ..< elem.nif.children.len:
    let arg = elem.nif.children[i]
    if arg.tag == "stmts":
      continue
    if arg.tag in ["vv", "kv"] and arg.children.len == 2:
      for j, p in params:
        if cmpIgnoreStyle(p.name, arg.children[0].atom) == 0:
          arguments[j] = i
          break
    else:
      while positional < params.len and arguments[positional] >= 0:
        inc positional
      if positional < params.len:
        arguments[positional] = i
        inc positional

  for i, p in params:
    if p.name.len == 0 or p.injected or p.isSlot:
      continue
    var default = emptyNode()
    if p.defaultText.len > 0:
      let (root, errors) = nimToNif(p.defaultText, "default.nim")
      if errors.len == 0 and root.children.len == 1:
        default = root.children[0]
    let argument = arguments[i]
    var value = default
    if argument >= 0:
      value = elem.nif.children[argument]
      if value.tag in ["vv", "kv"]:
        value = value.children[1]
    result.add Property(spec: p, kind: propKind(p.typ, default),
      argument: argument, value: value)

proc fieldText*(prop: Property): string =
  let node = prop.value
  if node.tag == "empty":
    return ""
  if prop.kind == pkText and node.tag in ["strlit", "rstrlit", "tristrlit"]:
    return node.atom
  if prop.kind in {pkFloat, pkFloat32}:
    let source = nifToNim(node)
    for suffix in ["'f32", "'f64"]:
      if source.endsWith(suffix):
        return source[0 ..< source.len - suffix.len]
    return source
  if prop.kind == pkLength:
    let unit = lengthUnit(node)
    if unit >= 0 and node.children.len == 2:
      let amount = if node.tag == "callstrlit": node.children[1].atom
                   else: nifToNim(node.children[1])
      return amount & (if unit == 0: "" else: " " & lengthUnits[unit])
    if isCallShaped(node) in ["Length", "autoLength"] and node.children.len == 1:
      return "0"
  nifToNim(node)

proc propertyValue*(kind: PropKind; text: string): NifNode =
  ## Invalid or unsupported inputs produce no source node.
  case kind
  of pkSource:
    emptyNode()
  of pkText:
    strLitNode(text)
  of pkBool:
    if text in ["true", "false"]: identNode(text) else: emptyNode()
  of pkInt:
    try: intLitNode(parseInt(text.strip()))
    except ValueError: emptyNode()
  of pkFloat, pkFloat32, pkLength:
    var number = text.strip()
    var unit = 0
    if kind == pkLength:
      for i, suffix in lengthUnits:
        if number.endsWith(suffix):
          unit = i
          number = number[0 ..< number.len - suffix.len].strip()
          break
    try:
      let value = parseFloat(number)
      if classify(value) in {fcNan, fcInf, fcNegInf}:
        return emptyNode()
      if kind != pkFloat and classify(value.float32) in {fcInf, fcNegInf}:
        return emptyNode()
      var node = floatLitNode(value)
      if kind == pkFloat32:
        node = floatLitNode(value.float32.float)
        node.tag = "float32lit"
      if kind == pkLength:
        if value < 0:
          return emptyNode()
        node = callNode(lengthConstructors[unit], node)
      node
    except ValueError:
      emptyNode()

proc setProperty*(elem: var UiElem; prop: Property; value: NifNode) =
  if prop.argument < 0:
    setProp(elem, prop.spec.name, value)
  else:
    let arg = addr elem.nif.children[prop.argument]
    if arg[].tag in ["vv", "kv"]:
      arg[].children[1] = value
    else:
      arg[] = value
