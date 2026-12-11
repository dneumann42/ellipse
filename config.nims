for dep in ["../plugnim/src", "../nifkit/src"]:
  let dir = thisDir() & "/" & dep
  if dirExists(dir):
    switch("path", dir)
# begin Nimble config (version 2)
when withDir(thisDir(), system.fileExists("nimble.paths")):
  include "nimble.paths"
# end Nimble config
