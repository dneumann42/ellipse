import std/os
import ellipse/applications

type
  LifecycleState = object
    value: int

var
  lifecyclePhase = ""
  lifecycleLogPath = ""
  lifecycleRestored = 0
  lifecycleReloadRan = false

proc appendLog(line: string) =
  let f = open(lifecycleLogPath, fmAppend)
  defer: f.close()
  f.writeLine(line)

plugin Lifecycle:
  proc load(appData: var ApplicationDataManager, config: ApplicationConfig) {.order: 10.} =
    discard registerSchema[LifecycleState](appData.schemas(), "lifecycle", 1)
    appendLog("load phase=" & lifecyclePhase)
    if lifecyclePhase == "loadFails":
      raise newSerializationError(SerializationErrorKind.InvalidName, "deliberate load failure")

  proc reload(appData: var ApplicationDataManager) =
    lifecycleReloadRan = true
    appendLog("reload-hook phase=" & lifecyclePhase)
    if appData.hasSection("lifecycle"):
      lifecycleRestored = appData.loadSection("lifecycle", LifecycleState).value
      appendLog("reload-restored=" & $lifecycleRestored)
    if lifecyclePhase == "reloadFails":
      raise newSerializationError(SerializationErrorKind.InvalidName, "deliberate reload failure")

  proc update(app: var Application) =
    case lifecyclePhase
    of "fresh":
      app.stop(ShutdownReload)
    of "restored":
      doAssert lifecycleReloadRan
      appendLog("restored-value=" & $lifecycleRestored)
      doAssert lifecycleRestored == 41
      app.stop()
    of "plain":
      doAssert not lifecycleReloadRan
      appendLog("plain-checked")
      app.stop()
    of "unloadFails":
      app.stop(ShutdownReload)
    else:
      discard

  proc unload(appData: var ApplicationDataManager) =
    appendLog("unload phase=" & lifecyclePhase)
    if lifecyclePhase == "unloadFails":
      raise newSerializationError(SerializationErrorKind.InvalidName, "deliberate unload failure")
    appData.saveSection("lifecycle", LifecycleState(value: 41))

when isMainModule:
  lifecyclePhase = if paramCount() >= 1: paramStr(1) else: "fresh"
  let appId = if paramCount() >= 2: paramStr(2) else: "ellipse-lifecycle-test"
  lifecycleLogPath = if paramCount() >= 3: paramStr(3) else: "lifecycle.log"
  if lifecyclePhase == "printpath":
    echo reloadRequestPath(appId)
    quit(0)
  if lifecyclePhase == "seedmarker":
    writeReloadRequest(appId)
    echo reloadRequestPath(appId)
    quit(0)
  startApplication(ApplicationConfig(applicationId: appId,
    title: "Lifecycle Test", size: vec2(640, 480)))
