## Manual runtime test (not headless): opens a 32px red layer-shell bar
## on the top edge for ~2.5s under a wlroots-style compositor (sway,
## river with ellwm/oxbow as WM, ...). Run with a graphical session:
##   nim c -r -o:bin/testLayerApp tests/testLayerApp.nim
import std/times
import sdl3
import ellipse/applications

var app = createApplication(ApplicationConfig(
  applicationId: "layertest", title: "layer test", size: vec2(800, 32),
  layer: LayerConfig(enabled: true, edge: Edge.Top, thickness: 32,
                     namespace: "ellipse-layer-test")))
echo "docked=", app.docked()
if not app.docked():
  echo "layer shell unavailable on this compositor (plain window used)"
let artist = app.artist2D()
var ev: Event
var frames = 0
while frames < 150:
  while pollEvent(ev):
    if ev.type == EVENT_QUIT: quit(0)
  discard app.pollLayer()
  artist.beginFrame()
  artist.fillRect(rect(0, 0, 800, 32), color(1.0, 0.0, 0.0, 1.0))
  discard artist.endFrame()
  inc frames
  delay(16)
echo "frames=", frames, " docked=", app.docked()
