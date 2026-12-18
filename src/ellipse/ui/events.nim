## events bubble up the live widget call stack

{.push gcsafe.}

import ./widgetIds
export widgetIds

type
  EventKind* = distinct uint32
    ## FNV-1a of qualified type name
  WidgetKey* = distinct uint64
  EventFlow* = enum
    Consumed
    Reemit
    Pass
  EventHandler* = proc (kind: EventKind, payload: pointer): EventFlow {.closure.}

  EventFrame = object
    id: WidgetId
    key: WidgetKey
    handler: EventHandler
    handles: seq[EventKind]
    children: uint32
    state: ptr EventState
    traceIndex: int

  EventRecord* = object
    kind*: EventKind
    name*: string
    source*: WidgetKey            ## innermost frame at emit, 0 = none
    path*: seq[WidgetKey]         ## visited frames, innermost first
    handledBy*: seq[WidgetKey]
    consumed*: bool

  WidgetTrace* = object
    key*: WidgetKey
    name*: string
    parent*: int              ## enclosing traced widget, -1 if none
    elemStart*, elemEnd*: int ## box declaration range, end exclusive

  EventState* = object
    rootChildren: uint32
    boxes: int
    liveLog, completedLog: seq[EventRecord]
    trace: seq[WidgetTrace]

  KindEntry = object
    kind: EventKind
    name: string

proc `==`*(a, b: EventKind): bool {.borrow.}
proc `==`*(a, b: WidgetKey): bool {.borrow.}
proc `$`*(k: EventKind): string = $uint32(k)
proc `$`*(k: WidgetKey): string = $uint64(k)

proc noHandler(kind: EventKind, payload: pointer): EventFlow = Pass

var
  frames {.threadvar.}: seq[EventFrame]
  defaultState {.threadvar.}: EventState
  activeState {.threadvar.}: ptr EventState
  dispatchDepth {.threadvar.}: int
  dispatchStart {.threadvar.}: int
  dispatchSource {.threadvar.}: WidgetId
  reemitRequested {.threadvar.}: bool
  traceOn {.threadvar.}: bool
  kinds {.threadvar.}: seq[KindEntry]

proc eventState(): ptr EventState =
  if activeState == nil: addr defaultState else: activeState

proc pushActiveEventState*(state: ptr EventState): ptr EventState =
  ## for hosts building outside gui.build (Owl ABI); pair with popActiveEventState
  result = activeState
  activeState = state

proc popActiveEventState*(previous: ptr EventState) =
  activeState = previous

template withEventState*(state: var EventState; body: untyped): untyped =
  block:
    let previous = activeState
    activeState = addr state
    try:
      body
    finally:
      activeState = previous

proc beginEventFrame*(state: var EventState) =
  state.rootChildren = 0
  state.boxes = 0
  state.liveLog = @[]
  state.trace = @[]

proc finishEventFrame*(state: var EventState) =
  state.completedLog = state.liveLog

proc liveCount*(state: EventState): int = state.liveLog.len

proc handledSince*(state: EventState; mark: int): bool =
  for i in mark ..< state.liveLog.len:
    if state.liveLog[i].handledBy.len > 0: return true

proc noteBoxDeclaration*(state: var EventState) =
  inc state.boxes


proc registerEventKind*(kind: EventKind, name: string) =
  ## generated code calls at module init. two names hashing to same kind
  ## = quit(1) - handlers would steal each other's events
  for e in kinds:
    if e.kind == kind:
      if e.name != name:
        echo "ellipse/ui/events: event kind collision between `", e.name,
          "` and `", name, "` -- rename one of them"
        quit 1
      return
  kinds.add KindEntry(kind: kind, name: name)

proc eventKindName*(kind: EventKind): string =
  for e in kinds:
    if e.kind == kind:
      return e.name
  return ""


proc mixKey(a: uint64, b: uint64): uint64 =
  var z = (a xor b) + 0x9E3779B97F4A7C15'u64
  z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
  z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
  result = z xor (z shr 31)

proc setWidgetTrace*(on: bool) =
  ## clearing deferred while frames open - they hold trace indices
  traceOn = on
  if frames.len == 0:
    eventState()[].trace = @[]

proc widgetTrace*(state: EventState): seq[WidgetTrace] =
  if traceOn: state.trace else: @[]

proc widgetTrace*(): seq[WidgetTrace] = eventState()[].widgetTrace()

proc pushEventFrame*(name: string; nameHash: uint32; id: WidgetId;
                     handler: EventHandler; handles: seq[EventKind]) =
  ## explicit ids key independently of sibling order
  let state = eventState()
  var parent = 0'u64
  var index: uint32
  if frames.len > 0 and frames[^1].state == state:
    parent = uint64(frames[^1].key)
    index = frames[^1].children
    inc frames[^1].children
  else:
    index = state[].rootChildren
    inc state[].rootChildren
  let base = mixKey(parent, uint64(nameHash))
  let key = WidgetKey(if id == WidgetId(): mixKey(base, uint64(index))
                      else: mixKey(base, id.eventIdentity()))
  var frame = EventFrame(id: id, key: key, handler: handler, handles: handles,
                         state: state, traceIndex: -1)
  if traceOn:
    var traceParent = -1
    for i in countdown(frames.high, 0):
      if frames[i].state == state and frames[i].traceIndex >= 0:
        traceParent = frames[i].traceIndex
        break
    frame.traceIndex = state[].trace.len
    state[].trace.add WidgetTrace(key: key, name: name, parent: traceParent,
      elemStart: state[].boxes, elemEnd: state[].boxes)
  frames.add frame

proc pushEventFrame*(name: string; nameHash: uint32; id: WidgetId) =
  pushEventFrame(name, nameHash, id, noHandler, @[])

proc popEventFrame*() =
  if frames.len > 0:
    let state = frames[^1].state
    let index = frames[^1].traceIndex
    if index >= 0:
      state[].trace[index].elemEnd = state[].boxes
    frames.setLen(frames.len - 1)

proc eventDepth*(): int =
  frames.len

proc currentWidgetKey*(): WidgetKey =
  if frames.len == 0:
    return WidgetKey(0'u64)
  return frames[^1].key


proc handles(f: EventFrame, kind: EventKind): bool =
  for k in f.handles:
    if k == kind:
      return true
  return false

proc reemit*() =
  ## handler-side: pass event up after returning, payload edits travel with it
  reemitRequested = true

proc dispatchEvent*(kind: EventKind, name: string, payload: pointer): bool =
  var at = frames.len - 1
  if dispatchDepth > 0:
    at = min(dispatchStart, frames.len - 1)
  var rec = EventRecord(kind: kind, name: name, path: @[], handledBy: @[],
                        consumed: false)
  if at >= 0:
    rec.source = frames[at].key
  let sourceId = if at >= 0: frames[at].id else: WidgetId()
  let savedStart = dispatchStart
  let savedReemit = reemitRequested
  let savedSource = dispatchSource
  dispatchSource = sourceId
  inc dispatchDepth
  try:
    while at >= 0:
      rec.path.add frames[at].key
      if handles(frames[at], kind):
        rec.handledBy.add frames[at].key
        reemitRequested = false
        dispatchStart = at - 1
        let handler = frames[at].handler
        let flow = handler(kind, payload)
        if flow == Consumed and not reemitRequested:
          rec.consumed = true
          break
      dec at
  finally:
    dec dispatchDepth
    dispatchStart = savedStart
    dispatchSource = savedSource
    reemitRequested = savedReemit
  result = rec.consumed
  eventState()[].liveLog.add rec

proc eventSourceId*(): WidgetId = dispatchSource

proc eventLog*(state: EventState): seq[EventRecord] =
  state.completedLog

proc currentEventLog*(state: EventState): seq[EventRecord] =
  state.liveLog

proc eventLog*(): seq[EventRecord] =
  ## previous completed frame's log (currentEventLog = live one)
  if activeState == nil: defaultState.liveLog else: activeState[].eventLog()

proc currentEventLog*(): seq[EventRecord] =
  eventState()[].currentEventLog()

include ./deps/mevents
