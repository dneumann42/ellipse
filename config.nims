# begin Nimble config (version 2)
when withDir(thisDir(), system.fileExists("nimble.paths")):
  include "nimble.paths"
# end Nimble config

for dep in ["../nifkit/src", "../niftree/src"]:
  let dir = thisDir() & "/" & dep
  if dirExists(dir):
    switch("path", dir)
