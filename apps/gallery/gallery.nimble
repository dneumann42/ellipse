# Package

version       = "0.1.0"
author        = "dneumann42"
description   = "Ellipse widget gallery"
license       = "LGPL-3.0-or-later"
srcDir        = "src"
binDir        = "bin"
bin           = @["gallery"]

# Dependencies

requires "nim >= 2.4.4"
# ellipse is wired in by config.nims from the sibling ../ellipse
# checkout; there is no published ellipse release to require yet.

task run, "Build and run gallery":
  exec "nim c -d:release -o:bin/ellipse-overlay ../../src/ellipse/overlays/helper.nim"
  exec "nim c -r -d:release -o:bin/gallery src/gallery.nim"

task hotload, "Watch sources, rebuild the headless gallery on save, keep the dumb client open":
  exec "mkdir -p bin && nim c --incremental:on -d:release -o:bin/streamClient ../../src/ellipse/streaming/dumbClient.nim && bin/streamClient --hotload . --main src/gallery.nim --socket bin/.hotload.sock --size 1280x720@1"
