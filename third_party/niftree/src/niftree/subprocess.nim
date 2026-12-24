## External driver protocol over stdio, plus a timeout-bounded command runner.
##
## Request on stdin (one NIF form):
##   (parse (path "file") (stage parse|semchecked) (source "..."))
## Response on stdout (one NIF form):
##   (result (tree ...) (diagnostics (diag "message") (diag 3 5 "message")))
## diag children are (line col "message") with a 0-based line/col, or just
## the message string.

import std/[os, osproc, sequtils, strutils, tables, times]
import nifkit/line_info
import ./[tree, driver, nifdecode]

var tempCounter {.global.}: int

proc shellQuote(s: string): string =
  result = "'"
  for c in s:
    if c == '\'': result.add "'\\''"
    else: result.add c
  result.add '\''

proc tempPath(tag: string): string =
  inc tempCounter
  result = getTempDir() / ("niftree-" & tag & "-" & $epochTime() &
    "-" & $tempCounter)

proc runCmd*(args: seq[string]; input = ""; workingDir = "";
    timeoutMs = 10000): tuple[ok: bool, stdout: string, stderr: string, exitCode: int] =
  ## Runs args with stdin `input` via shell `timeout`; ok=false on timeout.
  let inFile = tempPath("in")
  let outFile = tempPath("out")
  let errFile = tempPath("err")
  writeFile(inFile, input)
  var script = ""
  if workingDir.len > 0:
    script.add "cd " & shellQuote(workingDir) & " && "
  script.add "exec timeout -s KILL " & $max(1, timeoutMs div 1000) &
    " " & args.map(shellQuote).join(" ") &
    " <" & shellQuote(inFile) & " >" & shellQuote(outFile) &
    " 2>" & shellQuote(errFile)
  let code = execCmd("sh -c " & shellQuote(script))
  if fileExists(outFile): result.stdout = readFile(outFile)
  if fileExists(errFile): result.stderr = readFile(errFile)
  result.exitCode = code
  result.ok = code >= 0 and code != 124 and code != 137
  for f in [inFile, outFile, errFile]:
    try: removeFile(f)
    except CatchableError: discard

proc stageName(s: ParseStage): string =
  result =
    case s
    of Parse: "parse"
    of Semchecked: "semchecked"
    of Custom: "driver"

proc diagFromNode(n: Node): Diagnostic =
  result.severity = Error
  result.span.startByte = -1
  result.span.endByte = -1
  if n.kind != Compound:
    result.message = n.text
    return
  var line, col: int
  var nums = 0
  for c in n.children:
    if c.kind in {Int, UInt} and nums < 2:
      if nums == 0: line = parseInt(c.text)
      else: col = parseInt(c.text)
      inc nums
    elif c.kind == String:
      result.message = c.text
    elif c.kind == Ident:
      result.message = c.text
  result.span.startLine = line
  result.span.endLine = line
  result.span.startCol = col
  result.span.endCol = col

proc makeSubprocessDriver*(exe: string; name: string;
    extensions: openArray[string]; languageIds: openArray[string] = []): Driver =
  ## Driver backed by an executable speaking the protocol above.
  result = Driver(name: name, extensions: @extensions, languageIds: @languageIds)
  result.parse = proc(input: ParseInput): ParseResult {.closure.} =
    let timeoutMs = input.options.getOrDefault("timeoutMs", "15000").parseInt
    var argv = @[exe]
    if input.options.hasKey("args") and input.options["args"].len > 0:
      argv.add input.options["args"].splitWhitespace
    let request = "(parse (path \"" & escapeNifData(input.path) &
      "\") (stage " & stageName(input.stage) & ") (source \"" &
      escapeNifData(input.source) & "\"))"
    let (ok, outText, errText, _) = runCmd(argv, request,
      timeoutMs = timeoutMs)
    if not ok or outText.len == 0:
      let msg = if errText.len > 0: errText.strip else: "driver " & name & " failed"
      result = errorResult(name, input.stage, msg)
      return
    try:
      let doc = decodeNifTree(outText)
      if doc.tag != "result":
        result = errorResult(name, input.stage,
          "driver response root must be (result ...)")
        return
      result = ParseResult(driver: name, stage: input.stage)
      for section in doc.children:
        if section.tag == "tree" and section.children.len > 0:
          result.tree = section.children[0]
        elif section.tag == "diagnostics":
          for d in section.children:
            result.diagnostics.add diagFromNode(d)
      if result.tree.isNil:
        result.diagnostics.add Diagnostic(
          message: "driver response has no tree", severity: Error)
    except CatchableError as e:
      result = errorResult(name, input.stage, "driver response parse failed: " & e.msg)
