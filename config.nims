# begin Nimble config (version 2)
when withDir(thisDir(), system.fileExists("nimble.paths")):
  include "nimble.paths"
# end Nimble config

when defined(linux):
  # Resolve SDL and its add-ons beside packaged executables and shared libraries.
  switch("passL", "-Wl,--disable-new-dtags,-rpath,'$ORIGIN'")

for dep in ["../nifkit/src", "../plugnim/src", "../niftree/src"]:
  let dir = thisDir() & "/" & dep
  if dirExists(dir):
    switch("path", dir)

when not dirExists(thisDir() & "/../niftree/src"):
  let vendored = thisDir() & "/third_party/niftree/src"
  if dirExists(vendored):
    switch("path", vendored)

# The Nim source bridge uses the active compiler's parser and AST.
import std/os

let nimToolchainRoot = getCurrentCompilerExe().parentDir.parentDir
if dirExists(nimToolchainRoot / "compiler"):
  switch("path", nimToolchainRoot)

when defined(windows):
  let zigcc = thisDir() & "/tools/windows/zigcc.sh"
  switch("gcc.exe", zigcc)
  switch("gcc.linkerexe", zigcc)
