for dep in ["../plugnim/src", "../nifkit/src"]:
  let dir = thisDir() & "/" & dep
  if dirExists(dir):
    switch("path", dir)
