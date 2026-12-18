## niftree: NIF-based, span-annotated syntax trees for editors.
##
## Library use: import niftree, call registerAllDrivers(), then parseSource()
## or driverForPath(path).parse(input). The `niftree` binary (this module as
## main) is the CLI front end.

import niftree/[tree, nifdecode, driver, grammar, simpledriver, queries,
  validate, subprocess, editor, render]
import niftree/drivers/[json, nifdriver, nimdriver]

export tree, nifdecode, driver, grammar, simpledriver, queries, validate,
  subprocess, editor, render

proc registerAllDrivers*() =
  ## Registers the bundled drivers: nif, json, nim.
  json.registerJsonDriver()
  nifdriver.registerNifDriver()
  nimdriver.registerNimDriver()

when isMainModule:
  import std/os
  import niftree/cli
  quit(runCli(commandLineParams()))