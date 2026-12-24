## Build bin/uisnap-default-preview: the prebuilt scratch app the
## canvas connects to instantly while a real project builds in the
## background (see HotloadSupervisor.initialBinary). Skips the nim
## compile when the binary is newer than every ellipse UI source.
import std/[os, osproc, strutils, times]
import uisnap/model/project
import ellipse/streaming/protocol

let appDir = currentSourcePath.parentDir.parentDir
let outBin = if paramCount() >= 1: absolutePath(paramStr(1))
             else: appDir / "bin" / "uisnap-default-preview"
let ellipseRoot = appDir / ".." / ".."

proc newestSource(t: var Time; path: string) =
  if fileExists(path):
    t = max(t, getLastModificationTime(path))

when isMainModule:
  var newest = getLastModificationTime(currentSourcePath)
  newest.newestSource(appDir / "src" / "uisnap" / "model" / "project.nim")
  for dir in [ellipseRoot / "src" / "ellipse" / "ui",
              ellipseRoot / "src" / "ellipse" / "streaming",
              ellipseRoot / "src" / "ellipse" / "uisnap"]:
    for path in walkDirRec(dir):
      if path.endsWith(".nim"):
        newest.newestSource(path)
  newest.newestSource(ellipseRoot / "src" / "ellipse" / "applications.nim")
  if fileExists(outBin) and getLastModificationTime(outBin) >= newest and
      hasCurrentStreamVersion(outBin):
    echo "default-preview: fresh, skipping build: ", outBin
    quit(0)
  let root = appDir / "bin" / "default-preview-src"
  let buildDir = absolutePath(appDir / "bin")
  let record = uisnapRecord("scratch")
  if dirExists(root):
    removeDir(root)
  writeUisnapLayout(root, record, uisnapSources(record), buildDir)
  createDir(outBin.parentDir)
  # Publish the version only for an executable that built successfully.
  let stamp = streamVersionStamp(outBin)
  if fileExists(stamp): removeFile(stamp)
  let buildProc = startProcess("nim", args = ["c", "--incremental:on",
    "-d:release", "-d:ellipseEditorPreview", "-o:" & outBin, record.entry],
    workingDir = root, options = {poParentStreams, poUsePath})
  let code = buildProc.waitForExit()
  buildProc.close()
  if code != 0:
    stderr.writeLine("default-preview: build failed, exit ", code)
    quit(1)
  writeFile(stamp, $ProtocolVersion)
  echo "default-preview: built ", outBin
