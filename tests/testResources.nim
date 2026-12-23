import std/[os, strutils, unittest]
import sdl3
import ellipse/resources

type
  Fake = ref object
    label: string
    id: int
  Other = ref object
    label: string
  Unregistered = ref object
var
  loadCount = 0
  unloadCount = 0
  otherUnloadCount = 0
  destroyedLabels: seq[string]

proc registerFake(res: ResourceManager) =
  registerLoader[Fake](res,
    proc(res: ResourceManager, spec: ResourceSpec): Fake {.closure.} =
      inc loadCount
      if spec.path == "bad":
        raise newException(ValueError, "boom")
      if spec.path == "invalid":
        return cast[Fake](nil)
      Fake(label: spec.path, id: loadCount),
    proc(res: ResourceManager, state: Fake) {.closure.} =
      inc unloadCount
      if state != nil:
        destroyedLabels.add(state.label)
        if state.label == "explode":
          raise newException(ValueError, "unload boom"),
    validate = proc(state: Fake): bool {.closure.} = state != nil)

proc freshManager(): ResourceManager =
  result = ResourceManager.init()
  result.registerFake()
  registerLoader[Other](result,
    proc(res: ResourceManager, path: string): Other {.closure.} =
      Other(label: path),
    proc(res: ResourceManager, state: Other) {.closure.} =
      inc otherUnloadCount)

template checkFails(expectedKind: ResourceErrorKind, body: untyped): ref ResourceError =
  var err: ref ResourceError
  try:
    body
    check false
  except ResourceError as e:
    err = e
    check e.kindOf == expectedKind
  err
let tmpDir = getTempDir() / "ellipse-resources-test"
createDir(tmpDir)

proc tmpFile(name, contents: string): string =
  result = tmpDir / name
  writeFile(result, contents)

proc resetCounts() =
  loadCount = 0
  unloadCount = 0
  otherUnloadCount = 0
  destroyedLabels.setLen(0)
let fontPath = currentSourcePath().parentDir.parentDir /
  "assets/fonts/inter/Inter-Regular.ttf"
suite "sync load, get, refcounting":
  setup:
    resetCounts()
  test "load caches by key, retains, and destroys at zero":
    var res = freshManager()
    let a = res.load(Fake, "a", "path-a")
    check a.label == "path-a"
    let b = res.load(Fake, "a", "path-a")
    check cast[pointer](a) == cast[pointer](b)
    check loadCount == 1
    check res.refCount("a") == 2
    check res.get(Fake, "a").label == "path-a"
    var got: Fake
    check res.tryGet("a", got) and got.label == "path-a"
    check not res.release("a")
    check res.has("a")
    check res.release("a")
    check unloadCount == 1
    check not res.has("a")
    discard checkFails(NotFound):
      discard res.get(Fake, "a")
    discard res.close()
  test "key clashes are typed errors, not silent reloads":
    var res = freshManager()
    discard res.load(Fake, "a", "path-a")
    discard checkFails(Duplicate):
      discard res.load(Fake, "a", "other-path")
    discard checkFails(TypeMismatch):
      discard res.load(Other, "a", "path-a")
    discard checkFails(TypeMismatch):
      discard res.get(Other, "a")
    discard checkFails(InvalidArgument):
      discard res.load(Fake, "", "path-a")
    check loadCount == 1
    discard res.close()
  test "missing loader, retain/release of unknown keys":
    var res = freshManager()
    discard checkFails(NoLoader):
      discard res.load(Unregistered, "u", "path")
    discard checkFails(NotFound):
      discard res.retain("nope")
    discard checkFails(NotFound):
      discard res.release("nope")
    check res.refCount("nope") == 0
    check res.load(Fake, "ok", "path").label == "path"
    discard res.close()
  test "loader exceptions are wrapped with context and do not poison":
    var res = freshManager()
    let err = checkFails(LoadFailed):
      discard res.load(Fake, "bad", "bad")
    check err.resourceKey == "bad"
    check err.path == "bad"
    check err.typeName == "Fake"
    check "boom" in err.cause
    check "bad" in formatResourceError(err)
    check not res.has("bad")
    check res.load(Fake, "good", "path").label == "path"
    discard res.close()
  test "invalid (nil) loader results are rejected and cleaned up":
    var res = freshManager()
    discard checkFails(LoadFailed):
      discard res.load(Fake, "inv", "invalid")
    check unloadCount == 1
    check not res.has("inv")
    discard res.close()
  test "unload forces destruction; destructor failure still removes":
    var res = freshManager()
    discard res.load(Fake, "x", "explode")
    discard res.load(Fake, "x", "explode")
    check res.refCount("x") == 2
    discard checkFails(UnloadFailed):
      discard res.unload("x")
    check not res.has("x")
    check unloadCount == 1
    check not res.unload("x")
    discard res.close()
  test "re-registering a loader keeps old entries unloadable":
    var res = freshManager()
    discard res.load(Fake, "a", "path-a")
    var newUnloads = 0
    registerLoader[Fake](res,
      proc(res: ResourceManager, spec: ResourceSpec): Fake {.closure.} =
        Fake(label: "new"),
      proc(res: ResourceManager, state: Fake) {.closure.} =
        inc newUnloads)
    discard res.unload("a")
    check unloadCount == 1
    check newUnloads == 0
    discard res.close()
suite "built-in loaders":
  setup:
    resetCounts()
  test "string data loads binary content verbatim":
    var res = freshManager()
    let path = tmpFile("data.bin", "a\0b\0c")
    check res.load(string, "d", path) == "a\0b\0c"
    discard res.close()
  test "missing files fail as LoadFailed with the I/O cause":
    var res = freshManager()
    let err = checkFails(LoadFailed):
      discard res.load(string, "d", tmpDir / "does-not-exist.txt")
    check err.cause.len > 0
    check not res.has("d")
    discard res.close()
  test "backend guards and font param validation":
    var res = freshManager()
    discard checkFails(LoadFailed):
      discard res.load(Texture, "t", "x.png")
    discard checkFails(LoadFailed):
      discard res.load(Texture2D, "t", "x.png")
    discard checkFails(LoadFailed):
      discard res.load(Texture2D, "t", "x.png", "filter=nearest")
    discard checkFails(InvalidArgument):
      discard load[Texture2D](res, "t", "x.png", "filter=bogus")
    discard checkFails(InvalidArgument):
      discard load[Texture2D](res, "t", "x.png", "filter=nearest;extra=1")
    discard checkFails(LoadFailed):
      discard res.load(WidgetFont, "t", "x.ttf")
    discard checkFails(InvalidArgument):
      discard load[Font](res, "f", fontPath, "size=abc")
    discard checkFails(InvalidArgument):
      discard load[Font](res, "f", fontPath, "size=-1")
    discard checkFails(InvalidArgument):
      discard load[Font](res, "f", fontPath, "bogus=1")
    discard res.close()
  test "a real TTF font loads, is retrieved, and unloads":
    check fileExists(fontPath)
    if fileExists(fontPath):
      var res = freshManager()
      let font = res.load(Font, "ui", fontPath, "size=16")
      check font.valid
      check font.ptSize == 16'f32
      check cast[pointer](font.handle) != nil
      check font.familyName.len > 0
      check font.height > 0
      check cast[pointer](res.get(Font, "ui")) == cast[pointer](font)
      check res.unload("ui")
      check not res.has("ui")
      discard res.close()
suite "packs (synchronous)":
  setup:
    resetCounts()
  test "atomic pack loads as a bundle and unloads as a bundle":
    var res = freshManager()
    let dataPath = tmpFile("pack-data.txt", "payload")
    var pack = resourcePack("level1")
    pack.add(Fake, "a", "path-a")
    pack.addData("data", dataPath)
    pack.add(Fake, "b", "path-b")
    let result = res.loadPack(pack)
    check result.ok
    check result.loaded.len == 3
    check res.has("a") and res.has("data") and res.has("b")
    check res.get(string, "data") == "payload"
    check res.unloadPack("level1").len == 0
    check not res.has("a") and not res.has("b")
    check res.packState("level1") == NotLoaded
    check res.unloadPack("level1").len == 0
    discard res.close()
  test "atomic pack attempts everything, collects failures, rolls back":
    var res = freshManager()
    var pack = resourcePack("broken")
    pack.add(Fake, "good", "path-good")
    pack.add(Fake, "bad", "bad")
    pack.addData("missing", tmpDir / "nope.txt")
    pack.add(Fake, "good2", "path-good2")
    let err = checkFails(PackFailed):
      discard res.loadPack(pack)
    check err.hasPackResult
    check err.packResult.failures.len == 2
    check err.packResult.rolledBack
    check err.packResult.loaded.len == 0
    check res.packState("broken") == Failed
    check not res.has("good") and not res.has("good2")
    check "path-good2" in destroyedLabels
    check "path-good" in destroyedLabels
    check res.load(Fake, "after", "path").label == "path"
    check res.unloadPack("broken").len == 0
    discard res.close()
  test "rollback only releases the pack reference, not user references":
    var res = freshManager()
    discard res.load(Fake, "shared", "path-shared")
    var pack = resourcePack("p")
    pack.add(Fake, "shared", "path-shared")
    pack.add(Fake, "bad", "bad")
    discard checkFails(PackFailed):
      discard res.loadPack(pack)
    check res.has("shared")
    check res.refCount("shared") == 1
    check unloadCount == 0
    discard res.close()
  test "best-effort pack keeps successes and reports failures":
    var res = freshManager()
    var pack = resourcePack("partial")
    pack.add(Fake, "good", "path-good")
    pack.add(Fake, "bad", "bad")
    let result = res.loadPack(pack, BestEffort)
    check not result.ok
    check result.loaded == @["good"]
    check result.failures.len == 1
    check res.has("good")
    check res.packState("partial") == Ready
    discard res.unloadPack("partial")
    check not res.has("good")
    discard res.close()
  test "pack declaration and double-load guards":
    var res = freshManager()
    discard checkFails(InvalidArgument):
      discard resourcePack("")
    var pack = resourcePack("p")
    pack.add(Fake, "a", "path-a")
    discard checkFails(Duplicate):
      pack.add(Fake, "a", "path-other")
    discard res.loadPack(pack)
    discard checkFails(Duplicate):
      discard res.loadPack(pack)
    discard res.unloadPack("p")
    discard res.loadPack(pack)
    discard res.close()
  test "unloadPack collects destructor failures and continues":
    var res = freshManager()
    var pack = resourcePack("p")
    pack.add(Fake, "boom", "explode")
    pack.add(Fake, "good", "path-good")
    discard res.loadPack(pack)
    let failures = res.unloadPack("p")
    check failures.len == 1
    check failures[0].error.kindOf == UnloadFailed
    check not res.has("boom") and not res.has("good")
    discard res.close()
suite "async loads":
  setup:
    resetCounts()
  test "async string load with binary content":
    var res = freshManager()
    let path = tmpFile("async.bin", "x\0y")
    let h = res.loadAsync(string, "d", path)
    check res.isLoading("d")
    check res.wait(h, 5000)
    check h.ready
    check h.get == "x\0y"
    check res.get(string, "d") == "x\0y"
    check res.refCount("d") == 1
    discard res.close()
  test "async failure is captured in the handle, poll does not raise":
    var res = freshManager()
    let h = res.loadAsync(string, "d", tmpDir / "missing-async.txt")
    check not res.wait(h, 5000)
    check h.failed
    check h.failure.kindOf == LoadFailed
    check h.failure.resourceKey == "d"
    discard checkFails(LoadFailed):
      discard h.get
    check not res.has("d")
    let path = tmpFile("after.txt", "ok")
    check res.load(string, "d2", path) == "ok"
    discard res.close()
  test "deferred (no raw stage) loaders finalise through poll":
    var res = freshManager()
    let good = res.loadAsync(Fake, "f", "path-f")
    check res.wait(good, 5000)
    check good.get.label == "path-f"
    let bad = res.loadAsync(Fake, "b", "bad")
    check not res.wait(bad, 5000)
    check bad.failed
    check "boom" in bad.failure.cause
    discard res.close()
  test "duplicate async requests join the same load":
    var res = freshManager()
    let path = tmpFile("dup.txt", "data")
    let h1 = res.loadAsync(string, "d", path)
    let h2 = res.loadAsync(string, "d", path)
    check h1.id == h2.id
    check cast[pointer](h1) == cast[pointer](h2)
    check res.wait(h1, 5000)
    check h2.get == "data"
    discard res.close()
  test "cancel settles the handle and discards the late result":
    var res = freshManager()
    let path = tmpFile("cancel.txt", "data")
    let h = res.loadAsync(string, "d", path)
    check res.cancel(h)
    check h.state == Cancelled
    discard checkFails(Cancelled):
      discard h.get
    for _ in 1 .. 20:
      discard res.poll()
    check not res.has("d")
    check res.load(string, "d", path) == "data"
    discard res.close()
  test "unload of a pending key cancels it":
    var res = freshManager()
    let path = tmpFile("pending.txt", "data")
    let h = res.loadAsync(string, "d", path)
    check not res.unload("d")
    check not res.isLoading("d")
    check h.state == Cancelled
    for _ in 1 .. 20:
      discard res.poll()
    check not res.has("d")
    discard res.close()
  test "pending loads block sync get/load with LoadPending":
    var res = freshManager()
    let path = tmpFile("pend.txt", "data")
    let h = res.loadAsync(string, "d", path)
    discard checkFails(LoadPending):
      discard res.get(string, "d")
    discard checkFails(LoadPending):
      discard res.load(string, "d", path)
    discard checkFails(LoadPending):
      discard h.get
    check res.wait(h, 5000)
    check res.get(string, "d") == "data"
    discard res.close()
  test "success and failure callbacks fire exactly once from poll":
    var res = freshManager()
    var okCount = 0
    var failCount = 0
    var failKind: ResourceErrorKind
    let path = tmpFile("cb.txt", "data")
    let onOk = proc(res: ResourceManager, value: string) {.closure.} =
      inc okCount
      check value == "data"
    let onFail = proc(res: ResourceManager, key: string, error: ref ResourceError) {.closure.} =
      inc failCount
      failKind = error.kindOf
    let h = res.loadAsync(string, "d", path, onSuccess = onOk, onFailure = onFail)
    check res.wait(h, 5000)
    check okCount == 1 and failCount == 0
    let h2 = res.loadAsync(string, "d2", tmpDir / "missing-cb.txt", "",
      onSuccess = onOk, onFailure = onFail)
    check not res.wait(h2, 5000)
    check okCount == 1 and failCount == 1
    check failKind == LoadFailed
    discard res.close()
  test "poll(maxFinalize) bounds work per call":
    var res = freshManager()
    var handles: seq[AsyncResource[string]] = @[]
    for i in 0 .. 2:
      handles.add(res.loadAsync(string, "d" & $i, tmpFile("budget" & $i & ".txt", "v")))
    var readyCount = 0
    var guard = 0
    while readyCount == 0 and guard < 5000:
      discard res.poll(1)
      readyCount = 0
      for h in handles:
        if h.ready: inc readyCount
      inc guard
      if readyCount == 0: sleep(1)
    check readyCount == 1
    for h in handles:
      discard res.wait(h, 5000)
    check res.pendingCount == 0
    discard res.close()
  test "a real font loads asynchronously":
    check fileExists(fontPath)
    if fileExists(fontPath):
      var res = freshManager()
      let h = res.loadAsync(Font, "ui", fontPath, "size=20")
      check res.wait(h, 5000)
      check h.get.valid and h.get.ptSize == 20'f32
      discard res.close()
suite "async packs":
  setup:
    resetCounts()
  test "atomic async pack succeeds as a bundle":
    var res = freshManager()
    var pack = resourcePack("level")
    pack.addData("a", tmpFile("ap1.txt", "one"))
    pack.add(Fake, "b", "path-b")
    let h = res.loadPackAsync(pack)
    check h.state == Loading
    check res.wait(h, 5000)
    check h.state == Ready
    check h.result.loaded.len == 2
    check res.has("a") and res.has("b")
    discard res.unloadPack("level")
    check not res.has("a")
    discard res.close()
  test "atomic async pack rolls back on failure":
    var res = freshManager()
    var pack = resourcePack("level")
    pack.addData("good", tmpFile("ap2.txt", "one"))
    pack.addData("missing", tmpDir / "missing-pack.txt")
    let h = res.loadPackAsync(pack)
    check not res.wait(h, 5000)
    check h.state == Failed
    check h.result.rolledBack
    check h.result.failures.len == 1
    check not res.has("good")
    discard res.close()
  test "best-effort async pack keeps successes":
    var res = freshManager()
    var pack = resourcePack("level")
    pack.addData("good", tmpFile("ap3.txt", "one"))
    pack.addData("missing", tmpDir / "missing-pack2.txt")
    let h = res.loadPackAsync(pack, BestEffort)
    check res.wait(h, 5000)
    check h.state == Ready
    check not h.result.ok
    check res.has("good")
    discard res.close()
  test "cancelling an async pack rolls back and discards late results":
    var res = freshManager()
    var pack = resourcePack("level")
    pack.addData("a", tmpFile("ap4.txt", "one"))
    pack.addData("b", tmpFile("ap5.txt", "two"))
    let h = res.loadPackAsync(pack)
    check res.cancelPack("level")
    check h.state == Cancelled
    check h.result.cancelled
    for _ in 1 .. 20:
      discard res.poll()
    check not res.has("a") and not res.has("b")
    check res.unloadPack("level").len == 0
    discard res.close()
suite "close":
  setup:
    resetCounts()
  test "close destroys in any order, collects failures, is idempotent":
    var res = freshManager()
    discard res.load(Fake, "boom", "explode")
    discard res.load(Fake, "good", "path-good")
    let pending = res.loadAsync(string, "p", tmpFile("close.txt", "v"))
    let failures = res.close()
    check failures.len == 1
    check failures[0].error.kindOf == UnloadFailed
    check not res.has("good") and not res.has("boom")
    check pending.state == Cancelled
    check res.close().len == 0
    discard checkFails(Closed):
      discard res.load(Fake, "x", "path")
    check not res.unload("good")
