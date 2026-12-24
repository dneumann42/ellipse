import std/[monotimes, os, osproc, strtabs, strutils, tables, times]
when defined(linux):
  import posix
import ./protocol
import ./transport
import ../platform/fdwatch

type
  HotloadState* = enum
    Building, Running, Failed, Stopped

  HotloadSupervisor* = ref object
    projectDir*: string
    mainFile*: string
    socketPath*: string
    sizeSpec*: string
    serverDataDir*: string
    editorPreview*: bool
    initialBinary*: string ## prebuilt binary served instantly while the first real build runs
    reuseBinary*: bool ## serve initialBinary only; never invoke nim (test cache)
    binaryPath*: string
    nextBinaryPath*: string
    serverGeneration*: int
    state*: HotloadState
    output*: string
    lastBuildAt*: string
    building*: bool
    dirty*: bool
    dirtyAtTicks*: int64
    server*: osproc.Process
    inotifyFd*: cint
    watchedDirs: Table[cint, string]
    liveOutput*: string
    buildProc: osproc.Process
    buildFd: cint
    pendingOutput: string
    pendingExitCode: int
    buildDonePending*: bool
    rescanDirs: bool
    onBeforeRestart*: proc() {.closure.}
      ## called after a successful build, before the old server is
      ## stopped; hosts use it to ask the app to shut down gracefully
      ## (e.g. send a reload-stop editor command so unload hooks save
      ## state). the swap waits for the server to exit (2s, then kill).
    keepServerOnFailure*: bool
      ## when true, a failed build leaves the old server running
      ## instead of killing it (the client keeps showing the last
      ## good frame while the user fixes the build)
    restartWait: bool
    restartAtTicks: int64

proc cInotifyInit1(flags: cint): cint {.
  importc: "inotify_init1", header: "<sys/inotify.h>".}
proc cInotifyAddWatch(fd: cint; path: cstring; mask: uint32): cint {.
  importc: "inotify_add_watch", header: "<sys/inotify.h>".}
proc cRead(fd: cint; buf: pointer; count: csize_t): csize_t {.
  importc: "read", header: "<unistd.h>".}

const
  InNonblock = 0o4000.cint
  InCloexec = 0o2000000.cint
  InCloseWrite = 0x00000008'u32
  InMovedFrom = 0x00000040'u32
  InMovedTo = 0x00000080'u32
  InCreate = 0x00000100'u32
  InDelete = 0x00000200'u32
  InIsdir = 0x40000000'u32
  InQOverflow = 0x00004000'u32
  WatchMask = InCloseWrite or InMovedFrom or InMovedTo or InCreate or InDelete
  DebounceNs = 250_000_000'i64
  ExcludedDirs = ["bin", ".git", "nimcache", ".nimcache", ".owlcache"]

proc watchedName(name: string): bool =
  if name.len == 0 or name.startsWith("."): return false
  if name.endsWith("~") or name.endsWith(".swp") or name.endsWith(".swo"): return false
  if name == "4913": return false
  name.endsWith(".nim") or name.endsWith(".nims") or
    name.endsWith(".nimble") or name.endsWith(".cfg")

proc addWatch(s: HotloadSupervisor; dir: string) =
  let wd = cInotifyAddWatch(s.inotifyFd, dir.cstring, WatchMask)
  if wd >= 0:
    s.watchedDirs[wd] = dir

proc excludedPath(path: string): bool =
  for part in path.split('/'):
    if part in ExcludedDirs: return true
  false

proc addWatchesRecursive(s: HotloadSupervisor) =
  s.addWatch(s.projectDir)
  ## walkDirRec, not walkDir: walkDir yields depth-1 entries only,
  ## so src/<mod>/ sources (depth 2) were never watched and edits
  ## there never triggered a rebuild
  for path in walkDirRec(s.projectDir, {pcDir}):
    if excludedPath(relativePath(path, s.projectDir)): continue
    s.addWatch(path)

proc parseInotifyBuffer(s: HotloadSupervisor; data: seq[byte]) =
  var pos = 0
  proc readU32(at: int): uint32 =
    uint32(data[at]) or (uint32(data[at + 1]) shl 8) or
      (uint32(data[at + 2]) shl 16) or (uint32(data[at + 3]) shl 24)
  while pos + 16 <= data.len:
    let mask = readU32(pos + 4)
    let nameLen = int(readU32(pos + 12))
    let nameStart = pos + 16
    var name = ""
    if nameLen > 0 and nameStart + nameLen <= data.len:
      for i in 0 ..< nameLen:
        let b = data[nameStart + i]
        if b == 0: break
        name.add char(b)
    pos = nameStart + nameLen
    let isDirEvent = (mask and InIsdir) != 0
    if isDirEvent and (mask and (InCreate or InMovedTo)) != 0:
      s.rescanDirs = true
    if (mask and InQOverflow) != 0:
      s.dirty = true
      s.dirtyAtTicks = getMonoTime().ticks
    elif watchedName(name) or isDirEvent:
      s.dirty = true
      s.dirtyAtTicks = getMonoTime().ticks

proc drainInotify(s: HotloadSupervisor) =
  var buf = newSeq[byte](65536)
  while true:
    let n = cast[int](cRead(s.inotifyFd, addr buf[0], csize_t(buf.len)))
    if n <= 0: break
    var chunk: seq[byte]
    for i in 0 ..< n: chunk.add buf[i]
    parseInotifyBuffer(s, chunk)

proc finishBuild(s: HotloadSupervisor) =
  var buf = newSeq[byte](8192)
  while true:
    let n = cast[int](cRead(s.buildFd, addr buf[0], csize_t(buf.len)))
    if n <= 0: break
    for i in 0 ..< n:
      s.liveOutput.add char(buf[i])
  if s.buildFd >= 0:
    unwatchFd(s.buildFd)
    s.buildFd = -1
  s.pendingOutput = s.liveOutput
  try:
    s.pendingExitCode = s.buildProc.waitForExit()
  except CatchableError:
    s.pendingExitCode = -1
  try:
    s.buildProc.close()
  except CatchableError:
    discard
  s.buildProc = nil
  s.buildDonePending = true

proc drainBuildPipe(s: HotloadSupervisor) =
  var buf = newSeq[byte](8192)
  while true:
    let n = cast[int](cRead(s.buildFd, addr buf[0], csize_t(buf.len)))
    if n > 0:
      for i in 0 ..< n:
        s.liveOutput.add char(buf[i])
      continue
    if n == 0:
      finishBuild(s)
    break

proc startBuild(s: HotloadSupervisor) =
  if s.reuseBinary:
    return
  stderr.writeLine("hotload: building " & s.mainFile)
  s.liveOutput.setLen(0)
  # Incremental compilation keeps rebuilds on save fast: unchanged
  # modules are reused from the nimcache instead of recompiled.
  var args = @["c", "--incremental:on", "-o:" & s.nextBinaryPath]
  if s.editorPreview:
    args.add "-d:ellipseEditorPreview"
  args.add s.mainFile
  s.buildProc = startProcess("nim", args = args,
    workingDir = s.projectDir,
    options = {poStdErrToStdOut, poUsePath})
  s.buildFd = cint(s.buildProc.outputHandle())
  setNonBlocking(s.buildFd)
  let sup = s
  discard watchFd(s.buildFd, proc() = drainBuildPipe(sup))
  s.building = true
  s.state = HotloadState.Building

proc killProcess(p: osproc.Process) =
  ## TERM, short grace, KILL, longer grace. A child that catches
  ## SIGTERM but never acts on it (wedged main loop, dead display)
  ## must not outlive stop(): escalate and say so if even KILL fails.
  if p == nil: return
  try:
    if p.running():
      p.terminate()
      if p.waitForExit(500) < 0 and p.running():
        p.kill()
        if p.waitForExit(2000) < 0 and p.running():
          p.kill()
          discard p.waitForExit(1000)
      if p.running():
        stderr.writeLine("hotload: process " & $p.processID() &
          " still running after SIGKILL")
  except CatchableError:
    discard
  try:
    p.close()
  except CatchableError:
    discard

proc killServer(s: HotloadSupervisor) =
  if s.server == nil: return
  killProcess(s.server)
  s.server = nil

proc startServer(s: HotloadSupervisor) =
  var envPairs: seq[string] = @[]
  for key, value in envPairs():
    if key != "ELLIPSE_STREAM" and key != "ELLIPSE_STREAM_SIZE" and
        key != "ELLIPSE_HOTLOAD_PARENT_PID":
      envPairs.add(key & "=" & value)
  envPairs.add("ELLIPSE_STREAM=" & s.socketPath)
  when defined(linux):
    ## stream server arms PR_SET_PDEATHSIG against this pid (see
    ## applications.installParentDeathSignal): supervisor death, by
    ## any signal incl. SIGKILL, takes the server with it
    envPairs.add("ELLIPSE_HOTLOAD_PARENT_PID=" & $int(getpid()))
  if s.sizeSpec.len > 0:
    envPairs.add("ELLIPSE_STREAM_SIZE=" & s.sizeSpec)
  var envTable = newStringTable(modeCaseSensitive)
  for pair in envPairs:
    let eq = pair.find('=')
    if eq > 0:
      envTable[pair[0 ..< eq]] = pair[eq + 1 ..^ 1]
  if s.serverDataDir.len > 0:
    envTable["XDG_DATA_HOME"] = s.serverDataDir
  s.server = startProcess(s.binaryPath, workingDir = s.projectDir, env = envTable, options = {poParentStreams})
  inc s.serverGeneration

proc shortSocketPath(path: string): string =
  var h: uint32 = 5381
  for c in path:
    h = h * 33'u32 + uint32(ord(c))
  result = getTempDir() / ("eh-" & toHex(h, 8).toLowerAscii() & ".sock")

proc newHotloadSupervisor*(projectDir, mainFile, socketPath: string;
                           sizeSpec = ""): HotloadSupervisor =
  let wantedSocket = absolutePath(socketPath)
  result = HotloadSupervisor(
    projectDir: absolutePath(projectDir),
    mainFile: mainFile,
    socketPath: (if wantedSocket.len <= 90: wantedSocket
                  else: shortSocketPath(wantedSocket)),
    sizeSpec: sizeSpec,
    state: HotloadState.Building,
    inotifyFd: cInotifyInit1(InNonblock or InCloexec),
    buildFd: -1)
  if result.inotifyFd < 0:
    raise newException(StreamError, "hotload: inotify_init1 failed")
  let binName = extractFilename(mainFile).split('.')[0]
  result.binaryPath = result.projectDir / "bin" / binName
  result.nextBinaryPath = result.binaryPath & ".next"
  createDir(result.projectDir / "bin")
  result.addWatchesRecursive()
  let sup = result
  if not watchFd(result.inotifyFd, proc() = drainInotify(sup)):
    raise newException(StreamError, "hotload: fdwatch unavailable for inotify")

proc installInitialBinary(s: HotloadSupervisor) =
  let src = absolutePath(s.initialBinary)
  let dst = absolutePath(s.binaryPath)
  if src == dst:
    return
  createDir(dst.parentDir)
  if fileExists(dst):
    removeFile(dst)
  try:
    createHardLink(src, dst)
  except CatchableError:
    copyFile(src, dst)
  ## a copied/linked binary must be executable even when the
  ## source lost its exec bits (plain copyFile drops them)
  try:
    setFilePermissions(dst, getFilePermissions(dst) +
      {fpUserExec, fpGroupExec, fpOthersExec})
  except CatchableError:
    discard

proc start*(s: HotloadSupervisor) =
  if s.initialBinary.len > 0 and fileExists(s.initialBinary):
    s.installInitialBinary()
    s.startServer()
    s.state = HotloadState.Running
  s.startBuild()

proc serverRunning*(s: HotloadSupervisor): bool =
  if s.server == nil: return false
  try:
    result = s.server.running()
  except CatchableError:
    result = false

proc failed*(s: HotloadSupervisor): bool {.inline.} =
  s.state == HotloadState.Failed

func needsPoll*(s: HotloadSupervisor): bool =
  s.building or s.dirty or s.buildDonePending or s.restartWait

proc statusText*(s: HotloadSupervisor): string =
  case s.state
  of Building:
    if s.building:
      result = "Building…"
    else:
      result = "Rebuilding…"
  of Running:
    result = "Watching for changes"
    if s.lastBuildAt.len > 0:
      result &= " • last build ok " & s.lastBuildAt
  of Failed:
    result = "Build failed"
    if s.lastBuildAt.len > 0:
      result &= " at " & s.lastBuildAt
    result &= " — fix and save to retry"
  of Stopped:
    result = "Stopped"

proc pollTick*(s: HotloadSupervisor; nowTicks: int64) =
  if s.state == HotloadState.Stopped: return
  if s.buildProc != nil:
    var exited = false
    try:
      exited = not s.buildProc.running()
    except CatchableError:
      exited = false
    if exited:
      finishBuild(s)
  if s.rescanDirs:
    s.rescanDirs = false
    s.addWatchesRecursive()
  if s.restartWait:
    let exited = not s.serverRunning()
    if exited or nowTicks - s.restartAtTicks >= 2_000_000_000:
      if not exited:
        stderr.writeLine("hotload: graceful restart timed out, killing server")
      s.killServer()
      s.restartWait = false
      moveFile(s.nextBinaryPath, s.binaryPath)
      s.startServer()
      s.state = HotloadState.Running
      s.output.setLen(0)
      try:
        stderr.writeLine("hotload: server restarted pid=" & $s.server.processID())
      except CatchableError:
        stderr.writeLine("hotload: server restarted")
  if s.buildDonePending:
    s.buildDonePending = false
    s.building = false
    s.output = s.pendingOutput
    s.lastBuildAt = now().format("HH:mm:ss")
    if s.pendingExitCode == 0 and fileExists(s.nextBinaryPath):
      if s.onBeforeRestart != nil and s.serverRunning():
        s.restartWait = true
        s.restartAtTicks = nowTicks
        s.onBeforeRestart()
      else:
        s.killServer()
        moveFile(s.nextBinaryPath, s.binaryPath)
        s.startServer()
        s.state = HotloadState.Running
        s.output.setLen(0)
        try:
          stderr.writeLine("hotload: server restarted pid=" & $s.server.processID())
        except CatchableError:
          stderr.writeLine("hotload: server restarted")
    else:
      s.state = HotloadState.Failed
      stderr.writeLine("hotload: build failed (see client window for output)")
      block:
        let outLines = s.output.splitLines()
        let firstLine = max(0, outLines.len - 20)
        for i in firstLine ..< outLines.len:
          stderr.writeLine("hotload| " & outLines[i])
      if not s.keepServerOnFailure:
        s.killServer()
  if not s.building and not s.restartWait and s.dirty and
      nowTicks - s.dirtyAtTicks >= DebounceNs:
    s.dirty = false
    s.startBuild()

proc stop*(s: HotloadSupervisor) =
  if s == nil: return
  s.state = HotloadState.Stopped
  s.killServer()
  if s.inotifyFd >= 0:
    unwatchFd(s.inotifyFd)
    closeFd(s.inotifyFd)
    s.inotifyFd = -1
  if s.buildProc != nil:
    if s.buildFd >= 0:
      unwatchFd(s.buildFd)
      s.buildFd = -1
    killProcess(s.buildProc)
    s.buildProc = nil
