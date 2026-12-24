## Command line front end: parse, query, highlights, validate, drivers.

import std/[json, os, parseopt, strutils, tables]
import nifkit
import ./[tree, driver, nifdecode, queries, validate, grammar]
import ./drivers/[json as jsonDriver, nifdriver, nimdriver]

proc usage(): string =
  result = "niftree - NIF-based tree-sitter Replacement\n" &
  "commands:\n" &
  "  parse [--driver:NAME] [--stage:parse|sem] [--format:nif|json] [--path:P] FILE|-\n" &
  "  query QUERY [--driver:NAME] [--stage:parse|sem] [--format:nif|json] FILE|-\n" &
  "  highlights FILE [--driver:NAME] [--stage:parse|sem]\n" &
  "  validate FILE [--driver:NAME] [--stage:parse|sem]\n" &
  "  render FILE [--driver:NAME] [--stage:parse|sem]\n" &
  "  validate-grammar FILE\n" &
  "  drivers\n"

proc treeToJson(n: Node): JsonNode =
  result = newJObject()
  result["kind"] = %($n.kind)
  result["type"] = %(n.nodeType)
  if n.kind == Compound: result["tag"] = %n.tag
  if n.text.len > 0: result["text"] = %n.text
  if n.field.len > 0: result["field"] = %n.field
  result["span"] = %*{
    "file": n.span.file, "startByte": n.span.startByte, "endByte": n.span.endByte,
    "startLine": n.span.startLine, "startCol": n.span.startCol,
    "endLine": n.span.endLine, "endCol": n.span.endCol}
  if n.children.len > 0:
    var kids: seq[JsonNode] = @[]
    for c in n.children: kids.add treeToJson(c)
    result["children"] = %kids

proc optsTable(p: var OptParser): tuple[cmd: string, args: seq[string], opts: Table[string, string]] =
  result.opts = initTable[string, string]()
  for kind, key, val in p.getopt():
    case kind
    of cmdArgument:
      if result.cmd.len == 0: result.cmd = key else: result.args.add key
    of cmdLongOption, cmdShortOption:
      case key.normalize
      of "driver": result.opts["driver"] = val
      of "stage": result.opts["stage"] = val
      of "format": result.opts["format"] = val
      of "path": result.opts["path"] = val
      of "nim": result.opts["nim"] = val
      of "help", "h":
        echo usage()
        quit(0)
      else:
        result.opts[key.normalize] = val
    of cmdEnd: break

proc stageOf(s: string): ParseStage =
  result =
    case s.normalize
    of "sem", "semchecked": Semchecked
    else: Parse

proc printDiags(diags: seq[Diagnostic]) =
  for d in diags:
    let sev = case d.severity
      of Error: "Error"
      of Warning: "Warning"
      of Info: "Info"
      of Hint: "Hint"
    if d.span.file.len > 0 and d.span.startLine > 0:
      echo d.span.file, "(", d.span.startLine, ", ", d.span.startCol + 1,
        ") ", sev, ": ", d.message
    else:
      echo sev, ": ", d.message

proc readInput(file: string; opts: Table[string, string]): tuple[path: string, source: string] =
  if file == "-":
    let p = opts.getOrDefault("path", "stdin")
    result = (p, readAll(stdin))
  else:
    result = (file, readFile(file))

proc runCli*(argv: seq[string]): int =
  jsonDriver.registerJsonDriver()
  nifdriver.registerNifDriver()
  nimdriver.registerNimDriver()
  var p = initOptParser(argv)
  let (cmd, args, opts) = optsTable(p)
  case cmd.normalize
  of "drivers":
    for d in allDrivers():
      echo d.name, " extensions=", d.extensions.join(","), " languages=",
        d.languageIds.join(",")
    result = 0
    return
  of "validate-grammar":
    if args.len < 1:
      echo usage()
      result = 2
      return
    try:
      let g = loadGrammar(readFile(args[0]))
      echo "grammar ", g.name, " ok: ", g.tokens.len, " tokens, ",
        g.rules.len, " rules"
      result = 0
    except CatchableError as e:
      echo "Error: ", e.msg
      result = 1
  of "parse", "query", "highlights", "validate", "render":
    var file = ""
    var queryText = ""
    if cmd.normalize == "query":
      if args.len < 2:
        echo usage()
        result = 2
        return
      queryText = args[0]
      file = args[1]
    else:
      if args.len < 1:
        echo usage()
        result = 2
        return
      file = args[0]
    let (path, source) = readInput(file, opts)
    var input = ParseInput(path: path, source: source,
      stage: stageOf(opts.getOrDefault("stage", "parse")),
      limits: defaultCodecLimits(), options: initTable[string, string]())
    for k, v in opts:
      input.options[k] = v
    let d = if opts.hasKey("driver"): driverByName(opts["driver"])
      else: driverForPath(path)
    let res = parseWith(d, input)
    printDiags(res.diagnostics)
    if res.tree.isNil:
      result = 1
      return
    case cmd.normalize
    of "parse":
      if opts.getOrDefault("format", "nif") == "json":
        echo treeToJson(res.tree).pretty()
      else:
        echo toNif(res.tree)
    of "render":
      let dr = if d.isNil: driverByName(res.driver) else: d
      try:
        echo renderSource(dr, res.tree)
      except CatchableError as e:
        echo "Error: ", e.msg
        result = 1
        return
    of "query":
      try:
        let q = loadQuery(queryText)
        for m in q.query(res.tree):
          echo m.name, " ", m.node.span.startLine, ":", m.node.span.startCol,
            "-", m.node.span.endLine, ":", m.node.span.endCol, " ",
            m.node.nodeType
      except CatchableError as e:
        echo "Error: ", e.msg
        result = 1
        return
    of "highlights", "validate":
      let dr = if d.isNil: driverByName(res.driver) else: d
      if cmd.normalize == "highlights":
        var shown = false
        if not dr.isNil and dr.highlightQuery.len > 0:
          try:
            for m in dedupeCaptures(loadQuery(dr.highlightQuery).query(res.tree)):
              echo m.name, " ", m.node.span.startLine, ":", m.node.span.startCol,
                "-", m.node.span.endLine, ":", m.node.span.endCol, " ",
                m.node.nodeType
            shown = true
          except CatchableError:
            shown = false
        if not shown:
          for n in res.tree.descendants:
            var cap = ""
            if not dr.isNil and not dr.captureOf.isNil:
              cap = dr.captureOf(n)
            if cap.len > 0:
              echo cap, " ", n.span.startLine, ":", n.span.startCol, "-",
                n.span.endLine, ":", n.span.endCol, " ", n.nodeType
      else:
        if dr.isNil or dr.schema.isNil:
          echo "driver has no schema"
          result = 1
          return
        let errs = validateTree(res.tree, dr.schema())
        for e in errs:
          echo e.path, " ", e.message
        if errs.len > 0:
          result = 1
          return
    result = if res.hasErrors: 1 else: 0
  else:
    echo usage()
    result = 2
