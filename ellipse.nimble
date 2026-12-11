# Package

version       = "0.1.0"
author        = "dneumann42"
description   = "Desktop application framework"
license       = "LGPL-3.0-or-later"
srcDir        = "src"


# Dependencies

requires "nim >= 2.4.2"
requires "plugnim"
requires "sdl3 >= 1.1"
requires "vmath >= 3.0.0"
requires "chroma >= 1.0.0"
requires "bumpy >= 1.1.3"
requires "kiwiberry >= 0.6.1"
requires "https://github.com/puffball1567/nifkit"

task gallery, "Build and run the widget gallery":
  exec "nim c -r -d:release -o:bin/gallery src/ellipse/gallery.nim"

task galleryTest, "Check the gallery's state handling headlessly":
  exec "nim c -r -o:bin/testGallery tests/testGallery.nim"

task lifecycleTest, "Run multi-process unload/reload lifecycle phases":
  exec "bash tests/runLifecycle.sh"
