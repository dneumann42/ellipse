# Package

version       = "0.1.0"
author        = "dneumann42"
description   = "Ellipse playground: counter and typography, hotload-ready"
license       = "LGPL-3.0-or-later"
srcDir        = "."

requires "nim >= 2.4.4"

task run, "Run the playground in its own window":
  exec "nim c -r -d:release -o:bin/playground playground.nim"

task hotload, "Watch sources, rebuild the headless playground on save, keep the dumb client open":
  exec "mkdir -p bin && nim c --incremental:on -d:release -o:bin/streamClient ../../src/ellipse/streaming/dumbClient.nim && bin/streamClient --hotload . --main playground.nim --socket bin/.hotload.sock --size 1280x720@1"
