## handleEvents/defineEvent, included into `ellipse/ui/events`, dispatched
## by invoked name. codegen lives in meventgen.
## handleEvents: event sections become frame handlers, rest runs inside.
## defineEvent Name(fields) declares the type a bare `emits Name` refs.
## parser: trailing block sticks to the command before it, so `event`
## arrives as Command(event, <head>, StmtList).
{.push gcsafe.}


import std/macros
import ./meventgen

macro handleEvents*(body: untyped): untyped =
  if body.kind != nnkStmtList:
    error("handleEvents: expected a block: `handleEvents: ...`", body)
  var sections = collectEventSections(body, "handleEvents",
                                      allowEmits = false)
  if sections.error.len == 0:
    checkSections(sections, "handleEvents", checkEmits = false)
  if sections.error.len > 0:
    error(sections.error, sections.errorAt)
  var nodes: seq[NimNode] = @[]
  emitEventFrame(nodes, sections, "handleEvents", "")
  result = newBlockStmt(newStmtList(nodes))

macro defineEvent*(head: untyped): untyped =
  ## top-level twin of `emits Name(...)`, for types widgets share via bare `emits Name`
  var sections = EventSections(decls: @[], handlers: @[], rest: @[], error: "")
  parseEventHead(sections, "defineEvent", head)
  if sections.error.len > 0:
    error(sections.error, head)
  if not sections.decls[0].declares:
    error("defineEvent: `" & sections.decls[0].name &
      "` needs a field list: `defineEvent " & sections.decls[0].name &
      "()` for none", head)
  var nodes: seq[NimNode] = @[]
  emitEventType(nodes, sections.decls[0],
                moduleNameOf(head.lineInfoObj))
  result = newStmtList()
  for n in nodes:
    result.add n
