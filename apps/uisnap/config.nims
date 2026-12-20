# begin Nimble config (version 2)
when withDir(thisDir(), system.fileExists("nimble.paths")):
  include "nimble.paths"
# end Nimble config

let ellipseRoot = thisDir() & "/../ellipse"
let ellipseSource = ellipseRoot & "/src"
if dirExists(ellipseSource):
  when withDir(thisDir(), system.fileExists("../ellipse/nimble.paths")):
    include "../ellipse/nimble.paths"
  let localNifkit = ellipseRoot & "/../nifkit/src"
  if dirExists(localNifkit):
    switch("path", localNifkit)
  let localNiftree = ellipseRoot & "/../niftree/src"
  if dirExists(localNiftree):
    switch("path", localNiftree)
  else:
    switch("path", ellipseRoot & "/third_party/niftree/src")
  let localPlugnim = ellipseRoot & "/../plugnim/src"
  if dirExists(localPlugnim):
    switch("path", localPlugnim)
  # Add this last so Nim searches it ahead of dependency paths.
  switch("path", ellipseSource)

# In-repo project (apps/gallery inside the ellipse checkout): ellipse
# sources are at ../../src, and this project's own modules at ./src
# (the latter lets tests/testGallery.nim import gallery/views).
when dirExists(thisDir() & "/../../src/ellipse"):
  switch("path", thisDir() & "/../../src")
when dirExists(thisDir() & "/src"):
  switch("path", thisDir() & "/src")

# Use the compiler sources shipped with the selected Nim installation.
import std/os

let uisnapNimToolchainRoot = getCurrentCompilerExe().parentDir.parentDir
if dirExists(uisnapNimToolchainRoot / "compiler"):
  switch("path", uisnapNimToolchainRoot)
