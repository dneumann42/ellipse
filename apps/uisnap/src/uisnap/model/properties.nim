## Translate between inspector field values and typed call arguments.
import std/[math, sequtils, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup]

type Property* = object
  spec*: WidgetParamSpec
  kind*: PropKind
  argument*: int ## index in the original call, or -1 for an omitted argument
  value*: NifNode

const
  lengthUnits* = ["px", "pt", "vw", "vh", "cw", "ch"]
  lengthConstructors = ["px", "pt", "viewportFraction", "viewportFraction",
                        "containerFraction", "containerFraction"]
  lengthUnitAuto* = 6 ## index of "auto" in lengthUnitLabels
  lengthUnitLabels* = ["px", "pt", "vw", "vh", "cw", "ch", "auto"]
  commonFractions*: array[6, tuple[num, den: int]] =
    [(1, 4), (1, 3), (1, 2), (2, 3), (3, 4), (1, 1)]
  justifyNames* = ["JustifyStart", "JustifyCenter", "JustifyEnd",
                   "SpaceBetween", "SpaceAround", "SpaceEvenly"]
  justifyLabels* = ["Start", "Center", "End",
                    "Space between", "Space around", "Space evenly"]
  alignNames* = ["AlignStretch", "AlignStart", "AlignCenter", "AlignEnd"]
  alignLabels* = ["Stretch", "Start", "Center", "End"]
  overflowNames* = ["OvVisible", "OvHidden", "OvClip", "OvScroll",
                    "OvAuto", "OvInherit"]
  overflowLabels* = ["Visible", "Hidden", "Clip", "Scroll", "Auto",
                     "Inherit"]

proc isDigit(c: char): bool = c in '0' .. '9'

proc validDecimal(text: string; prefix: bool): bool =
  ## strict nonnegative decimal: [+][digits][.digits][(e|E)[+-]digits].
  ## prefix=true also accepts any string that more input could complete
  ## ("", ".", "1.", "1e"); complete requires a parseable mantissa
  var i = 0
  if i < text.len and text[i] == '+': inc i
  var mantissa = 0
  while i < text.len and text[i].isDigit:
    inc i; inc mantissa
  if i < text.len and text[i] == '.':
    inc i
    while i < text.len and text[i].isDigit:
      inc i; inc mantissa
  if i < text.len and text[i] in {'e', 'E'}:
    if mantissa == 0: return false
    inc i
    if i < text.len and text[i] in {'+', '-'}: inc i
    var exponent = 0
    while i < text.len and text[i].isDigit:
      inc i; inc exponent
    if i != text.len: return false
    return prefix or exponent > 0
  if i != text.len: return false
  if prefix: true else: mantissa > 0

proc parseLengthAmount*(text: string): tuple[ok: bool, value: float, num, den: int, isFrac: bool] =
  ## one amount without a unit: a strict nonnegative decimal or an
  ## integer fraction "n/d" (denominator > 0). "inf"/"nan"/hex/negative
  ## spellings never parse
  let s = text.strip()
  if s.len == 0: return
  let slash = s.find('/')
  if slash >= 0:
    if s.find('/', slash + 1) >= 0: return
    let a = s[0 ..< slash]
    let b = s[slash + 1 ..< s.len]
    if a.len == 0 or b.len == 0: return
    for c in a:
      if not c.isDigit: return
    for c in b:
      if not c.isDigit: return
    try:
      result.num = parseInt(a)
      result.den = parseInt(b)
    except ValueError:
      return
    if result.den <= 0: return
    result.value = result.num.float / result.den.float
    result.isFrac = true
    result.ok = true
    return
  if not validDecimal(s, prefix = false): return
  try:
    let value = parseFloat(s)
    if classify(value) in {fcNan, fcInf, fcNegInf}: return
    result.value = value
  except ValueError:
    return
  result.ok = true

proc isLengthAmountPrefix*(text: string): bool =
  ## true when more typing could still turn this draft into a valid
  ## amount: "", "1.", ".5", "1/", "1/2", "1e-" pass; "-1", "1a",
  ## "1.2.3", "/2", "1/2/3" never can
  let s = text.strip()
  let slash = s.find('/')
  if slash >= 0:
    if s.find('/', slash + 1) >= 0: return false
    let a = s[0 ..< slash]
    let b = s[slash + 1 ..< s.len]
    if a.len == 0: return false
    for c in a:
      if not c.isDigit: return false
    for c in b:
      if not c.isDigit: return false
    return true
  validDecimal(s, prefix = true)

proc parseLengthText*(text: string): tuple[ok: bool, unit: int, amountText: string, value: float, num, den: int, isFrac: bool] =
  ## a full inspector length: "120", "12 pt", "0.5vw", "1/2 vh", "auto".
  ## unit indexes lengthUnitLabels (6 = auto, amount ignored). Bare
  ## amounts are px, matching how the source writes them
  let s = text.strip()
  if s == "auto":
    return (ok: true, unit: lengthUnitAuto, amountText: "",
            value: 0.0, num: 0, den: 1, isFrac: false)
  if s.len == 0: return
  var amount = s
  for i, suffix in lengthUnits:
    if s.endsWith(suffix):
      result.unit = i
      amount = s[0 ..< s.len - suffix.len].strip()
      break
  let parsed = parseLengthAmount(amount)
  if not parsed.ok: return
  result.ok = true
  result.amountText = amount
  result.value = parsed.value
  result.num = parsed.num
  result.den = parsed.den
  result.isFrac = parsed.isFrac

proc formatLengthText*(amountText: string; unit: int): string =
  ## inverse of parseLengthText's split: px stays bare, auto drops the
  ## amount, every other unit gets "amount suffix"
  if unit == lengthUnitAuto: return "auto"
  let amount = amountText.strip()
  if unit == 0: amount
  elif unit in 1 ..< lengthUnitLabels.len:
    amount & " " & lengthUnitLabels[unit]
  else: amount

proc fractionHint*(num, den: int): string =
  ## decimal shown beside a fraction menu item: 1/3 -> "0.333"
  if den == 0: return "0"
  result = formatFloat(num.float / den.float, ffDecimal, 3)
  while result.endsWith('0'):
    result.setLen(result.len - 1)
  if result.endsWith('.'):
    result.setLen(result.len - 1)

proc lengthUnit(node: NifNode): int =
  if node.tag == "callstrlit" and node.children.len == 2:
    return lengthUnits.find(node.children[0].atom.strip(chars = {'\''}))
  if node.tag == "dot" and node.children.len == 2:
    ## a suffix literal (12'pt) parses as dot(amount, 'pt)
    let found = lengthUnits.find(node.children[1].atom.strip(chars = {'\''}))
    if found >= 0:
      return found
  lengthConstructors.find(isCallShaped(node))

proc isLengthNode(node: NifNode): bool =
  lengthUnit(node) >= 0 or
    isCallShaped(node) in ["Length", "autoLength", "fraction"] or
    headIdent(node) == "Length" or
    node.tag in ["intlit", "floatlit", "float64lit", "float32lit"]

proc lengthFieldText(node: NifNode): string =
  ## one length node as inspector text (see parseLengthText); a node in
  ## no recognised length form keeps its source text
  let unit = lengthUnit(node)
  if unit >= 0 and node.children.len == 2:
    let amount = if node.tag == "callstrlit": node.children[1].atom
                 elif node.tag == "dot": node.children[0].atom
                 else: nifToNim(node.children[1])
    return formatLengthText(amount.strip(), unit)
  if isCallShaped(node) == "fraction" and node.children.len == 3 and
      node.children[1].tag == "intlit" and node.children[2].tag == "intlit":
    try:
      let n = parseInt(node.children[1].atom)
      let d = parseInt(node.children[2].atom)
      if n >= 0 and d > 0:
        ## fraction() is of the viewport; vw is the width-axis spelling
        return formatLengthText($n & "/" & $d, 2)
    except ValueError: discard
  if isCallShaped(node) == "autoLength":
    return "auto"
  if headIdent(node) == "Length": ## object constr, so not call-shaped
    var unitName = "Pixels"
    var amount = "0"
    for c in node.children[1 ..< node.children.len]:
      if c.tag in ["vv", "kv"] and c.children.len == 2:
        if c.children[0].atom == "unit":
          unitName = c.children[1].atom
        elif c.children[0].atom == "amount":
          amount = nifToNim(c.children[1])
    let mapped = case unitName
      of "FontPoints": 1
      of "ViewportFraction": 2
      of "ContainerFraction": 4
      of "Automatic": lengthUnitAuto
      else: 0
    return formatLengthText(amount.strip(), mapped)
  nifToNim(node)

proc formatPaddingText*(sides: array[4, string]): string =
  ## inspector encoding for padding: "top, right, bottom, left", each
  ## side a full length text (the tuple converter order)
  sides.join(", ")

proc parsePaddingText*(text: string): tuple[ok: bool, sides: array[4, string]] =
  ## any bad side rejects the whole padding
  let parts = text.split(',')
  if parts.len != 4:
    return
  for i, part in parts:
    let side = part.strip()
    if not parseLengthText(side).ok:
      return
    result.sides[i] = side
  result.ok = true

proc paddingFieldText(node: NifNode): string =
  var sides = ["0", "0", "0", "0"]
  if headIdent(node) == "Insets":
    for c in node.children[1 ..< node.children.len]:
      if c.tag in ["vv", "kv"] and c.children.len == 2:
        let side = case c.children[0].atom
          of "top": 0
          of "right": 1
          of "bottom": 2
          of "left": 3
          else: -1
        if side >= 0:
          sides[side] = lengthFieldText(c.children[1])
    return formatPaddingText(sides)
  if node.tag == "tup": ## tuple converters: (vertical, horizontal) or (top, right, bottom, left)
    if node.children.len == 2:
      let v = lengthFieldText(node.children[0])
      let h = lengthFieldText(node.children[1])
      return formatPaddingText([v, h, v, h])
    if node.children.len == 4:
      var four: array[4, string]
      for i, c in node.children:
        four[i] = lengthFieldText(c)
      return formatPaddingText(four)
  ## a single length converts to all four sides (Insets converter)
  let all = lengthFieldText(node)
  formatPaddingText([all, all, all, all])

proc numericAmount(text: string): float =
  var t = text.strip()
  for suf in ["'f32", "'f64", "'f"]:
    if t.endsWith(suf):
      t = t[0 ..< t.len - suf.len]
  try:
    parseFloat(t)
  except ValueError:
    0.0

proc lengthFromNode*(node: NifNode): tuple[ok: bool, value: Length] =
  ## evaluate a length-shaped NIF node (suffix literals, px()/pt()/
  ## viewportFraction()/containerFraction()/fraction()/autoLength(),
  ## Length(...) object/call, bare numbers as px) for the optimistic
  ## canvas renderer; ok=false for anything else
  let unit = lengthUnit(node)
  if unit >= 0 and node.children.len == 2:
    let amountText = if node.tag == "callstrlit": node.children[1].atom
      elif node.tag == "dot": node.children[0].atom
      else: nifToNim(node.children[1])
    let amount = numericAmount(amountText).float32
    result.value = case unit
      of 0: px(amount)
      of 1: pt(amount)
      of 2, 3: viewportFraction(amount)
      else: containerFraction(amount)
    result.ok = true
    return
  case isCallShaped(node)
  of "fraction":
    if node.children.len == 3:
      let n = numericAmount(nifToNim(node.children[1]))
      let d = numericAmount(nifToNim(node.children[2]))
      if d != 0:
        return (true, viewportFraction((n / d).float32))
  of "autoLength":
    return (true, autoLength())
  of "Length":
    if node.children.len == 1:
      return (true, autoLength())
    if node.children.len == 2:
      return (true, px(numericAmount(nifToNim(node.children[1])).float32))
  else:
    discard
  if headIdent(node) == "Length":
    var unitName = "Pixels"
    var amount = 0.0'f32
    for c in node.children[1 ..< node.children.len]:
      if c.tag in ["vv", "kv"] and c.children.len == 2:
        if c.children[0].atom == "unit":
          unitName = c.children[1].atom
        elif c.children[0].atom == "amount":
          amount = numericAmount(nifToNim(c.children[1])).float32
    result.value = case unitName
      of "FontPoints": pt(amount)
      of "ViewportFraction": viewportFraction(amount)
      of "ContainerFraction": containerFraction(amount)
      of "Automatic": autoLength()
      else: px(amount)
    result.ok = true
    return
  if node.tag in ["intlit", "uintlit", "floatlit", "float64lit", "float32lit"]:
    return (true, px(numericAmount(nifToNim(node)).float32))

proc insetsFromNode*(node: NifNode): tuple[ok: bool, value: Insets] =
  ## evaluate Insets(...) object form, tuple converters, or a single
  ## length (all sides) for the optimistic canvas renderer
  if headIdent(node) == "Insets":
    var top, right, bottom, left: Length
    for c in node.children[1 ..< node.children.len]:
      if c.tag in ["vv", "kv"] and c.children.len == 2:
        let parsed = lengthFromNode(c.children[1])
        if not parsed.ok:
          continue
        case c.children[0].atom
        of "top": top = parsed.value
        of "right": right = parsed.value
        of "bottom": bottom = parsed.value
        of "left": left = parsed.value
        else: discard
    return (true, Insets(left: left, top: top, right: right, bottom: bottom))
  if node.tag == "tup" and node.children.len == 2:
    let v = lengthFromNode(node.children[0])
    let h = lengthFromNode(node.children[1])
    if v.ok and h.ok:
      return (true, Insets(left: h.value, top: v.value, right: h.value,
                           bottom: v.value))
  if node.tag == "tup" and node.children.len == 4:
    let t = lengthFromNode(node.children[0])
    let r = lengthFromNode(node.children[1])
    let b = lengthFromNode(node.children[2])
    let l = lengthFromNode(node.children[3])
    if t.ok and r.ok and b.ok and l.ok:
      return (true, Insets(left: l.value, top: t.value, right: r.value,
                           bottom: b.value))
  let single = lengthFromNode(node)
  if single.ok:
    return (true, Insets(left: single.value, top: single.value,
                         right: single.value, bottom: single.value))

proc glyphIdentFor*(kebab: string): string =
  ## lucide kebab name -> source ident ("circle-help" -> "iconCircleHelp")
  result = "icon"
  for part in kebab.split('-'):
    if part.len == 0: continue
    result.add toUpperAscii(part[0])
    if part.len > 1: result.add part[1 ..< part.len]

proc glyphKebabFor*(ident: string): string =
  ## source ident -> lucide kebab name ("" when not a known glyph ident)
  for entry in allIcons:
    if glyphIdentFor(entry.name) == ident:
      return entry.name

proc propKind(typ: string; default: NifNode): PropKind =
  case typ
  of "string": pkText
  of "IconGlyph": pkGlyph
  of "bool", "var bool": pkBool
  of "int": pkInt
  of "float", "float64": pkFloat
  of "float32": pkFloat32
  of "Length": pkLength
  of "Justify": pkJustify
  of "Align": pkAlign
  of "OverflowMode": pkOverflow
  of "Insets": pkPadding
  else:
    case default.tag
    of "strlit", "rstrlit", "tristrlit": pkText
    of "intlit": pkInt
    of "float32lit": pkFloat32
    of "floatlit", "float64lit": pkFloat
    of "ident":
      if default.atom in ["true", "false"]: pkBool
      elif default.atom in justifyNames: pkJustify
      elif default.atom in alignNames: pkAlign
      elif default.atom in overflowNames: pkOverflow
      else: pkSource
    of "prefix":
      if default.children.len == 2 and default.children[0].atom in ["-", "+"]:
        propKind("", default.children[1])
      else:
        pkSource
    else:
      if headIdent(default) == "Insets" or
          (default.tag == "tup" and default.children.len in {2, 4} and
            default.children.allIt(isLengthNode(it))):
        pkPadding
      elif lengthUnit(default) >= 0 or isCallShaped(default) in ["Length", "autoLength", "fraction"] or headIdent(default) == "Length":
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
    return lengthFieldText(node)
  if prop.kind == pkPadding:
    return paddingFieldText(node)
  if prop.kind in {pkJustify, pkAlign, pkOverflow, pkGlyph} and node.tag == "ident":
    return node.atom
  nifToNim(node)

proc lengthValueNode(text: string): NifNode =
  ## strict text grammar (see parseLengthText): anything else produces
  ## no node, so a bad edit can never reach the document. Fraction
  ## amounts of the viewport keep the fraction(n, d) source form
  let parsed = parseLengthText(text)
  if not parsed.ok:
    return emptyNode()
  if parsed.unit == lengthUnitAuto:
    return callNode("autoLength")
  if classify(parsed.value) in {fcNan, fcInf, fcNegInf}:
    return emptyNode()
  if classify(parsed.value.float32) in {fcInf, fcNegInf}:
    return emptyNode()
  if parsed.isFrac and parsed.unit in {2, 3}:
    return callNode("fraction", intLitNode(parsed.num), intLitNode(parsed.den))
  callNode(lengthConstructors[parsed.unit], floatLitNode(parsed.value))

proc enumValueNode(text: string; names: openArray[string]): NifNode =
  ## only an exact enum member name is a valid edit
  let name = text.strip()
  if name in names: identNode(name) else: emptyNode()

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
  of pkLength:
    lengthValueNode(text)
  of pkJustify:
    enumValueNode(text, justifyNames)
  of pkAlign:
    enumValueNode(text, alignNames)
  of pkOverflow:
    enumValueNode(text, overflowNames)
  of pkGlyph:
    ## bound text is the source glyph ident ("iconSave"); a bare kebab
    ## name ("save") is accepted and normalised to the ident
    let name = text.strip()
    if glyphKebabFor(name).len > 0:
      identNode(name)
    elif hasIcon(name):
      identNode(glyphIdentFor(name))
    else:
      emptyNode()
  of pkPadding:
    let parsed = parsePaddingText(text)
    if not parsed.ok:
      return emptyNode()
    var nodes: array[4, NifNode]
    for i, side in parsed.sides:
      nodes[i] = lengthValueNode(side)
      if nodes[i].tag == "empty":
        return emptyNode()
    if parsed.sides[0] == parsed.sides[1] and
        parsed.sides[0] == parsed.sides[2] and
        parsed.sides[0] == parsed.sides[3]:
      ## all sides equal: keep the single-length source form
      return nodes[0]
    var insets = treeNode("oconst", identNode("Insets"))
    for (name, child) in [("top", nodes[0]), ("right", nodes[1]),
                          ("bottom", nodes[2]), ("left", nodes[3])]:
      insets.children.add treeNode("kv", identNode(name), child)
    insets
  of pkFloat, pkFloat32:
    try:
      let value = parseFloat(text.strip())
      if classify(value) in {fcNan, fcInf, fcNegInf}:
        return emptyNode()
      if kind != pkFloat and classify(value.float32) in {fcInf, fcNegInf}:
        return emptyNode()
      var node = floatLitNode(value)
      if kind == pkFloat32:
        node = floatLitNode(value.float32.float)
        node.tag = "float32lit"
      node
    except ValueError:
      emptyNode()

proc poolBoolCall*(node: NifNode): tuple[ok: bool, slot: int, initial: bool] =
  ## uisnapVarBool(n) / uisnapVarBoolInit(n, lit) pool-backed var bool
  let head = isCallShaped(node)
  if head notin ["uisnapVarBool", "uisnapVarBoolInit"]:
    return
  if node.children.len < 2 or node.children[1].tag != "intlit":
    return
  try:
    result.slot = parseInt(node.children[1].atom)
  except ValueError:
    return
  result.ok = true
  if head == "uisnapVarBoolInit" and node.children.len >= 3 and
      node.children[2].tag == "ident":
    result.initial = node.children[2].atom == "true"

proc propBoolValue*(prop: Property): bool =
  ## current boolean for pkBool rows: literal ident, or pool init value
  let pool = poolBoolCall(prop.value)
  if pool.ok:
    return pool.initial
  prop.value.tag == "ident" and prop.value.atom == "true"

proc setProperty*(elem: var UiElem; prop: Property; value: NifNode) =
  var v = value
  if prop.spec.typ == "var bool" and value.tag == "ident" and
      value.atom in ["true", "false"]:
    ## a var param cannot take a literal; toggling a pool-backed bool
    ## rewrites the pool call to carry the new initial value instead
    let pool = poolBoolCall(prop.value)
    if pool.ok:
      v = callNode("uisnapVarBoolInit", intLitNode(pool.slot), value)
  if prop.argument < 0:
    setProp(elem, prop.spec.name, v)
  else:
    let arg = addr elem.nif.children[prop.argument]
    if arg[].tag in ["vv", "kv"]:
      arg[].children[1] = v
    else:
      arg[] = v
