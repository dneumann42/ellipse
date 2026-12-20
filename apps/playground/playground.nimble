# Package

version       = "0.1.0"
author        = "dneumann42"
description   = "Ellipse playground: counter, typography and widgets, hotload-ready"
license       = "LGPL-3.0-or-later"
srcDir        = "src"
binDir        = "bin"
bin           = @["playground"]

# Dependencies

requires "nim >= 2.4.4"
# ellipse is wired in by config.nims from the sibling ../ellipse
# checkout; there is no published ellipse release to require yet.

task run, "Build and run playground":
  exec "nim c -d:release -o:bin/ellipse-overlay ../../src/ellipse/overlays/helper.nim"
  exec "nim c -r -d:release -o:bin/playground src/playground.nim"

task hotload, "Watch sources, rebuild the headless playground on save, keep the dumb client open":
  exec "mkdir -p bin && nim c --incremental:on -d:release -o:bin/streamClient ../../src/ellipse/streaming/dumbClient.nim && bin/streamClient --hotload . --main src/playground.nim --socket bin/.hotload.sock --size 1280x720@1"

task test, "Headless playground test (state ops + widget clicks)":
  exec "nim c -r --hints:off -o:bin/testPlayground tests/testPlayground.nim"
