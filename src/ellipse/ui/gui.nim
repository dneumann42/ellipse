import std/[monotimes, options, times]
import ./[widgetDsl, runtime, animation]
export widgetDsl, runtime, animation

type
  Gui* = object
    runtime*: Runtime
    building: bool

proc requireBuild(gui: Gui) =
  if not gui.building:
    raise newException(ValueError, "widget construction requires an open GUI frame; " &
      "build application UI in the buildUi hook")

func widgetFrameOpen*(gui: Gui): bool = gui.building

proc beginFrame*(gui: var Gui; viewport: Rect; fontSize = 16'f32) =
  gui.runtime.beginFrame(viewport, fontSize)
  gui.building = true

template build*(gui: var Gui; body: untyped): untyped =
  block:
    gui.requireBuild()
    ui(gui.runtime.layout, gui, body)

proc paint*(gui: var Gui; id: WidgetId; command: sink DrawCommand) =
  gui.requireBuild()
  gui.runtime.paint(id, command)

proc paint*[Widget](gui: var Gui; widget: LayoutNode[Widget];
                    command: sink DrawCommand) =
  case widget:
  of Box(id, _, _, _):
    gui.paint(id, command)
  else:
    raise newException(ValueError, "paint: only boxes have widget ids")

proc freshId*(gui: var Gui; label: string): WidgetId =
  gui.runtime.freshId(label)

proc paintAt*(gui: var Gui; at: int; id: WidgetId; command: sink DrawCommand) =
  gui.requireBuild()
  gui.runtime.paintAt(at, id, command)

proc paint*(gui: var Gui; bounds: Rect; command: sink DrawCommand) =
  gui.requireBuild()
  gui.runtime.paint(bounds, command)

func widgetBounds*(gui: Gui; id: WidgetId): Option[Rect] =
  gui.runtime.layout.widgetBounds(id)

func widgetSize*(gui: Gui; id: WidgetId): Option[WidgetSize] =
  gui.runtime.layout.widgetSize(id)

proc eventLog*(gui: Gui): seq[EventRecord] =
  gui.runtime.layout.eventLog()

proc currentEventLog*(gui: Gui): seq[EventRecord] =
  gui.runtime.layout.currentEventLog()

proc widgetTrace*(gui: Gui): seq[WidgetTrace] =
  gui.runtime.layout.widgetTrace()

func focusedId*(gui: Gui): WidgetId = gui.runtime.layout.focusedId()

proc applyFocusInput*(gui: var Gui; inputs: openArray[FocusInput]) =
  gui.requireBuild()
  gui.runtime.layout.applyFocusInput(inputs)

proc focusPress*(gui: var Gui; x, y: float32) =
  gui.requireBuild()
  gui.runtime.layout.focusPress(x, y)

proc floatLayer*(gui: var Gui; layer: sink LayerSpec[WidgetId]) =
  gui.requireBuild()
  gui.runtime.floatLayer(layer)

func layerOf*(gui: Gui; id: WidgetId): int =
  gui.runtime.layout.layerOf(id)

func layerPanel*(gui: Gui; key: WidgetId): Option[Rect] =
  gui.runtime.layout.layerPanel(key)

func topModalLayer*(gui: Gui): int = gui.runtime.layout.topModalLayer

func modalOpen*(gui: Gui): bool =
  gui.runtime.layout.topModalLayer > 0

func topLayerKey*(gui: Gui): WidgetId =
  gui.runtime.layout.layerKey(gui.runtime.layout.layerCount)

func topModalKey*(gui: Gui): WidgetId =
  gui.runtime.layout.layerKey(gui.runtime.layout.topModalLayer)

func occluded*(gui: Gui; id: WidgetId; point: Vec2): bool =
  gui.runtime.layout.occluded(id, point.x, point.y)

proc enterRegion*(gui: var Gui; id: WidgetId; policy: Refresh; deps: Hash;
                  hasDeps: bool; island = false): RegionEntry =
  gui.requireBuild()
  gui.runtime.enterRegion(id, policy, deps, hasDeps, island)

proc leaveRegion*(gui: var Gui; entry: RegionEntry; content: sink LayoutNode[WidgetId]) =
  gui.runtime.leaveRegion(entry, content)

proc abortRegion*(gui: var Gui; entry: RegionEntry) =
  gui.runtime.abortRun(entry.slot)

func placeholder*(gui: Gui; entry: RegionEntry): LayoutNode[WidgetId] =
  gui.runtime.placeholder(entry)

proc invalidate*(gui: var Gui; id: WidgetId) = gui.runtime.invalidate(id)

proc forgetBoxes*(gui: var Gui; id: WidgetId) =
  ## drop placed-box ownership for the region subtree rooted at id
  ## (placements re-register next layout); see runtime
  ## forgetBoxesSubtree for when hosts need this
  gui.runtime.forgetBoxesById(id)

proc requestFrame*(gui: var Gui) = gui.runtime.requestFrame()

proc invalidateAll*(gui: var Gui) = gui.runtime.invalidateAll()

func debug*(gui: Gui): bool = gui.runtime.debug

proc `debug=`*(gui: var Gui; on: bool) =
  if gui.runtime.debug == on: return
  gui.runtime.debug = on
  gui.runtime.debugOverlayPending = true
  gui.runtime.debugOverlayRetryAt = 0
  if not on:
    gui.runtime.flashes.setLen(0)
    gui.runtime.records.setLen(0)

proc wakeAt*(gui: var Gui; time: MonoTime) = gui.runtime.wakeAt(time)

proc wakeIn*(gui: var Gui; delay: Duration) = gui.runtime.wakeIn(delay)

proc wakeNextFrame*(gui: var Gui) = gui.runtime.wakeNextFrame()

proc animationSpeed*(gui: var Gui): float32 = gui.runtime.animationSpeed()

proc setAnimationSpeed*(gui: var Gui; speed: float32) =
  gui.runtime.setAnimationSpeed(speed)

proc animationsEnabled*(gui: var Gui): bool = gui.runtime.animationsEnabled()

proc setAnimationsEnabled*(gui: var Gui; on: bool) =
  gui.runtime.setAnimationsEnabled(on)

proc animationDt*(gui: var Gui): float32 = gui.runtime.animationDt()

proc frameWanted*(gui: var Gui): bool = gui.runtime.frameWanted()

proc nextWake*(gui: var Gui): Option[int64] = gui.runtime.nextWake()

func frameIndex*(gui: Gui): int = gui.runtime.frame

func frameTime*(gui: Gui): int64 = gui.runtime.frameTime

func frameDelta*(gui: Gui): float32 = gui.runtime.frameDelta.float32 / 1e9'f32

proc update[Widget](gui: var Gui; tree: LayoutNode[Widget]; bounds: Rect) =
  gui.requireBuild()
  when Widget is WidgetId:
    gui.runtime.finishRoot(tree, bounds)
    try:
      gui.runtime.update()
    finally:
      gui.building = false
  else:
    gui.building = false
    discard gui.runtime.layout.resolve(tree, bounds)

proc submitAll[Widget](gui: var Gui; artist: Artist2D) =
  when Widget is WidgetId:
    gui.runtime.discardDamage()
    gui.runtime.replayAll(artist)
  else:
    gui.runtime.rootSegment.submit(gui.runtime.layout, artist)

proc resolveOnly*(gui: var Gui; tree: LayoutNode[WidgetId]) =
  gui.update(tree, gui.runtime.layout.viewport)

proc render*[Widget](gui: var Gui; artist: Artist2D; tree: LayoutNode[Widget]) =
  gui.update(tree, gui.runtime.layout.viewport)
  submitAll[Widget](gui, artist)

proc render*[Widget](gui: var Gui; artist: Artist2D; tree: LayoutNode[Widget];
                     bounds: Rect) =
  gui.update(tree, bounds)
  submitAll[Widget](gui, artist)

proc paintResolvedDamage*(gui: var Gui; artist: Artist2D; canvas: Canvas;
                          background = none(Color)): bool =
  ## Paint the damage computed by resolveOnly.
  let viewport = gui.runtime.layout.viewport
  gui.runtime.background = background
  gui.runtime.paintDamage(artist, canvas, viewport)

proc replayResolvedWindow*(gui: var Gui; artist: Artist2D; background: Option[Color];
                           pixels = vec2(0, 0)) =
  let viewport = gui.runtime.layout.viewport
  gui.runtime.background = background
  let logical = some(vec2(viewport.x + viewport.w, viewport.y + viewport.h))
  if pixels.x > 0 and pixels.y > 0:
    artist.setWindowPixelTarget(pixels, gui.runtime.canvasScale, some(background.get(Transparent2D)))
  else:
    artist.setTarget(nil, some(background.get(Transparent2D)), logical, some(Stretch))
  gui.runtime.replayAll(artist)

proc paintResolvedWindow*(gui: var Gui; artist: Artist2D;
                          background = none(Color); pixels = vec2(0, 0)): bool =
  ## Replay the frame prepared by resolveOnly into the window target.
  discard gui.runtime.takeDamage(gui.runtime.layout.viewport)
  gui.replayResolvedWindow(artist, background, pixels)
  true

proc renderDamage*(gui: var Gui; artist: Artist2D; canvas: Canvas;
                   tree: LayoutNode[WidgetId]; background = none(Color)): bool =
  gui.resolveOnly(tree)
  gui.paintResolvedDamage(artist, canvas, background)

proc renderWindow*(gui: var Gui; artist: Artist2D; tree: LayoutNode[WidgetId];
                   background = none(Color)): bool =
  gui.resolveOnly(tree)
  gui.paintResolvedWindow(artist, background)

proc damageAll*(gui: var Gui) = gui.runtime.damageAll()

proc takePresent*(gui: var Gui): bool = gui.runtime.takePresent()
