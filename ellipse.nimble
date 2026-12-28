# Package

version       = "0.2.0"
author        = "dneumann42"
description   = "Desktop application framework"
license       = "LGPL-3.0-or-later"
srcDir        = "src"


# Dependencies

requires "nim >= 2.4.4"
requires "sdl3 >= 1.1"
requires "vmath >= 3.0.0"
requires "chroma >= 1.0.0"
requires "bumpy >= 1.1.3"
requires "kiwiberry >= 0.6.1"
# Pinned workspace dependencies (see DEPENDENCIES.md). plugnim is
# required directly (ellipse imports it). nifkit is pinned to the
# dneumann42 fork branch "ellipse-pinned" @ 415e5bd: upstream
# puffball1567/nifkit at the tested base (70a759a) lacks the typed
# DataNode / anonymous-case serializer API ellipse uses. In a workspace
# clone config.nims still prefers sibling checkouts (../plugnim,
# ../nifkit) at these same pins -- stale pkgs2 copies on the search
# path break incremental builds, hence path-after-nimble.paths.
# niftree has no standalone published repo yet: a vendored copy lives
# in third_party/niftree (config.nims falls back to it; a sibling
# ../niftree/src wins when present).
requires "https://github.com/dneumann42/plugnim#v0.2.0"
requires "https://github.com/dneumann42/nifkit#415e5bd429f25b0510782f9245bd9c89168efd28"

proc ensureWaylandRuntime() =
  when defined(linux):
    if not fileExists("bin/.ellipse-wayland-runtime"):
      exec "sh tools/build-wayland-runtime.sh"

task format, "Format every .nim file with nph":
  exec "find src apps tests benchmarks docs -name '*.nim' -not -path '*/nimcache/*' -not -path '*/bin/*' -exec nph {} +"

task waylandRuntime, "Build the Wayland-only Linux SDL runtime":
  exec "sh tools/build-wayland-runtime.sh"

task overlayHelper, "Build the native dialog and popover helper":
  ensureWaylandRuntime()
  exec "nim c -d:release -o:bin/ellipse-overlay" & (when defined(windows): ".exe" else: "") &
    " src/ellipse/overlays/helper.nim"

task externalExample, "Build the external-dialog example (docs/examples/externalDialog.nim)":
  exec "nimble overlayHelper"
  exec "nim c -d:release -o:bin/external-dialog docs/examples/externalDialog.nim"

task gallery, "Build and run the widget gallery (apps/gallery)":
  exec "sh -c 'cd apps/gallery && nimble run'"

task uisnap, "Build and run uisnap (apps/uisnap; builds ellipse-overlay helper beside it)":
  exec "sh -c 'cd apps/uisnap && nimble run'"

task tool, "Build and run the ellipse project tool":
  ensureWaylandRuntime()
  exec "nim c -r -d:release -o:bin/ellipse-tool src/ellipse/tool.nim"

task toolTest, "Check the ellipse tool store, forging and wizard headlessly":
  exec "nim c -r -o:bin/testEllipseTool tests/testEllipseTool.nim"

task galleryTest, "Check the gallery's state handling headlessly":
  exec "nim c -r -o:bin/testGallery apps/gallery/tests/testGallery.nim"

task playground, "Build and run the playground (apps/playground)":
  exec "sh -c 'cd apps/playground && nimble run'"

task playgroundTest, "Check the playground state and widgets headlessly":
  exec "nim c -r -o:bin/testPlayground apps/playground/tests/testPlayground.nim"

task ecsTest, "Check the ECS world, views, predicates and serialization snapshots (headless)":
  exec "nim c -r -o:bin/testEcs tests/testEcs.nim"

task ecsArchetypeTest, "Check ECS archetypes: catalog, builder, spawner (headless)":
  exec "nim c -r -o:bin/testEcsArchetypes tests/testEcsArchetypes.nim"

task ecsPluginTest, "Check ECS ellipse plugin integration (states, Ecs plugin, sample app compiles)":
  exec "nim c -r -o:bin/testEcsPlugin tests/testEcsPlugin.nim"
  exec "nim check tests/ecsPluginAppCheck.nim"

task dockTest, "Check dock zones, splitters, tabs, undock/redock and corner painting":
  exec "nim c -r -o:bin/testDock tests/testDock.nim"

task dockLayoutTest, "Check dock layouts, presets, the View menu and NIF save/load":
  exec "nim c -r -o:bin/testDockLayout tests/testDockLayout.nim"

task splitViewTest, "Check the standalone SplitView container and divider drag":
  exec "nim c -r -o:bin/testSplitView tests/testSplitView.nim"

task animationTest, "Check curves, tweens/springs, speed scaling and animated carets":
  exec "nim c -r -o:bin/testAnimation tests/testAnimation.nim"

task chordsTest, "Check chord parsing and keymap dispatch (headless)":
  exec "nim c -r -o:bin/testChords tests/testChords.nim"

task colorMathTest, "Check color quantization, hex parsing, HSL and Oklch gamut handling":
  exec "nim c -r -o:bin/testColorMath tests/testColorMath.nim"

task refreshTest, "Check refresh cadence merging and interval constructors":
  exec "nim c -r -o:bin/testRefresh tests/testRefresh.nim"

task audioTest, "Check the fake and SDL audio devices headlessly":
  exec "nim c -r -o:bin/testAudio tests/testAudio.nim"

task tabletInputTest, "Check tablet pressure, tilt, timestamp and pinch SDL translation":
  exec "nim c -r -o:bin/testTabletInput tests/testTabletInput.nim"

task treeEditorTest, "Check input simulation and the tree editor, incl. Nim editing":
  exec "nim c -r -o:bin/testSimulate tests/testSimulate.nim"
  exec "nim c -r -o:bin/testTreeEditor tests/testTreeEditor.nim"
  exec "nim c -r -o:bin/testTreeEditorNim tests/testTreeEditorNim.nim"

task widgetCatalogTest, "Check widget macro catalog registration and categories (headless)":
  exec "nim c -r -o:bin/testWidgetCatalog tests/testWidgetCatalog.nim"

task collapserTest, "Check collapser toggle, fills and triangle paint (needs a GPU)":
  exec "nim c -r -o:bin/testCollapser tests/testCollapser.nim"

task actionInputTest, "Check application action input: bindings, edges, SDL handler":
  exec "nim c -r -o:bin/testActions tests/testActions.nim"

task nimnifTest, "Check nimnif parse-only Nim<->NIF roundtrip over corpus (headless)":
  exec "nim c -r --hints:off --path:src -o:bin/testNimNif tests/testNimNif.nim"

task uisnapDocTest, "Check uisnap doc classify/edit/span-preserved save (headless)":
  exec "nim c -r --hints:off --path:src -o:bin/testUisnapDoc tests/testUisnapDoc.nim"

task lifecycleTest, "Run multi-process unload/reload lifecycle phases":
  when defined(linux): exec "sh tests/withWayland.sh bash tests/runLifecycle.sh"
  else: exec "bash tests/runLifecycle.sh"

task resourcesTest, "Check the resource manager, packs, async loading and fonts":
  exec "nim c -r -o:bin/testResources tests/testResources.nim"

task colorPickerTest, "Check palettes, color math, the slider and the color picker":
  exec "nim c -r -o:bin/testColorPicker tests/testColorPicker.nim"

task cursorTest, "Check widget cursor declarations and hit-testing (headless)":
  exec "nim c -r -o:bin/testCursors tests/testCursors.nim"

task resourcesTextureTest, "Check Texture2D loading and sprite rendering (needs a GPU)":
  exec "nim c -r -o:bin/testResourcesTexture2d tests/testResourcesTexture2d.nim"

task iconFontTest, "Check icon-font faces, PUA resolution and the vendored Lucide set (headless)":
  exec "nim c -r -o:bin/testIconFont tests/testIconFont.nim"

task asepriteTest, "Check the Aseprite loader and Texture2D loading (needs a GPU)":
  exec "nim c -r -o:bin/testAseprite tests/testAseprite.nim"

task paletteTest, "Check palette enforcement: nearest color, GPU shapes/sprites/clears, indexed aseprite (needs a GPU)":
  exec "nim c -r -o:bin/testPaletteRendering tests/testPaletteRendering.nim"

task layerConfigTest, "Check layer-shell config geometry headlessly":
  exec "nim c -r -o:bin/testLayerConfig tests/testLayerConfig.nim"

task overlayTest, "Check external overlay geometry, layout, and messages":
  exec "nim c -r -o:bin/testExternalOverlays tests/testExternalOverlays.nim"

task owlLib, "Build libellipse_owl.so (the Owl C ABI)":
  ensureWaylandRuntime()
  exec "nim c -d:release --threads:on --app:lib -o:bin/libellipse_owl.so src/ellipse/owl/abi.nim"

task owlGen, "Regenerate third_party/ellipse_owl.h and src/owl/ellipseRaw.owl from src/ellipse/owl/abi/*.nim":
  exec "python3 tools/gen_owl_abi.py && ../owl/bin/owl --format src/owl/ellipseRaw.owl > bin/ellipseRaw.fmt && mv bin/ellipseRaw.fmt src/owl/ellipseRaw.owl"

task owlInstall, "Install the Owl modules (src/owl/*.owl) to ~/.local/owl/ellipse":
  # Refresh the copies unless ~/.local/owl/ellipse is a symlink (then
  # the repo's src/owl/ files are already live).
  exec "sh -c 'if [ ! -L $HOME/.local/owl/ellipse ]; then mkdir -p $HOME/.local/owl/ellipse && cp src/owl/ellipse.owl src/owl/ellipseRaw.owl $HOME/.local/owl/ellipse/; fi'"

task owlTest, "Run the Owl CLI end-to-end tests (needs ../owl built)":
  exec "sh tests/owl/owl_cli_test.sh ../owl/bin/owl"

task owlContract, "Compile and run the C ABI contract test with clang":
  exec "clang -Ithird_party -o bin/testOwlContract tests/owl/cabi/contract.c -Lbin -lellipse_owl -Wl,-rpath,'$ORIGIN' && bin/testOwlContract"

task owlAbiTest, "Run the headless Owl ABI tests":
  exec "nim c -r -o:bin/testOwlAbi tests/owl/testOwlAbi.nim"
task streamTest, "Check stream protocol/codec/transport and the headless loopback (pixel-identical)":
  exec "nim c -r --path:src -o:bin/testStreamProtocol tests/streaming/testStreamProtocol.nim"
  exec "nim c -r --path:src -o:bin/testStreamLoopback tests/streaming/testStreamLoopback.nim"
  exec "nim c -r --path:src -o:bin/testApplicationUiPhases tests/streaming/testApplicationUiPhases.nim"
  exec "nim c -r --path:src -o:bin/testStreamHotload tests/streaming/testStreamHotload.nim"
  exec "nim c -r --path:src -o:bin/testStreamSdlSim tests/streaming/testStreamSdlSim.nim"

task streamClient, "Build the dumb stream client (bin/streamClient)":
  ensureWaylandRuntime()
  exec "nim c --incremental:on -d:release -o:bin/streamClient src/ellipse/streaming/dumbClient.nim"

task benchClock4k, "Run the 4K headless clock-stream benchmark (5s, appends benchmarks/clock4k/results.csv)":
  exec "sh benchmarks/clock4k/run.sh"

task benchResize, "Run the headless-sway window-resize benchmark (appends benchmarks/resize/results.csv)":
  exec "sh benchmarks/resize/run.sh"

task benchPazulist, "Run the pazuzu long-list benchmark (appends benchmarks/pazulist/results.csv)":
  exec "sh benchmarks/pazulist/run.sh"

task streamFixture, "Build the streaming fixture server app (bin/streamServerApp)":
  ensureWaylandRuntime()
  exec "nim c -d:release -o:bin/streamServerApp tests/streaming/streamServerApp.nim"

task genRiver, "Regenerate river protocol Nim modules from vendored XML":
  exec "python3 tools/gen_river.py src/protocol/river-window-management-v1.xml src/ellipse/river/protocol/riverWindowManagement.nim"
  exec "python3 tools/gen_river.py src/protocol/river-xkb-bindings-v1.xml src/ellipse/river/protocol/riverXkbBindings.nim --module ellipse/river/protocol/riverWindowManagement"
  exec "python3 tools/gen_river.py src/protocol/river-layer-shell-v1.xml src/ellipse/river/protocol/riverLayerShell.nim --module ellipse/river/protocol/riverWindowManagement"

task genWayland, "Regenerate Wayland protocol Nim modules (xdg-shell/dialog/activation, fractional-scale, viewporter, xdg-output, xdg-foreign) from vendored XML":
  exec "python3 tools/gen_river.py src/protocol/xdg-shell.xml src/ellipse/wayland/protocol/xdgShell.nim --client-import ../client --regen-task genWayland"
  exec "python3 tools/gen_river.py src/protocol/xdg-dialog-v1.xml src/ellipse/wayland/protocol/xdgDialog.nim --client-import ../client --regen-task genWayland --module ellipse/wayland/protocol/xdgShell"
  exec "python3 tools/gen_river.py src/protocol/xdg-activation-v1.xml src/ellipse/wayland/protocol/xdgActivation.nim --client-import ../client --regen-task genWayland"
  exec "python3 tools/gen_river.py src/protocol/fractional-scale-v1.xml src/ellipse/wayland/protocol/fractionalScale.nim --client-import ../client --regen-task genWayland"
  exec "python3 tools/gen_river.py src/protocol/viewporter.xml src/ellipse/wayland/protocol/viewporter.nim --client-import ../client --regen-task genWayland"
  exec "python3 tools/gen_river.py src/protocol/xdg-output-unstable-v1.xml src/ellipse/wayland/protocol/xdgOutput.nim --client-import ../client --regen-task genWayland"
  exec "python3 tools/gen_river.py src/protocol/xdg-foreign-unstable-v2.xml src/ellipse/wayland/protocol/xdgForeign.nim --client-import ../client --regen-task genWayland"

task waylandProtocolTest, "Check Wayland protocol tables and helper nil-safety (headless)":
  exec "nim c -r -o:bin/testWaylandProtocols tests/testWaylandProtocols.nim"

task windowsSmoke, "Cross-compile ellipse smoke tests for Windows and run them under Wine":
  exec "sh tools/windows/smoke.sh"
