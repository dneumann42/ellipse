import std/[monotimes, os, osproc, strutils, unittest]
import ellipse/platform/fdwatch
import ellipse/streaming/hotload
import ellipse/streaming/transport

const fixtureDir = currentSourcePath().parentDir / "hotloadFixtureProject"
const mainPath = fixtureDir / "main.nim"
const brokenSource = """
import ellipse/applications
import ellipse/streaming/serverPlugin

plugin HotloadFixture:
  proc draw(ui: var WidgetUi, root: var WidgetNode) =
    root = currentUi().gui.build:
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

suite "stream hotload supervisor":
  test "inotify rebuilds, reports compile errors, and recovers":
    var original = readFile(mainPath)
    if "hotload fixture v1" notin original or "ui/widgets" notin original:
      original = "import ellipse/applications\nimport ellipse/streaming/serverPlugin\nimport ellipse/ui/widgets\n\nplugin HotloadFixture:\n  proc draw(ui: var WidgetUi, root: var WidgetNode) =\n    root = currentUi().gui.build:\n      Label( \"hotload fixture v1\", size = 24, height = 34)\n\nwhen isMainModule:\n  startApplication(ApplicationConfig(\n    applicationId: \"hotload-fixture\", title: \"Hotload Fixture\", size: vec2(640, 480)))\n"
      writeFile(mainPath, original)
    defer:
      writeFile(mainPath, original)
    let socketPath = fixtureDir / "bin" / ".hotload-test.sock"
    let sup = newHotloadSupervisor(fixtureDir, "main.nim", socketPath, "640x480@1")
    defer: sup.stop()
    sup.start()
    var sawLiveOutput = false
    let liveDeadline = getMonoTime().ticks + 180_000_000_000'i64
    while getMonoTime().ticks < liveDeadline and sup.state != hsRunning:
      runReadyFds()
      sup.pollTick(getMonoTime().ticks)
      if sup.building and sup.liveOutput.len > 0:
        sawLiveOutput = true
      sleep(10)
    doAssert sawLiveOutput, "no compiler output streamed while building"
    doAssert sup.state == hsRunning, "initial build never reached hsRunning: " & sup.output
    doAssert sup.serverRunning()
    let sockDeadline = getMonoTime().ticks + 15_000_000_000'i64
    while getMonoTime().ticks < sockDeadline:
      if socketExists(sup.socketPath): break
      runReadyFds()
      sup.pollTick(getMonoTime().ticks)
      sleep(10)
    doAssert socketExists(sup.socketPath), sup.socketPath
    let firstPid = sup.server.processID()

    writeFile(mainPath, original.replace("fixture v1", "fixture v2"))
    doAssert pumpUntil(sup, proc(s: HotloadSupervisor): bool =
      s.state == hsRunning and s.serverRunning() and
        s.server.processID() != firstPid, 180), "edit did not restart the server"
    let secondPid = sup.server.processID()

    writeFile(mainPath, brokenSource)
    doAssert pumpUntil(sup, proc(s: HotloadSupervisor): bool =
      s.state == hsFailed, 180), "broken build never reached hsFailed"
    doAssert "Error" in sup.output
    doAssert not sup.serverRunning()

    writeFile(mainPath, original.replace("fixture v1", "fixture v3"))
    doAssert pumpUntil(sup, proc(s: HotloadSupervisor): bool =
      s.state == hsRunning and s.serverRunning() and
        s.server.processID() != secondPid, 180), "fix did not restart the server"
    doAssert sup.output.len == 0
