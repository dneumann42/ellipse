import std/[locks, math, os, strutils, tables, typetraits]
import bumpy
import sdl3
import sdl3_image
import sdl3_ttf
import ./sdlErrors
import ./drawing/artist2d
import ./ui/widgets/font
import ./asepriteTexture
export artist2d, font, asepriteTexture

type
  ResourceErrorKind* = enum
    NoLoader
    NotFound
    Duplicate
    TypeMismatch
    LoadPending
    LoadFailed
    UnloadFailed
    PackFailed
    InvalidArgument
    QueueFull
    Cancelled
    Closed
    Unsupported
  ResourceSpec* = object
    key*: string
    path*: string
    typeName*: string
    params*: string
    pack*: string
  ResourceFailure* = object
    key*: string
    path*: string
    typeName*: string
    error*: ref ResourceError
  PackLoadMode* = enum
    Atomic
    BestEffort
  PackLoadResult* = object
    pack*: string
    loaded*: seq[string]
    failures*: seq[ResourceFailure]
    cancelled*: bool
    rolledBack*: bool
  ResourceError* = object of CatchableError
    resourceKey*: string
    path*: string
    typeName*: string
    pack*: string
    jobId*: int64
    cause*: string
    packResult*: PackLoadResult
    hasPackResult*: bool
    case
    of NoLoader:
      discard
    of NotFound:
      discard
    of Duplicate:
      discard
    of TypeMismatch:
      discard
    of LoadPending:
      discard
    of LoadFailed:
      discard
    of UnloadFailed:
      discard
    of PackFailed:
      discard
    of InvalidArgument:
      discard
    of QueueFull:
      discard
    of Cancelled:
      discard
    of Closed:
      discard
    of Unsupported:
      discard
  LoadState* = enum
    NotLoaded
    Pending
    Loading
    Ready
    Failed
    Cancelled
  PackState* = LoadState
  AbstractResource* = ref object of RootObj
    key*: string
    path*: string
    typeName*: string
    params*: string
    pack*: string
    refCount*: int
    destroyEntry*: proc(res: ResourceManager, entry: AbstractResource) {.closure.}
  Resource*[T] = ref object of AbstractResource
    state*: T

  Font* = ref object
    handle*: sdl3_ttf.Font
    ptSize*: float32
  AbstractAsyncResource* = ref object of RootObj
    id*: int64
    key*: string
    state*: LoadState
    failure*: ref ResourceError
  AsyncResource*[T] = ref object of AbstractAsyncResource
    value*: T
  AbstractLoader* = ref object of RootObj
    buildSync*: proc(res: ResourceManager, spec: ResourceSpec): AbstractResource {.closure.}
    buildRaw*: proc(res: ResourceManager, spec: ResourceSpec, raw: string): AbstractResource {.closure.}
  Loader*[T] = ref object of AbstractLoader
    loadSync*: proc(res: ResourceManager, spec: ResourceSpec): T {.closure.}
    loadRaw*: proc(res: ResourceManager, spec: ResourceSpec, raw: string): T {.closure.}
    unload*: proc(res: ResourceManager, state: T) {.closure.}
    validate*: proc(state: T): bool {.closure.}
  ResourcePack* = object
    name*: string
    specs*: seq[ResourceSpec]
  ResourcePackLoad* = ref object
    name*: string
    mode*: PackLoadMode
    state*: PackState
    result*: PackLoadResult
    remaining: int
    installed: seq[string]
    cancelRequested: bool
  LoadOutcome = object
    ready: bool
    cancelled: bool
    entry: AbstractResource
    failure: ResourceFailure
  PendingJob = ref object
    id: int64
    spec: ResourceSpec
    loader: AbstractLoader
    deferred: bool
    packLoad: ResourcePackLoad
    genericHandle: AbstractAsyncResource
    applyOutcome: proc(res: ResourceManager, outcome: LoadOutcome) {.closure.}
    onSuccess: proc(res: ResourceManager, key: string) {.closure.}
    onFailure: proc(res: ResourceManager, key: string, failure: ResourceFailure) {.closure.}
    suppressPackFailure: bool
    callbackError: string
  WorkerJob = object
    id: int64
    pathPtr: cstring
    pathLen: int
  WorkerResult = object
    id: int64
    ok: bool
    bytesPtr: cstring
    byteLen: int
    errPtr: cstring
    errLen: int
  WorkerState = object
    lock: Lock
    stop: bool
    jobs: ptr UncheckedArray[ptr WorkerJob]
    jobHead, jobTail, jobCount: int
    results: ptr UncheckedArray[ptr WorkerResult]
    resultHead, resultTail, resultCount: int
    thread: Thread[ptr WorkerState]
  ResourceManager* = ref object
    renderer: Renderer
    artist: Artist2D
    closed: bool
    loaders: Table[string, AbstractLoader]
    entries: Table[string, AbstractResource]
    entryOrder: seq[string]
    pendingByKey: Table[string, PendingJob]
    pendingById: Table[int64, PendingJob]
    packs: Table[string, ResourcePackLoad]
    nextJobId: int64
    worker: ptr WorkerState
    ttfEnsured: bool
    ttfInitOwned: bool
    defaultFontSize*: float32

const
  WorkerJobCapacity = 256
  WorkerResultCapacity = 256

proc newResourceError*(kind: ResourceErrorKind, message: string): ref ResourceError =
  case kind:
  of NoLoader:
    new(result)
    result[] = NoLoader()
  of NotFound:
    new(result)
    result[] = NotFound()
  of Duplicate:
    new(result)
    result[] = Duplicate()
  of TypeMismatch:
    new(result)
    result[] = TypeMismatch()
  of LoadPending:
    new(result)
    result[] = LoadPending()
  of LoadFailed:
    new(result)
    result[] = LoadFailed()
  of UnloadFailed:
    new(result)
    result[] = UnloadFailed()
  of PackFailed:
    new(result)
    result[] = PackFailed()
  of InvalidArgument:
    new(result)
    result[] = InvalidArgument()
  of QueueFull:
    new(result)
    result[] = QueueFull()
  of Cancelled:
    new(result)
    result[] = Cancelled()
  of Closed:
    new(result)
    result[] = Closed()
  of Unsupported:
    new(result)
    result[] = Unsupported()
  result.msg = message

proc kindOf*(e: ref ResourceError): ResourceErrorKind =
  case e:
  of NoLoader: result = NoLoader
  of NotFound: result = NotFound
  of Duplicate: result = Duplicate
  of TypeMismatch: result = TypeMismatch
  of LoadPending: result = LoadPending
  of LoadFailed: result = LoadFailed
  of UnloadFailed: result = UnloadFailed
  of PackFailed: result = PackFailed
  of InvalidArgument: result = InvalidArgument
  of QueueFull: result = QueueFull
  of Cancelled: result = Cancelled
  of Closed: result = Closed
  of Unsupported: result = Unsupported

proc failResource*(kind: ResourceErrorKind, message: string)
    {.noreturn, raises: [ResourceError].} =
  raise newResourceError(kind, message)
func formatResourceError*(e: ref ResourceError): string =
  if e == nil: return "no error"
  result = e.msg
  var ctx: seq[string] = @[]
  if e.resourceKey.len > 0: ctx.add("key '" & e.resourceKey & "'")
  if e.path.len > 0 and e.path != e.resourceKey: ctx.add("path '" & e.path & "'")
  if e.typeName.len > 0: ctx.add("type " & e.typeName)
  if e.pack.len > 0: ctx.add("pack '" & e.pack & "'")
  if ctx.len > 0: result &= " [" & ctx.join(", ") & "]"
  if e.cause.len > 0 and e.cause != e.msg:
    result &= " (cause: " & e.cause & ")"

proc asUnloadFailed(e: ref ResourceError): ref ResourceError =
  result = newResourceError(UnloadFailed, e.msg)
  result.resourceKey = e.resourceKey
  result.path = e.path
  result.typeName = e.typeName
  result.pack = e.pack
  result.jobId = e.jobId
  result.cause = e.cause
  result.packResult = e.packResult
  result.hasPackResult = e.hasPackResult

proc enrichError(e: ref ResourceError, spec: ResourceSpec, jobId: int64 = 0): ref ResourceError =
  result = e
  if result.resourceKey.len == 0: result.resourceKey = spec.key
  if result.path.len == 0: result.path = spec.path
  if result.typeName.len == 0: result.typeName = spec.typeName
  if result.pack.len == 0: result.pack = spec.pack
  if result.jobId == 0 and jobId != 0: result.jobId = jobId
  if result.cause.len == 0 and result.msg.len > 0:
    result.cause = result.msg

proc wrapError(e: ref Exception, spec: ResourceSpec, jobId: int64 = 0): ref ResourceError =
  if e of ResourceError:
    return enrichError(cast[ref ResourceError](e), spec, jobId)
  let what = if spec.path.len > 0: spec.path else: spec.key
  result = newResourceError(LoadFailed,
    "Failed to load resource '" & spec.key & "' from '" & what & "': " & e.msg)
  result.cause = e.msg
  result = enrichError(result, spec, jobId)

proc makeFailure(spec: ResourceSpec, e: ref Exception, jobId: int64 = 0): ResourceFailure =
  ResourceFailure(key: spec.key, path: spec.path, typeName: spec.typeName,
    error: wrapError(e, spec, jobId))

proc failedOutcome(spec: ResourceSpec, e: ref Exception, jobId: int64 = 0): LoadOutcome =
  LoadOutcome(ready: false, failure: makeFailure(spec, e, jobId))
func ok*(f: ResourceFailure): bool = f.error == nil
func ok*(r: PackLoadResult): bool = r.failures.len == 0 and not r.cancelled
func ready*(h: AbstractAsyncResource): bool = h != nil and h.state == Ready
func failed*(h: AbstractAsyncResource): bool =
  h != nil and h.state in {Failed, Cancelled}
func done*(h: AbstractAsyncResource): bool =
  h != nil and h.state in {Ready, Failed, Cancelled}

template requireOpen(res: ResourceManager) =
  if res == nil:
    failResource(Closed, "ResourceManager is nil")
  if res.closed:
    failResource(Closed, "ResourceManager is closed")

proc checkKey(key, what: string) =
  if key.len == 0:
    failResource(InvalidArgument, what & " must not be empty")

proc mismatchError(spec: ResourceSpec, existing: AbstractResource): ref ResourceError =
  if existing.typeName != spec.typeName:
    result = newResourceError(TypeMismatch,
      "Resource key '" & spec.key & "' already holds a " & existing.typeName &
      ", not a " & spec.typeName)
  elif existing.path != spec.path or existing.params != spec.params:
    result = newResourceError(Duplicate,
      "Resource key '" & spec.key & "' is already loaded from '" & existing.path &
      "' with params '" & existing.params & "'; unload it before loading '" &
      spec.path & "' with params '" & spec.params & "'")
  else:
    return nil
  result = enrichError(result, spec)

proc removeFromOrder(res: ResourceManager, key: string) =
  for i, k in res.entryOrder:
    if k == key:
      res.entryOrder.delete(i)
      break

proc makeEntry[T](spec: ResourceSpec, typeName: string, state: T,
                  unload: proc(res: ResourceManager, state: T) {.closure.}): AbstractResource =
  result = Resource[T](key: spec.key, path: spec.path, typeName: typeName,
    params: spec.params, pack: spec.pack, refCount: 1, state: state)
  result.destroyEntry = proc(res: ResourceManager, entry: AbstractResource) {.closure.} =
    unload(res, cast[Resource[T]](entry).state)

proc destroyLoadedEntry(res: ResourceManager, entry: AbstractResource) =
  if entry != nil and entry.destroyEntry != nil:
    try:
      entry.destroyEntry(res, entry)
    except CatchableError as e:
      var err = wrapError(e, ResourceSpec(key: entry.key, path: entry.path,
        typeName: entry.typeName, pack: entry.pack))
      raise asUnloadFailed(err)

proc releaseOnce(res: ResourceManager, key: string): ResourceFailure =
  if key notin res.entries:
    return ResourceFailure(key: key)
  let entry = res.entries[key]
  dec entry.refCount
  if entry.refCount > 0:
    return ResourceFailure(key: key)
  res.entries.del(key)
  res.removeFromOrder(key)
  try:
    destroyLoadedEntry(res, entry)
  except CatchableError as e:
    return makeFailure(ResourceSpec(key: entry.key, path: entry.path,
      typeName: entry.typeName, pack: entry.pack), e)
  ResourceFailure(key: key)

proc registerLoader*[T](res: ResourceManager,
    loadFn: proc(res: ResourceManager, spec: ResourceSpec): T {.closure.},
    unloadFn: proc(res: ResourceManager, state: T) {.closure.},
    loadRawFn: proc(res: ResourceManager, spec: ResourceSpec, raw: string): T {.closure.} = nil,
    validate: proc(state: T): bool {.closure.} = nil) =
  requireOpen(res)
  let loader = Loader[T](loadSync: loadFn, loadRaw: loadRawFn, unload: unloadFn,
    validate: validate)
  loader.buildSync = proc(res: ResourceManager, spec: ResourceSpec): AbstractResource {.closure.} =
    let state = loadFn(res, spec)
    if validate != nil and not validate(state):
      try: unloadFn(res, state)
      except CatchableError: discard
      failResource(LoadFailed, name(T) & " loader returned an invalid " &
        "resource for key '" & spec.key & "'")
    makeEntry(spec, name(T), state, unloadFn)
  if loadRawFn != nil:
    loader.buildRaw = proc(res: ResourceManager, spec: ResourceSpec,
                           raw: string): AbstractResource {.closure.} =
      let state = loadRawFn(res, spec, raw)
      if validate != nil and not validate(state):
        try: unloadFn(res, state)
        except CatchableError: discard
        failResource(LoadFailed, name(T) & " loader returned an invalid " &
          "resource for key '" & spec.key & "'")
      makeEntry(spec, name(T), state, unloadFn)
  res.loaders[name(T)] = loader

proc registerLoader*[T](res: ResourceManager,
    loadFn: proc(res: ResourceManager, path: string): T {.closure.},
    unloadFn: proc(res: ResourceManager, state: T) {.closure.},
    loadRawFn: proc(res: ResourceManager, spec: ResourceSpec, raw: string): T {.closure.} = nil,
    validate: proc(state: T): bool {.closure.} = nil) =
  registerLoader[T](res,
    proc(res: ResourceManager, spec: ResourceSpec): T {.closure.} =
      loadFn(res, spec.path),
    unloadFn, loadRawFn, validate)

proc unregisterLoader*[T](res: ResourceManager): bool {.discardable.} =
  if res == nil: return false
  res.loaders.hasKey(name(T)) and (res.loaders.del(name(T)); true)

proc lookupLoader(res: ResourceManager, spec: ResourceSpec): AbstractLoader =
  if spec.typeName in res.loaders:
    return res.loaders[spec.typeName]
  failResource(NoLoader, "No loader registered for resource type '" &
    spec.typeName & "' (register one with registerLoader)")

proc obtainErased(res: ResourceManager, spec: ResourceSpec):
    tuple[entry: AbstractResource, created: bool] =
  requireOpen(res)
  checkKey(spec.key, "Resource key")
  if spec.key in res.pendingByKey:
    var err = newResourceError(LoadPending,
      "Resource '" & spec.key & "' is still loading asynchronously; cancel it, poll() it to completion, or wait() for it")
    raise enrichError(err, spec)
  if spec.key in res.entries:
    let existing = res.entries[spec.key]
    let mismatch = mismatchError(spec, existing)
    if mismatch != nil: raise mismatch
    inc existing.refCount
    return (existing, false)
  let loader = lookupLoader(res, spec)
  var entry: AbstractResource
  try:
    entry = loader.buildSync(res, spec)
  except CatchableError as e:
    raise wrapError(e, spec)
  res.entries[spec.key] = entry
  res.entryOrder.add(spec.key)
  (entry, true)

proc load*[T](res: ResourceManager, spec: ResourceSpec): T {.discardable.} =
  var spec = spec
  spec.typeName = name(T)
  cast[Resource[T]](res.obtainErased(spec).entry).state

proc load*[T](res: ResourceManager; key, path: string; params = ""): T {.discardable.} =
  load[T](res, ResourceSpec(key: key, path: path, params: params))

proc load*[T](res: ResourceManager; typ: typedesc[T]; key, path: string; params = ""): T {.discardable.} =
  load[T](res, key, path, params)

proc get*[T](res: ResourceManager, key: string): T =
  if res == nil or key notin res.entries:
    if res != nil and key in res.pendingByKey:
      failResource(LoadPending, "Resource '" & key &
        "' is still loading; poll()/wait() for it, then get() it")
    failResource(NotFound, "No resource loaded under key '" & key & "'")
  let entry = res.entries[key]
  if entry.typeName != name(T):
    failResource(TypeMismatch, "Resource '" & key & "' is a " &
      entry.typeName & ", not a " & name(T))
  cast[Resource[T]](entry).state

proc get*[T](res: ResourceManager; typ: typedesc[T]; key: string): T =
  get[T](res, key)

proc tryGet*[T](res: ResourceManager, key: string, value: var T): bool =
  if res == nil or key notin res.entries: return false
  let entry = res.entries[key]
  if entry.typeName != name(T): return false
  value = cast[Resource[T]](entry).state
  true

proc has*(res: ResourceManager, key: string): bool =
  res != nil and key in res.entries

proc find*(res: ResourceManager, key: string): AbstractResource =
  if res != nil and key in res.entries:
    return res.entries[key]
  nil

proc refCount*(res: ResourceManager, key: string): int =
  if res != nil and key in res.entries:
    return res.entries[key].refCount
  0

proc retain*(res: ResourceManager, key: string): int {.discardable.} =
  requireOpen(res)
  if key notin res.entries:
    failResource(NotFound, "No resource loaded under key '" & key & "'")
  inc res.entries[key].refCount
  res.entries[key].refCount

proc release*(res: ResourceManager, key: string): bool {.discardable.} =
  requireOpen(res)
  if key notin res.entries:
    failResource(NotFound, "No resource loaded under key '" & key & "'")
  let entry = res.entries[key]
  dec entry.refCount
  if entry.refCount > 0: return false
  res.entries.del(key)
  res.removeFromOrder(key)
  destroyLoadedEntry(res, entry)
  true

proc cancel*(res: ResourceManager, key: string): bool {.discardable.}

proc unload*(res: ResourceManager, key: string): bool {.discardable.} =
  if res == nil or res.closed: return false
  if key in res.pendingByKey:
    discard res.cancel(key)
  if key notin res.entries: return false
  let entry = res.entries[key]
  res.entries.del(key)
  res.removeFromOrder(key)
  destroyLoadedEntry(res, entry)
  true

proc resourcePack*(name: string): ResourcePack =
  checkKey(name, "Pack name")
  ResourcePack(name: name)

proc addToPack(pack: var ResourcePack, spec: ResourceSpec) =
  for s in pack.specs:
    if s.key == spec.key:
      failResource(Duplicate, "Pack '" & pack.name & "' already declares '" &
        spec.key & "'")
  pack.specs.add(spec)

proc add*[T](pack: var ResourcePack; key, path: string; params = "") =
  checkKey(key, "Resource key")
  pack.addToPack(ResourceSpec(key: key, path: path, typeName: name(T), params: params))

proc add*[T](pack: var ResourcePack; typ: typedesc[T]; key, path: string; params = "") =
  add[T](pack, key, path, params)

proc add*(pack: var ResourcePack, spec: ResourceSpec) =
  checkKey(spec.key, "Resource key")
  checkKey(spec.typeName, "Resource type name")
  pack.addToPack(spec)

proc addTexture*(pack: var ResourcePack, key, path: string) =
  add[Texture](pack, key, path)

proc addSurface*(pack: var ResourcePack, key, path: string) =
  add[ptr Surface](pack, key, path)

proc addFont*(pack: var ResourcePack, key, path: string, ptsize = 16'f32) =
  add[Font](pack, key, path, "size=" & $ptsize)

proc addData*(pack: var ResourcePack, key, path: string) =
  add[string](pack, key, path)

proc texture2DParams(filter: FilterMode): string =
  if filter == Nearest: "filter=nearest" else: ""

proc filterFromSpec(spec: ResourceSpec): FilterMode =
  result = Linear
  if spec.params.len == 0: return
  for part in spec.params.split(';'):
    let trimmed = part.strip()
    if trimmed.len == 0: continue
    let eq = trimmed.find('=')
    if eq < 0:
      failResource(InvalidArgument, "Bad Texture2D params '" & spec.params &
        "'; expected filter=linear|nearest")
    let pname = trimmed[0 ..< eq].strip().toLowerAscii()
    let value = trimmed[eq + 1 .. ^1].strip().toLowerAscii()
    if pname != "filter":
      failResource(InvalidArgument, "Unknown Texture2D param '" & pname &
        "' in '" & spec.params & "'; supported: filter")
    case value
    of "linear": result = Linear
    of "nearest": result = Nearest
    else:
      failResource(InvalidArgument, "Bad Texture2D filter '" & value &
        "'; expected linear|nearest")

proc addTexture2D*(pack: var ResourcePack, key, path: string, filter = Linear) =
  add[Texture2D](pack, key, path, texture2DParams(filter))

proc addArtistTexture*(pack: var ResourcePack, key, path: string) =
  pack.addTexture2D(key, path)

proc addAsepriteTexture*(pack: var ResourcePack, key, path: string,
                         filter = Linear, frame = 0) =
  ## aseprite via its loader (SDL_image can't read it; Texture2D loader
  ## routes there anyway) - this just spells frame/filter params
  var params = texture2DParams(filter)
  if frame != 0:
    if params.len > 0:
      params.add ';'
    params.add "frame=" & $frame
  add[Texture2D](pack, key, path, params)

proc addWidgetFont*(pack: var ResourcePack, key, path: string;
                    fallbacks: openArray[string] = [];
                    icons: openArray[string] = []) =
  ## fallbacks/icons ride in spec.params as fallback=/icon= pairs, so
  ## paths can't contain ';' or '='. icon codepoints win over text faces.
  var params = ""
  proc addParam(name, value: string) =
    if params.len > 0: params.add ';'
    params.add name & "=" & value
  for path in fallbacks: addParam("fallback", path)
  for path in icons: addParam("icon", path)
  add[WidgetFont](pack, key, path, params)

proc rollbackInstalled(res: ResourceManager, packLoad: ResourcePackLoad) =
  for key in packLoad.installed:
    let failure = res.releaseOnce(key)
    if failure.error != nil:
      packLoad.result.failures.add(failure)
  packLoad.installed.setLen(0)
  packLoad.result.loaded.setLen(0)
  packLoad.result.rolledBack = true

proc finalizePackLoad(res: ResourceManager, packLoad: ResourcePackLoad) =
  if packLoad.state != Loading: return
  packLoad.result.pack = packLoad.name
  if packLoad.cancelRequested:
    packLoad.result.cancelled = true
    res.rollbackInstalled(packLoad)
    packLoad.state = Cancelled
  elif packLoad.mode == Atomic and packLoad.result.failures.len > 0:
    res.rollbackInstalled(packLoad)
    packLoad.state = Failed
  else:
    packLoad.state = Ready

proc loadPack*(res: ResourceManager, pack: ResourcePack,
               mode: PackLoadMode = Atomic): PackLoadResult =
  requireOpen(res)
  checkKey(pack.name, "Pack name")
  if pack.name in res.packs and
      res.packs[pack.name].state in {Loading, Ready}:
    failResource(Duplicate, "Pack '" & pack.name & "' is already loaded")
  let packLoad = ResourcePackLoad(name: pack.name, mode: mode, state: Loading)
  packLoad.result.pack = pack.name
  res.packs[pack.name] = packLoad
  for rawSpec in pack.specs:
    var spec = rawSpec
    spec.pack = pack.name
    try:
      let obtained = res.obtainErased(spec)
      packLoad.installed.add(obtained.entry.key)
      packLoad.result.loaded.add(obtained.entry.key)
    except CatchableError as e:
      packLoad.result.failures.add(makeFailure(spec, e))
  if mode == Atomic and packLoad.result.failures.len > 0:
    res.rollbackInstalled(packLoad)
    packLoad.state = Failed
    var err = newResourceError(PackFailed, "Pack '" & pack.name & "' failed to " &
      "load (" & $packLoad.result.failures.len & " failure(s)); rolled back")
    err.pack = pack.name
    err.packResult = packLoad.result
    err.hasPackResult = true
    raise err
  packLoad.state = Ready
  packLoad.result

proc cancelPack*(res: ResourceManager, name: string): bool {.discardable.}

proc unloadPack*(res: ResourceManager, name: string): seq[ResourceFailure] {.discardable.} =
  result = @[]
  if res == nil or res.closed or name notin res.packs: return
  let packLoad = res.packs[name]
  if packLoad.state == Loading:
    discard res.cancelPack(name)
  for key in packLoad.installed:
    let failure = res.releaseOnce(key)
    if failure.error != nil: result.add(failure)
  res.packs.del(name)

proc packState*(res: ResourceManager, name: string): PackState =
  if res != nil and name in res.packs: res.packs[name].state
  else: NotLoaded

proc packResult*(res: ResourceManager, name: string): PackLoadResult =
  if res != nil and name in res.packs: res.packs[name].result
  else: PackLoadResult(pack: name)

proc packLoad*(res: ResourceManager, name: string): ResourcePackLoad =
  if res != nil and name in res.packs:
    return res.packs[name]
  nil

proc dupSharedBytes(data: string): tuple[p: cstring, len: int] {.gcsafe.} =
  result.len = data.len
  result.p = cast[cstring](allocShared(data.len + 1))
  if data.len > 0:
    copyMem(result.p, unsafeAddr data[0], data.len)
  cast[ptr UncheckedArray[char]](result.p)[data.len] = '\0'

proc freeSharedBytes(p: cstring) {.gcsafe.} =
  if p != nil:
    freeShared(cast[ptr byte](p))

proc sharedBytesToString(p: cstring, len: int): string {.gcsafe.} =
  result = newString(len)
  if len > 0:
    copyMem(addr result[0], p, len)

proc workerMain(state: ptr WorkerState) {.thread, gcsafe.} =
  while true:
    var job: ptr WorkerJob = nil
    acquire(state.lock)
    while state.jobCount == 0 and not state.stop:
      release(state.lock)
      sleep(1)
      acquire(state.lock)
    if state.jobCount > 0:
      job = state.jobs[state.jobHead]
      state.jobs[state.jobHead] = nil
      state.jobHead = (state.jobHead + 1) mod WorkerJobCapacity
      dec state.jobCount
    release(state.lock)
    if job == nil:
      if state.stop: break
      continue
    if state.stop:
      freeSharedBytes(job.pathPtr)
      freeShared(job)
      continue
    let path = sharedBytesToString(job.pathPtr, job.pathLen)
    let res = cast[ptr WorkerResult](allocShared0(sizeof(WorkerResult)))
    res.id = job.id
    try:
      let bytes = readFile(path)
      let dup = dupSharedBytes(bytes)
      res.ok = true
      res.bytesPtr = dup.p
      res.byteLen = dup.len
    except Exception as e:
      let dup = dupSharedBytes(e.msg)
      res.ok = false
      res.errPtr = dup.p
      res.errLen = dup.len
    freeSharedBytes(job.pathPtr)
    freeShared(job)
    while true:
      acquire(state.lock)
      let stopping = state.stop
      if not stopping and state.resultCount < WorkerResultCapacity:
        state.results[state.resultTail] = res
        state.resultTail = (state.resultTail + 1) mod WorkerResultCapacity
        inc state.resultCount
        release(state.lock)
        break
      release(state.lock)
      if stopping:
        freeSharedBytes(res.bytesPtr)
        freeSharedBytes(res.errPtr)
        freeShared(res)
        break
      sleep(1)

proc startWorker(res: ResourceManager) =
  if res.worker != nil: return
  when compileOption("threads"):
    let state = cast[ptr WorkerState](allocShared0(sizeof(WorkerState)))
    initLock(state.lock)
    state.jobs = cast[ptr UncheckedArray[ptr WorkerJob]](
      allocShared0(WorkerJobCapacity * sizeof(ptr WorkerJob)))
    state.results = cast[ptr UncheckedArray[ptr WorkerResult]](
      allocShared0(WorkerResultCapacity * sizeof(ptr WorkerResult)))
    res.worker = state
    createThread(state.thread, workerMain, state)
  else:
    failResource(Unsupported, "Asynchronous file loading requires the " &
      "--threads:on compiler option")

proc enqueueWorkerJob(res: ResourceManager, jobId: int64, path: string) =
  let state = res.worker
  let job = cast[ptr WorkerJob](allocShared0(sizeof(WorkerJob)))
  job.id = jobId
  let dup = dupSharedBytes(path)
  job.pathPtr = dup.p
  job.pathLen = dup.len
  acquire(state.lock)
  if state.jobCount >= WorkerJobCapacity:
    release(state.lock)
    freeSharedBytes(job.pathPtr)
    freeShared(job)
    failResource(QueueFull, "Async resource queue is full (" &
      $WorkerJobCapacity & " jobs); poll() and retry")
  state.jobs[state.jobTail] = job
  state.jobTail = (state.jobTail + 1) mod WorkerJobCapacity
  inc state.jobCount
  release(state.lock)

proc stopWorker(res: ResourceManager) =
  if res.worker == nil: return
  let state = res.worker
  acquire(state.lock)
  state.stop = true
  release(state.lock)
  joinThread(state.thread)
  for i in 0 ..< state.resultCount:
    let r = state.results[(state.resultHead + i) mod WorkerResultCapacity]
    if r != nil:
      freeSharedBytes(r.bytesPtr)
      freeSharedBytes(r.errPtr)
      freeShared(r)
  for i in 0 ..< state.jobCount:
    let j = state.jobs[(state.jobHead + i) mod WorkerJobCapacity]
    if j != nil:
      freeSharedBytes(j.pathPtr)
      freeShared(j)
  freeShared(state.jobs)
  freeShared(state.results)
  deinitLock(state.lock)
  freeShared(state)
  res.worker = nil

proc notePackOutcome(res: ResourceManager, job: PendingJob, outcome: LoadOutcome) =
  let packLoad = job.packLoad
  if packLoad == nil: return
  if packLoad.remaining > 0: dec packLoad.remaining
  if outcome.ready:
    packLoad.installed.add(job.spec.key)
    packLoad.result.loaded.add(job.spec.key)
  elif not outcome.cancelled or not job.suppressPackFailure:
    packLoad.result.failures.add(outcome.failure)
  if packLoad.remaining == 0:
    res.finalizePackLoad(packLoad)

proc finalizeJob(res: ResourceManager, job: PendingJob, outcome: LoadOutcome) =
  var outcome = outcome
  if outcome.ready:
    let key = outcome.entry.key
    if key in res.entries:
      try:
        destroyLoadedEntry(res, outcome.entry)
      except CatchableError:
        discard
      outcome.entry = res.entries[key]
    else:
      res.entries[key] = outcome.entry
      res.entryOrder.add(key)
  if job.applyOutcome != nil:
    try:
      job.applyOutcome(res, outcome)
    except CatchableError as e:
      job.callbackError = e.msg
  res.notePackOutcome(job, outcome)
  try:
    if outcome.ready and job.onSuccess != nil:
      job.onSuccess(res, job.spec.key)
    elif not outcome.ready and job.onFailure != nil:
      job.onFailure(res, job.spec.key, outcome.failure)
  except CatchableError as e:
    job.callbackError = e.msg

proc removePending(res: ResourceManager, job: PendingJob) =
  res.pendingByKey.del(job.spec.key)
  res.pendingById.del(job.id)

proc outcomeFromBuild(res: ResourceManager, job: PendingJob,
                      raw: string, useRaw: bool): LoadOutcome =
  try:
    let entry = if useRaw and job.loader.buildRaw != nil:
      job.loader.buildRaw(res, job.spec, raw)
    else:
      job.loader.buildSync(res, job.spec)
    LoadOutcome(ready: true, entry: entry)
  except CatchableError as e:
    failedOutcome(job.spec, e, job.id)

proc enqueueJob(res: ResourceManager, spec: ResourceSpec,
                packLoad: ResourcePackLoad,
                genericHandle: AbstractAsyncResource,
                applyOutcome: proc(res: ResourceManager, outcome: LoadOutcome) {.closure.},
                onSuccessE: proc(res: ResourceManager, key: string) {.closure.},
                onFailureE: proc(res: ResourceManager, key: string, failure: ResourceFailure) {.closure.}
                ): PendingJob =
  result = PendingJob(spec: spec, packLoad: packLoad, genericHandle: genericHandle,
    applyOutcome: applyOutcome, onSuccess: onSuccessE, onFailure: onFailureE)
  result.loader = lookupLoader(res, spec)
  result.id = res.nextJobId + 1
  result.deferred = result.loader.buildRaw == nil
  if not result.deferred:
    res.startWorker()
    res.enqueueWorkerJob(result.id, spec.path)
  res.nextJobId = result.id
  res.pendingByKey[spec.key] = result
  res.pendingById[result.id] = result

proc cancelJob(res: ResourceManager, job: PendingJob): bool =
  if job == nil or job.id notin res.pendingById: return false
  res.removePending(job)
  var err = newResourceError(Cancelled,
    "Load of resource '" & job.spec.key & "' was cancelled")
  err = enrichError(err, job.spec, job.id)
  let outcome = LoadOutcome(ready: false, cancelled: true,
    failure: ResourceFailure(key: job.spec.key, path: job.spec.path,
      typeName: job.spec.typeName, error: err))
  res.finalizeJob(job, outcome)
  true

proc cancel*(res: ResourceManager, key: string): bool {.discardable.} =
  if res == nil or res.closed or key notin res.pendingByKey: return false
  res.cancelJob(res.pendingByKey[key])

proc cancel*[T](res: ResourceManager, handle: AsyncResource[T]): bool {.discardable.} =
  if handle == nil: return false
  res.cancel(handle.key)

proc cancelPack*(res: ResourceManager, name: string): bool {.discardable.} =
  if res == nil or res.closed or name notin res.packs: return false
  let packLoad = res.packs[name]
  if packLoad.state != Loading: return false
  packLoad.cancelRequested = true
  var jobs: seq[PendingJob] = @[]
  for job in res.pendingById.values:
    if job.packLoad == packLoad:
      job.suppressPackFailure = true
      jobs.add(job)
  for job in jobs:
    discard res.cancelJob(job)
  if packLoad.state == Loading:
    packLoad.remaining = 0
    res.finalizePackLoad(packLoad)
  true

proc loadAsync*[T](res: ResourceManager, spec: ResourceSpec,
    onSuccess: proc(res: ResourceManager, value: T) {.closure.} = nil,
    onFailure: proc(res: ResourceManager, key: string, error: ref ResourceError) {.closure.} = nil
    ): AsyncResource[T] {.discardable.} =
  requireOpen(res)
  var spec = spec
  spec.typeName = name(T)
  spec.pack = ""
  checkKey(spec.key, "Resource key")
  if spec.key in res.entries:
    let existing = res.entries[spec.key]
    let mismatch = mismatchError(spec, existing)
    if mismatch != nil: raise mismatch
    inc existing.refCount
    return AsyncResource[T](id: 0, key: spec.key, state: Ready,
      value: cast[Resource[T]](existing).state)
  if spec.key in res.pendingByKey:
    let job = res.pendingByKey[spec.key]
    if job.spec.typeName != spec.typeName:
      failResource(TypeMismatch, "Resource '" & spec.key & "' is loading as a " &
        job.spec.typeName & ", not a " & spec.typeName)
    if job.spec.path != spec.path or job.spec.params != spec.params:
      failResource(Duplicate, "Resource '" & spec.key & "' is already loading from '" &
        job.spec.path & "'; cancel it before loading from '" & spec.path & "'")
    return cast[AsyncResource[T]](job.genericHandle)
  discard lookupLoader(res, spec)
  result = AsyncResource[T](key: spec.key, state: Pending)
  let handle = result
  var onSuccessE: proc(res: ResourceManager, key: string) {.closure.}
  if onSuccess != nil:
    onSuccessE = proc(res: ResourceManager, key: string) {.closure.} =
      onSuccess(res, cast[Resource[T]](res.entries[key]).state)
  var onFailureE: proc(res: ResourceManager, key: string, failure: ResourceFailure) {.closure.}
  if onFailure != nil:
    onFailureE = proc(res: ResourceManager, key: string, failure: ResourceFailure) {.closure.} =
      onFailure(res, key, failure.error)
  let applyOutcome = proc(res: ResourceManager, outcome: LoadOutcome) {.closure.} =
    if outcome.ready:
      handle.state = Ready
      handle.value = cast[Resource[T]](outcome.entry).state
    else:
      handle.state = if outcome.cancelled: Cancelled else: Failed
      handle.failure = outcome.failure.error
  let job = res.enqueueJob(spec, nil, handle, applyOutcome, onSuccessE, onFailureE)
  handle.id = job.id
  if handle.state == Pending:
    handle.state = Loading

proc loadAsync*[T](res: ResourceManager; key, path: string; params = "",
    onSuccess: proc(res: ResourceManager, value: T) {.closure.} = nil,
    onFailure: proc(res: ResourceManager, key: string, error: ref ResourceError) {.closure.} = nil
    ): AsyncResource[T] {.discardable.} =
  loadAsync[T](res, ResourceSpec(key: key, path: path, params: params), onSuccess, onFailure)

proc loadAsync*[T](res: ResourceManager; typ: typedesc[T]; key, path: string; params = "",
    onSuccess: proc(res: ResourceManager, value: T) {.closure.} = nil,
    onFailure: proc(res: ResourceManager, key: string, error: ref ResourceError) {.closure.} = nil
    ): AsyncResource[T] {.discardable.} =
  loadAsync[T](res, key, path, params, onSuccess, onFailure)

proc get*[T](handle: AsyncResource[T]): T =
  if handle == nil:
    failResource(NotFound, "AsyncResource handle is nil")
  case handle.state
  of Ready:
    handle.value
  of Failed, Cancelled:
    raise handle.failure
  of NotLoaded, Pending, Loading:
    failResource(LoadPending, "Resource '" & handle.key & "' has not finished loading")

proc poll*(res: ResourceManager, maxFinalize = high(int)): int {.discardable.} =
  if res == nil or res.closed or maxFinalize <= 0: return 0
  block deferred:
    var keys: seq[string] = @[]
    for k in res.pendingByKey.keys: keys.add(k)
    for key in keys:
      if result >= maxFinalize: break
      if key notin res.pendingByKey: continue
      let job = res.pendingByKey[key]
      if not job.deferred: continue
      res.removePending(job)
      res.finalizeJob(job, res.outcomeFromBuild(job, "", false))
      inc result
  if res.worker == nil: return
  let state = res.worker
  while result < maxFinalize:
    acquire(state.lock)
    if state.resultCount == 0:
      release(state.lock)
      break
    let raw = state.results[state.resultHead]
    state.results[state.resultHead] = nil
    state.resultHead = (state.resultHead + 1) mod WorkerResultCapacity
    dec state.resultCount
    release(state.lock)
    let jobId = raw.id
    let ok = raw.ok
    let bytes = if ok: sharedBytesToString(raw.bytesPtr, raw.byteLen) else: ""
    let errMsg = if ok: "" else: sharedBytesToString(raw.errPtr, raw.errLen)
    freeSharedBytes(raw.bytesPtr)
    freeSharedBytes(raw.errPtr)
    freeShared(raw)
    if jobId notin res.pendingById:
      continue
    let job = res.pendingById[jobId]
    res.removePending(job)
    var outcome: LoadOutcome
    if ok:
      outcome = res.outcomeFromBuild(job, bytes, true)
    else:
      var err = newResourceError(LoadFailed,
        "Failed to load resource '" & job.spec.key & "' from '" & job.spec.path &
        "': " & errMsg)
      err.cause = errMsg
      err = enrichError(err, job.spec, job.id)
      outcome = LoadOutcome(ready: false, failure: ResourceFailure(
        key: job.spec.key, path: job.spec.path, typeName: job.spec.typeName, error: err))
    res.finalizeJob(job, outcome)
    inc result
  result

proc wait*[T](res: ResourceManager, handle: AsyncResource[T], timeoutMs = -1): bool =
  var waited = 0
  while handle == nil or not handle.done:
    if handle == nil: return false
    discard res.poll()
    if handle.done: break
    if timeoutMs >= 0 and waited >= timeoutMs: return false
    sleep(1)
    inc waited
  handle.ready

proc loadPackAsync*(res: ResourceManager, pack: ResourcePack,
                    mode: PackLoadMode = Atomic): ResourcePackLoad {.discardable.} =
  requireOpen(res)
  checkKey(pack.name, "Pack name")
  if pack.name in res.packs and
      res.packs[pack.name].state in {Loading, Ready}:
    failResource(Duplicate, "Pack '" & pack.name & "' is already loaded")
  result = ResourcePackLoad(name: pack.name, mode: mode, state: Loading)
  result.result.pack = pack.name
  res.packs[pack.name] = result
  let packLoad = result
  let noop = proc(res: ResourceManager, outcome: LoadOutcome) {.closure.} = discard
  for rawSpec in pack.specs:
    var spec = rawSpec
    spec.pack = pack.name
    if spec.key in res.entries:
      let existing = res.entries[spec.key]
      let mismatch = mismatchError(spec, existing)
      if mismatch != nil:
        packLoad.result.failures.add(ResourceFailure(key: spec.key, path: spec.path,
          typeName: spec.typeName, error: mismatch))
        continue
      inc existing.refCount
      packLoad.installed.add(spec.key)
      packLoad.result.loaded.add(spec.key)
      continue
    if spec.key in res.pendingByKey:
      var err = newResourceError(LoadPending,
        "Resource '" & spec.key & "' is already loading outside pack '" & pack.name & "'")
      packLoad.result.failures.add(ResourceFailure(key: spec.key, path: spec.path,
        typeName: spec.typeName, error: enrichError(err, spec)))
      continue
    try:
      discard lookupLoader(res, spec)
    except CatchableError as e:
      packLoad.result.failures.add(makeFailure(spec, e))
      continue
    try:
      discard res.enqueueJob(spec, packLoad, nil, noop, nil, nil)
      inc packLoad.remaining
    except CatchableError as e:
      packLoad.result.failures.add(makeFailure(spec, e))
  if packLoad.remaining == 0:
    res.finalizePackLoad(packLoad)

proc wait*(res: ResourceManager, packLoad: ResourcePackLoad, timeoutMs = -1): bool =
  var waited = 0
  while packLoad == nil or packLoad.state == Loading:
    if packLoad == nil: return false
    discard res.poll()
    if packLoad.state != Loading: break
    if timeoutMs >= 0 and waited >= timeoutMs: return false
    sleep(1)
    inc waited
  packLoad != nil and packLoad.state == Ready

proc isLoading*(res: ResourceManager, key: string): bool =
  res != nil and key in res.pendingByKey

proc pendingCount*(res: ResourceManager): int =
  if res != nil:
    return res.pendingById.len
  0

proc close*(res: ResourceManager): seq[ResourceFailure] {.discardable.} =
  result = @[]
  if res == nil or res.closed: return
  res.closed = true
  var jobs: seq[PendingJob] = @[]
  for job in res.pendingById.values: jobs.add(job)
  res.packs.clear()
  for job in jobs:
    discard res.cancelJob(job)
  res.stopWorker()
  for i in countdown(res.entryOrder.high, 0):
    let key = res.entryOrder[i]
    if key in res.entries:
      let entry = res.entries[key]
      res.entries.del(key)
      try:
        destroyLoadedEntry(res, entry)
      except CatchableError as e:
        result.add(makeFailure(ResourceSpec(key: entry.key, path: entry.path,
          typeName: entry.typeName, pack: entry.pack), e))
  res.entries.clear()
  res.entryOrder.setLen(0)
  res.pendingByKey.clear()
  res.pendingById.clear()
  if res.ttfEnsured and res.ttfInitOwned:
    sdl3_ttf.quit()
  res.ttfEnsured = false
  res.ttfInitOwned = false

proc shutdown*(res: ResourceManager): seq[ResourceFailure] {.discardable.} =
  res.close()

proc ensureTtf(res: ResourceManager) =
  if res.ttfEnsured: return
  if sdl3_ttf.wasInit() == 0:
    if not sdl3_ttf.init():
      failSDL("Initialize SDL_ttf")
    res.ttfInitOwned = true
  res.ttfEnsured = true

proc fontSizeFromSpec(res: ResourceManager, spec: ResourceSpec): float32 =
  result = res.defaultFontSize
  if result <= 0: result = 16'f32
  if spec.params.len == 0: return
  for part in spec.params.split(';'):
    let trimmed = part.strip()
    if trimmed.len == 0: continue
    let eq = trimmed.find('=')
    if eq < 0:
      failResource(InvalidArgument, "Bad font params '" & spec.params &
        "'; expected size=<points>")
    let pname = trimmed[0 ..< eq].strip()
    let value = trimmed[eq + 1 .. ^1].strip()
    if pname != "size":
      failResource(InvalidArgument, "Unknown font param '" & pname &
        "' in '" & spec.params & "'; supported: size")
    try:
      result = parseFloat(value).float32
    except ValueError:
      failResource(InvalidArgument, "Bad font size '" & value & "'")
  if not (result > 0 and result < Inf):
    failResource(InvalidArgument, "Font size must be positive, got " & $result)

proc memStream(raw: string): IOStream =
  if raw.len == 0:
    failResource(LoadFailed, "Resource data is empty")
  ioFromMem(cast[pointer](unsafeAddr raw[0]), raw.len.csize_t)

proc loadSdlTexture(res: ResourceManager, spec: ResourceSpec): Texture =
  if res.renderer == nil:
    failResource(LoadFailed, "ResourceManager has no SDL_Renderer; " &
      "create it with ResourceManager.init(renderer)")
  result = sdl3_image.loadTexture(res.renderer, spec.path.cstring)
  if result == nil:
    failSDL("Load texture '" & spec.path & "'")

proc loadSdlTextureRaw(res: ResourceManager, spec: ResourceSpec, raw: string): Texture =
  if res.renderer == nil:
    failResource(LoadFailed, "ResourceManager has no SDL_Renderer; " &
      "create it with ResourceManager.init(renderer)")
  result = sdl3_image.loadTextureIO(res.renderer, memStream(raw), true)
  if result == nil:
    failSDL("Load texture '" & spec.path & "'")

proc loadSdlSurface(res: ResourceManager, spec: ResourceSpec): ptr Surface =
  result = sdl3_image.load(spec.path.cstring)
  if result == nil:
    failSDL("Load surface '" & spec.path & "'")

proc loadSdlSurfaceRaw(res: ResourceManager, spec: ResourceSpec, raw: string): ptr Surface =
  result = sdl3_image.loadIO(memStream(raw), true)
  if result == nil:
    failSDL("Load surface '" & spec.path & "'")

proc loadTtfFont(res: ResourceManager, spec: ResourceSpec): Font =
  res.ensureTtf()
  let ptSize = fontSizeFromSpec(res, spec)
  let handle = sdl3_ttf.openFont(spec.path.cstring, cfloat(ptSize))
  if handle == nil:
    failSDL("Open font '" & spec.path & "'")
  Font(handle: handle, ptSize: ptSize)

proc loadTtfFontRaw(res: ResourceManager, spec: ResourceSpec, raw: string): Font =
  res.ensureTtf()
  if raw.len == 0:
    failResource(LoadFailed, "Font data for '" & spec.path & "' is empty")
  let ptSize = fontSizeFromSpec(res, spec)
  let stream = ioFromConstMem(cast[pointer](unsafeAddr raw[0]), raw.len.csize_t)
  let handle = sdl3_ttf.openFontIO(stream, true, cfloat(ptSize))
  if handle == nil:
    failSDL("Open font '" & spec.path & "'")
  Font(handle: handle, ptSize: ptSize)

proc loadFileData(res: ResourceManager, spec: ResourceSpec): string =
  readFile(spec.path)

proc loadFileDataRaw(res: ResourceManager, spec: ResourceSpec, raw: string): string =
  raw

proc loadArtistTexture(res: ResourceManager, spec: ResourceSpec): Texture2D =
  if isAsepritePath(spec.path):
    # SDL_image can't read aseprite - loader composites a frame (frame= rides along)
    if res.artist == nil:
      failResource(LoadFailed, "ResourceManager has no Artist2D; " &
        "create it with ResourceManager.init(artist)")
    return res.artist.loadAsepriteTextureFromSpec(spec.path, spec.params)
  let filter = filterFromSpec(spec)
  if res.artist == nil:
    failResource(LoadFailed, "ResourceManager has no Artist2D; " &
      "create it with ResourceManager.init(artist)")
  res.artist.loadTexture(spec.path, filter)

proc loadArtistTextureRaw(res: ResourceManager, spec: ResourceSpec, raw: string): Texture2D =
  if isAsepritePath(spec.path):
    if res.artist == nil:
      failResource(LoadFailed, "ResourceManager has no Artist2D; " &
        "create it with ResourceManager.init(artist)")
    return res.artist.loadAsepriteTextureRawFromSpec(spec.path, spec.params, raw)
  let filter = filterFromSpec(spec)
  if res.artist == nil:
    failResource(LoadFailed, "ResourceManager has no Artist2D; " &
      "create it with ResourceManager.init(artist)")
  res.artist.loadTextureIO(memStream(raw), true, filter)

proc parseWidgetFontParams(params: string):
    tuple[fallbacks, icons: seq[string]] =
  if params.len == 0: return
  for part in params.split(';'):
    let trimmed = part.strip()
    if trimmed.len == 0: continue
    let eq = trimmed.find('=')
    if eq < 0:
      failResource(InvalidArgument, "Bad WidgetFont params '" & params &
        "'; expected fallback=<path>|icon=<path> pairs separated by ';'")
    let pname = trimmed[0 ..< eq].strip().toLowerAscii()
    let value = trimmed[eq + 1 .. ^1].strip()
    case pname
    of "fallback": result.fallbacks.add value
    of "icon": result.icons.add value
    else:
      failResource(InvalidArgument, "Unknown WidgetFont param '" & pname &
        "' in '" & params & "'; supported: fallback, icon")

proc readWidgetFontExtras(params: string):
    tuple[fallbacks, icons: seq[string]] =
  let parsed = params.parseWidgetFontParams()
  for path in parsed.fallbacks: result.fallbacks.add readFile(path)
  for path in parsed.icons: result.icons.add readFile(path)

proc loadArtistWidgetFont(res: ResourceManager, spec: ResourceSpec): WidgetFont =
  if res.artist == nil:
    failResource(LoadFailed, "ResourceManager has no Artist2D; " &
      "create it with ResourceManager.init(artist)")
  let extras = spec.params.readWidgetFontExtras()
  res.artist.loadWidgetFontData(readFile(spec.path), extras.fallbacks,
    extras.icons)

proc loadArtistWidgetFontRaw(res: ResourceManager, spec: ResourceSpec, raw: string): WidgetFont =
  if res.artist == nil:
    failResource(LoadFailed, "ResourceManager has no Artist2D; " &
      "create it with ResourceManager.init(artist)")
  ## worker only fetched primary face - extras read here on polling thread
  let extras = spec.params.readWidgetFontExtras()
  res.artist.loadWidgetFontData(raw, extras.fallbacks, extras.icons)

proc registerBuiltins(res: ResourceManager) =
  registerLoader[Texture](res, loadSdlTexture,
    proc(res: ResourceManager, state: Texture) =
      if state != nil: sdl3.destroyTexture(state),
    loadSdlTextureRaw)
  registerLoader[ptr Surface](res, loadSdlSurface,
    proc(res: ResourceManager, state: ptr Surface) =
      if state != nil: destroySurface(state),
    loadSdlSurfaceRaw)
  registerLoader[Font](res, loadTtfFont,
    proc(res: ResourceManager, state: Font) =
      if state != nil and state.handle != nil:
        sdl3_ttf.closeFont(state.handle)
        state.handle = nil,
    loadTtfFontRaw,
    validate = proc(state: Font): bool {.closure.} =
      state != nil and state.handle != nil)
  registerLoader[string](res, loadFileData,
    proc(res: ResourceManager, state: string) = discard,
    loadFileDataRaw)
  registerLoader[Texture2D](res, loadArtistTexture,
    proc(res: ResourceManager, state: Texture2D) =
      if state != nil and res.artist != nil: res.artist.destroyTexture(state),
    loadArtistTextureRaw)
  registerLoader[WidgetFont](res, loadArtistWidgetFont,
    proc(res: ResourceManager, state: WidgetFont) =
      if state != nil: state.close(),
    loadArtistWidgetFontRaw)

proc newResourceManager(renderer: Renderer, artist: Artist2D): ResourceManager =
  result = ResourceManager(renderer: renderer, artist: artist,
    loaders: initTable[string, AbstractLoader](),
    entries: initTable[string, AbstractResource](),
    pendingByKey: initTable[string, PendingJob](),
    pendingById: initTable[int64, PendingJob](),
    packs: initTable[string, ResourcePackLoad](),
    defaultFontSize: 16'f32)
  result.registerBuiltins()

proc init*(T: typedesc[ResourceManager], renderer: Renderer = nil): T =
  newResourceManager(renderer, nil)

proc init*(T: typedesc[ResourceManager], artist: Artist2D): T =
  newResourceManager(nil, artist)

proc artist2D*(res: ResourceManager): Artist2D =
  ## artist for Texture2D uploads outside loaders; nil if renderer-only
  if res.isNil: nil else: res.artist

proc sprite*(res: ResourceManager, key: string, region: bumpy.Rect): Sprite =
  get[Texture2D](res, key).sprite(region)

proc sprite*(res: ResourceManager, key: string): Sprite =
  let texture = get[Texture2D](res, key)
  texture.sprite(rect(vec2(0, 0), texture.size))

proc valid*(f: Font): bool =
  f != nil and f.handle != nil

proc height*(f: Font): int =
  if f.valid:
    return int(sdl3_ttf.getFontHeight(f.handle))
  0

proc ascent*(f: Font): int =
  if f.valid:
    return int(sdl3_ttf.getFontAscent(f.handle))
  0

proc descent*(f: Font): int =
  if f.valid:
    return int(sdl3_ttf.getFontDescent(f.handle))
  0

proc familyName*(f: Font): string =
  if not f.valid:
    return ""
  let name = sdl3_ttf.getFontFamilyName(f.handle)
  if name == nil: "" else: $name
