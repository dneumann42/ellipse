import std/[monotimes, os, osproc, strutils, unittest]
when defined(linux):
  import posix
import ellipse/platform/fdwatch
import ellipse/streaming/hotload
import ellipse/streaming/transport

const FixtureDir = currentSourcePath().parentDir / "hotloadFixtureProject"
const MainPath = FixtureDir / "main.nim"
const BrokenSource = """
import ellipse/applications
import ellipse/streaming/serverPlugin

plugin HotloadFixture:
  proc buildUi(ui: var WidgetUi, root: var WidgetNode) =
    root = ui.build:
      Label( "broken", size = 24, height = 34)

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "hotload-fixture", title: "Hotload Fixture", size: vec2(640, 480)))
"""

proc pumpUntil(sup: HotloadSupervisor; want: proc(s: HotloadSupervisor): bool;
               timeoutSec: float): bool =
  let deadline = getMonoTime().ticks + int64(timeoutSec * 1e9)
  while getMonoTime().ticks < deadline:
    runReadyFds()
    sup.pollTick(getMonoTime().ticks)
    if want(sup):
      return true
    sleep(10)
  result = want(sup)

# Parent-death rig: this test binary re-invoked as a bare supervisor
# process. Builds/starts the fixture server, writes its pid to
# argv[3], then idles until the parent test SIGKILLs it. The server
# must die via PR_SET_PDEATHSIG, not outlive its host as an orphan.
if paramCount() >= 3 and paramStr(1) == "--hotload-parent-rig":
  let rigSup = newHotloadSupervisor(paramStr(2), "main.nim",
    paramStr(2) / "bin" / ".hotload-parentdeath.sock", "640x480@1")
  rigSup.start()
  let rigDeadline = getMonoTime().ticks + 300_000_000_000'i64
  while getMonoTime().ticks < rigDeadline and not rigSup.serverRunning():
    runReadyFds()
    rigSup.pollTick(getMonoTime().ticks)
    sleep(50)
  doAssert rigSup.serverRunning(), "rig server never started"
  writeFile(paramStr(3), $rigSup.server.processID())
  while true:
    sleep(1000)

suite "stream hotload supervisor":
  test "inotify rebuilds, reports compile errors, and recovers":
    var original = readFile(MainPath)
    if "hotload fixture v1" notin original or "ui/widgets" notin original:
      original = "import ellipse/applications\nimport ellipse/streaming/serverPlugin\nimport ellipse/ui/widgets\n\nplugin HotloadFixture:\n  proc buildUi(ui: var WidgetUi, root: var WidgetNode) =\n    root = ui.build:\n      Label( \"hotload fixture v1\", size = 24, height = 34)\n\nwhen isMainModule:\n  startApplication(ApplicationConfig(\n    applicationId: \"hotload-fixture\", title: \"Hotload Fixture\", size: vec2(640, 480)))\n"
      writeFile(MainPath, original)
    defer:
      writeFile(MainPath, original)
    let socketPath = FixtureDir / "bin" / ".hotload-test.sock"
    let sup = newHotloadSupervisor(FixtureDir, "main.nim", socketPath, "640x480@1")
    defer: sup.stop()
    sup.start()
    var sawLiveOutput = false
    let liveDeadline = getMonoTime().ticks + 180_000_000_000'i64
    while getMonoTime().ticks < liveDeadline and sup.state != HotloadState.Running:
      runReadyFds()
      sup.pollTick(getMonoTime().ticks)
      if sup.building and sup.liveOutput.len > 0:
        sawLiveOutput = true
      sleep(10)
    doAssert sawLiveOutput, "no compiler output streamed while building"
    doAssert sup.state == HotloadState.Running, "initial build never reached HotloadState.Running: " & sup.output
    doAssert sup.serverRunning()
    let sockDeadline = getMonoTime().ticks + 15_000_000_000'i64
    while getMonoTime().ticks < sockDeadline:
      if socketExists(sup.socketPath): break
      runReadyFds()
      sup.pollTick(getMonoTime().ticks)
      sleep(10)
    doAssert socketExists(sup.socketPath), sup.socketPath
    let firstPid = sup.server.processID()

    writeFile(MainPath, original.replace("fixture v1", "fixture v2"))
    doAssert pumpUntil(sup, proc(s: HotloadSupervisor): bool =
      s.state == HotloadState.Running and s.serverRunning() and
        s.server.processID() != firstPid, 180), "edit did not restart the server"
    let secondPid = sup.server.processID()

    writeFile(MainPath, BrokenSource)
    doAssert pumpUntil(sup, proc(s: HotloadSupervisor): bool =
      s.state == HotloadState.Failed, 180), "broken build never reached HotloadState.Failed"
    doAssert "Error" in sup.output
    doAssert not sup.serverRunning()

    writeFile(MainPath, original.replace("fixture v1", "fixture v3"))
    doAssert pumpUntil(sup, proc(s: HotloadSupervisor): bool =
      s.state == HotloadState.Running and s.serverRunning() and
        s.server.processID() != secondPid, 180), "fix did not restart the server"
    doAssert sup.output.len == 0

  test "SIGTERM stops a stream server through the app loop":
    when defined(linux):
      let socketPath = FixtureDir / "bin" / ".hotload-sigterm.sock"
      let sup = newHotloadSupervisor(FixtureDir, "main.nim", socketPath, "640x480@1")
      defer: sup.stop()
      sup.start()
      doAssert pumpUntil(sup, proc(s: HotloadSupervisor): bool =
        s.state == HotloadState.Running and s.serverRunning(), 180),
        "server never started"
      doAssert kill(Pid(sup.server.processID()), SIGTERM) == 0
      doAssert pumpUntil(sup, proc(s: HotloadSupervisor): bool =
        not s.serverRunning(), 15), "server ignored SIGTERM"

  test "stream server dies when its supervisor is SIGKILLed":
    when defined(linux):
      let pidFile = getTempDir() / "ellipse-hotload-parentdeath.pid"
      removeFile(pidFile)
      var serverPid = 0
      let rig = startProcess(getAppFilename(),
        args = ["--hotload-parent-rig", FixtureDir, pidFile],
        options = {poParentStreams})
      defer:
        try:
          if rig.running():
            rig.kill()
            discard rig.waitForExit(5000)
          rig.close()
        except CatchableError:
          discard
        if serverPid > 0 and dirExists("/proc/" & $serverPid):
          discard kill(Pid(serverPid), SIGKILL)
      let deadline = getMonoTime().ticks + 180_000_000_000'i64
      while getMonoTime().ticks < deadline and not fileExists(pidFile):
        sleep(50)
      doAssert fileExists(pidFile), "rig never started a server"
      serverPid = parseInt(readFile(pidFile).strip)
      doAssert dirExists("/proc/" & $serverPid), "server not running"
      doAssert ("PPid:\t" & $rig.processID()) in
        readFile("/proc/" & $serverPid & "/status"), "server not rig's child"
      rig.kill()
      discard rig.waitForExit(5000)
      let deathDeadline = getMonoTime().ticks + 15_000_000_000'i64
      while getMonoTime().ticks < deathDeadline and
          dirExists("/proc/" & $serverPid):
        sleep(50)
      doAssert not dirExists("/proc/" & $serverPid),
        "stream server orphaned after supervisor SIGKILL"
