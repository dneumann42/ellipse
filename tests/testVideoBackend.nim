import sdl3
import ellipse/platform/video

when defined(linux):
  var drivers: seq[string]
  for index in 0 ..< getNumVideoDrivers():
    drivers.add $getVideoDriver(index)
  doAssert "wayland" in drivers, $drivers
  doAssert "offscreen" in drivers, $drivers
  for driver in drivers:
    doAssert driver in ["wayland", "offscreen"], $drivers

doAssert initEllipseVideo(offscreen = true), $getError()
doAssert $getCurrentVideoDriver() == "offscreen"
when defined(linux):
  doAssert not initEllipseVideo()
  doAssert $getCurrentVideoDriver() == "offscreen"
quitSubSystem(INIT_VIDEO)
echo "Ellipse video backend policy passed"
