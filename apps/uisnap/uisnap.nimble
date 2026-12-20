# Package

version       = "0.1.0"
author        = "dneumann42"
description   = "Graphical Nim UI editor (uisnap)"
license       = "LGPL-3.0-or-later"
srcDir        = "src"
binDir        = "bin"
bin           = @["uisnap"]

# Dependencies

requires "nim >= 2.4.4"
# ellipse is wired in by config.nims from the sibling ../ellipse
# checkout; there is no published ellipse release to require yet.

task app, "Build uisnap + ellipse-overlay helper + prebuilt default canvas app (helpers must sit beside the exe)":
  exec "nim c -d:release -o:bin/ellipse-overlay ../../src/ellipse/overlays/helper.nim"
  exec "nim c -r --hints:off -o:bin/buildDefaultPreview tools/buildDefaultPreview.nim bin/uisnap-default-preview"
  exec "nim c -d:release -o:bin/uisnap src/uisnap.nim"

task run, "Build and run uisnap":
  exec "nim c -d:release -o:bin/ellipse-overlay ../../src/ellipse/overlays/helper.nim"
  exec "nim c -r --hints:off -o:bin/buildDefaultPreview tools/buildDefaultPreview.nim bin/uisnap-default-preview"
  exec "nim c -r -d:release -o:bin/uisnap src/uisnap.nim"

task test, "Headless editor-glue test (open/edit/save via state ops)":
  exec "nim c -r --hints:off -o:bin/testUisnap tests/testUisnap.nim"

task renderTest, "Offscreen paint + palette-click proof (writes /tmp/opencode/uisnap.rgba)":
  exec "nim c -r --hints:off -o:bin/testUisnapRender tests/testUisnapRender.nim"

task todoUiTest, "Author and exercise a todo app using UISnap controls":
  exec "nim c --hints:off -o:bin/testUisnapRender tests/testUisnapRender.nim"
  exec "bin/testUisnapRender 'build, run and reopen*'"

task widgetTest, "Every finder widget inserts, builds, paints and selects on the canvas (batch binaries cached under /tmp/opencode)":
  exec "nim c -r --hints:off -o:bin/buildDefaultPreview tools/buildDefaultPreview.nim bin/uisnap-default-preview"
  exec "nim c -r --hints:off -o:bin/testUisnapWidgets tests/testUisnapWidgets.nim"

task hotload, "Watch sources, rebuild the headless anima on save, keep the dumb client open":
  exec "mkdir -p bin && nim c --incremental:on -d:release -o:bin/streamClient ../../src/ellipse/streaming/dumbClient.nim && bin/streamClient --hotload . --main src/uisnap.nim --socket bin/.hotload.sock --size 640x420@1"
