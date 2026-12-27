import std/unittest
import ellipse/drops
import ellipse/ui/simSdl
import ellipse/ui/testing
import ellipse/ui/widgets

proc emptyDraw(): WidgetNode =
  currentUi().gui.build:
    Label("x")

suite "drops queue":
  test "takeDroppedFiles drains FIFO":
    discard takeDroppedFiles()
    queueDroppedFile("/tmp/a.png", 10, 20)
    queueDroppedFile("/tmp/b.svg", 30, 40)
    check pendingDroppedFiles() == 2
    let drops = takeDroppedFiles()
    require drops.len == 2
    check drops[0].path == "/tmp/a.png"
    check drops[0].x == 10'f32 and drops[0].y == 20'f32
    check drops[1].path == "/tmp/b.svg"
    check pendingDroppedFiles() == 0
    check takeDroppedFiles().len == 0

  test "simulated OS drop queues files at the drop point":
    discard takeDroppedFiles()
    let sdl = newSdlSim(newUiSim(emptyDraw))
    discard sdl.dropFiles(["/tmp/c.aseprite", "/tmp/d.png"], vec2(120, 45))
    let drops = takeDroppedFiles()
    require drops.len == 2
    check drops[0].path == "/tmp/c.aseprite"
    check drops[0].x == 120'f32 and drops[0].y == 45'f32
    check drops[1].path == "/tmp/d.png"
    check drops[1].x == 120'f32 and drops[1].y == 45'f32
