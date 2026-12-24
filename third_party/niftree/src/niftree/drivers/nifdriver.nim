## Passthrough driver for .nif and .bif documents.

import std/strutils
import nifkit
import ../[tree, driver, nifdecode]

proc parseNif(input: ParseInput): ParseResult =
  let source = if input.source.len > 0: input.source
    else: readFile(input.path)
  try:
    let tree = if input.path.toLowerAscii.endsWith(".bif"):
      decodeBifTree(source, input.limits, source = "", file = input.path)
    else:
      decodeNifTree(source, input.limits, file = input.path, checked = false)
    result = ParseResult(tree: tree, driver: "nif", stage: Custom)
  except NifKitError as e:
    result = ParseResult(driver: "nif", stage: Custom, diagnostics: @[
      Diagnostic(message: e.msg, severity: Error)])
  except ValueError as e:
    result = ParseResult(driver: "nif", stage: Custom, diagnostics: @[
      Diagnostic(message: e.msg, severity: Error)])

const NifHighlightQuery* = """
(query
  (capture (symboldef) "\40property")
  (capture (string) "\40string")
  (capture (char) "\40constant")
  (capture (int) "\40number")
  (capture (uint) "\40number")
  (capture (float) "\40number")
  (capture (symbol) "\40variable")
  (capture (ident) "\40variable"))
"""

proc registerNifDriver*() =
  var d = Driver(name: "nif", extensions: @[".nif", ".bif"],
    languageIds: @["nif"],
    parse: proc(input: ParseInput): ParseResult {.closure.} =
      result = parseNif(input))
  d.highlightQuery = NifHighlightQuery
  d.render = proc(n: Node): string {.closure.} =
    result = toNif(n)
  registerDriver(d)
