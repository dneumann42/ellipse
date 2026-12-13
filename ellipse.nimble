# Package

version       = "0.1.0"
author        = "dneumann42"
description   = "Desktop application framework"
license       = "LGPL-3.0-or-later"
srcDir        = "src"


# Dependencies

requires "nim >= 2.4.3"
requires "plugnim"
requires "sdl3 >= 1.1"
requires "vmath >= 3.0.0"
requires "chroma >= 1.0.0"
requires "bumpy >= 1.1.3"
requires "kiwiberry >= 0.6.1"
requires "https://github.com/puffball1567/nifkit"
# niftree is a local workspace checkout (../niftree, see config.nims);
# it is not published, so it is wired by path rather than requires.

task gallery, "Build and run the widget gallery":
  exec "nim c -r -d:release -o:bin/gallery src/ellipse/gallery.nim"

task galleryTest, "Check the gallery's state handling headlessly":
  exec "nim c -r -o:bin/testGallery tests/testGallery.nim"

task animationTest, "Check curves, tweens/springs, speed scaling and animated carets":
  exec "nim c -r -o:bin/testAnimation tests/testAnimation.nim"

task treeEditorTest, "Check input simulation and the tree editor, incl. Nim editing":
  exec "nim c -r -o:bin/testSimulate tests/testSimulate.nim"
  exec "nim c -r -o:bin/testTreeEditor tests/testTreeEditor.nim"
  exec "nim c -r -o:bin/testTreeEditorNim tests/testTreeEditorNim.nim"

task lifecycleTest, "Run multi-process unload/reload lifecycle phases":
  exec "bash tests/runLifecycle.sh"

task resourcesTest, "Check the resource manager, packs, async loading and fonts":
  exec "nim c -r -o:bin/testResources tests/testResources.nim"

task colorPickerTest, "Check palettes, color math, the slider and the color picker":
  exec "nim c -r -o:bin/testColorPicker tests/testColorPicker.nim"

task resourcesTextureTest, "Check Texture2D loading and sprite rendering (needs a GPU)":
  exec "nim c -r -o:bin/testResourcesTexture2d tests/testResourcesTexture2d.nim"

task iconFontTest, "Check icon-font faces, PUA resolution and the vendored Lucide set (headless)":
  exec "nim c -r -o:bin/testIconFont tests/testIconFont.nim"

task asepriteTest, "Check the Aseprite loader and Texture2D loading (needs a GPU)":
  exec "nim c -r -o:bin/testAseprite tests/testAseprite.nim"
