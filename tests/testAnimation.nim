## Animation system: curves, tween/damp/spring drivers, runtime
## speed + wake scheduling, and the animated text/tree carets.

import std/[math, monotimes, options, os, strutils, tables, times, unittest]
import bumpy, chroma
import ellipse/ui/widgets
import ellipse/drivers
import nifkit
import niftree

const View = rect(0, 0, 1280, 720)
const StepNs = 16_666_667'i64

var clockNs: int64

proc fresh(): WidgetUi =
  result = newWidgetUi()
  result.gui.runtime.clock.source = proc(): int64 = clockNs

proc idle(): WidgetInput = WidgetInput(pointer: vec2(-1, -1))

proc frame(ui: var WidgetUi; input: WidgetInput;
           body: proc(): WidgetNode): WidgetNode =
  ui.beginWidgets(View, View, input)
  result = currentUi().gui.build:
    body()
  ui.gui.resolveOnly(result)

proc frame(ui: var WidgetUi; body: proc(): WidgetNode): WidgetNode =
  ui.frame(idle(), body)

proc advance(ui: var WidgetUi; body: proc(): WidgetNode;
             frames: int) =
  for _ in 1 .. frames:
    clockNs += StepNs
    discard ui.frame(body)

suite "curves and lerps":
  test "every curve pins both endpoints":
    for curve in Curve:
      check abs(applyCurve(curve, 0) - 0) < 1e-5
      check abs(applyCurve(curve, 1) - 1) < 1e-5

  test "plain easings are monotonic":
    for curve in [EaseLinear, EaseInQuad, EaseOutQuad, EaseInOutQuad,
                  EaseInCubic, EaseOutCubic, EaseInOutCubic,
                  EaseInQuart, EaseOutQuart, EaseInOutQuart,
                  EaseInSine, EaseOutSine, EaseInOutSine]:
      var prev = -1'f32
      for i in 0 .. 20:
        let v = applyCurve(curve, i.float32 / 20)
        check v >= prev - 1e-6
        prev = v

  test "Back overshoots and Bounce settles inside":
    var peak = 0'f32
    for i in 0 .. 100:
      peak = max(peak, applyCurve(EaseOutBack, i.float32 / 100))
    check peak > 1.05'f32
    for i in 0 .. 100:
      let v = applyCurve(EaseOutBounce, i.float32 / 100)
      check v >= -1e-6 and v <= 1.001'f32

  test "component lerps hit midpoints and clamp colour":
    check lerp(2'f32, 6'f32, 0.25'f32) == 3'f32
    check lerp(vec2(0, 0), vec2(10, 20), 0.5'f32) == vec2(5, 10)
    check lerp(rect(0, 0, 10, 10), rect(10, 20, 30, 50), 0.5'f32) ==
      rect(5, 10, 20, 30)
    let mid = lerp(color(1, 0, 0), color(0, 0, 1), 0.5'f32)
    check abs(mid.r - 0.5'f32) < 1e-6 and abs(mid.b - 0.5'f32) < 1e-6
    let over = lerp(color(1, 0, 0), color(0, 0, 1), 1.2'f32)
    check over.r >= 0 and over.b <= 1
    check withAlpha(color(1, 1, 1, 0.8'f32), 0.5'f32).a == 0.4'f32

suite "animated drivers":
  test "tween advances, retargets from current, and lands":
    var a = initAnimated(0'f32, AnimMode.Tween, curve = EaseLinear, duration = 0.2)
    a.setTarget(10'f32)
    discard a.update(0.05)
    check a.value == 2.5'f32 and a.moving
    a.setTarget(20'f32)              # retarget mid-flight
    discard a.update(0.05)
    check a.value > 2.5'f32 and a.value < 10'f32
    for _ in 1 .. 10:
      discard a.update(0.05)
    check a.value == 20'f32 and not a.moving and a.settled

  test "tween delay holds, then moves":
    var a = initAnimated(0'f32, AnimMode.Tween, curve = EaseLinear,
      duration = 0.1, delay = 0.1)
    a.setTarget(1'f32)
    discard a.update(0.05)
    check a.value == 0 and a.moving
    discard a.update(0.1)
    check a.value > 0
    for _ in 1 .. 10:
      discard a.update(0.05)
    check a.value == 1'f32

  test "damp is frame-rate independent and snaps at rest":
    var coarse = initAnimated(vec2(0, 0), AnimMode.Damp, rate = 10)
    var fine = coarse
    coarse.setTarget(vec2(100, 40))
    fine.setTarget(vec2(100, 40))
    for _ in 1 .. 30:
      discard coarse.update(1 / 60)
    for _ in 1 .. 60:
      discard fine.update(1 / 120)
    check abs(coarse.value.x - fine.value.x) < 0.5'f32
    for _ in 1 .. 120:
      discard coarse.update(1 / 60)
    check coarse.value == vec2(100, 40) and not coarse.moving

  test "under-damped spring overshoots then settles exactly":
    var a = initAnimated(0'f32, AnimMode.Spring, stiffness = 180, damping = 10)
    a.setTarget(1'f32)
    var peak = 0'f32
    for _ in 1 .. 400:
      discard a.update(1 / 60)
      peak = max(peak, a.value)
    check peak > 1.1'f32
    check a.value == 1'f32 and not a.moving

  test "over-damped spring never overshoots":
    var a = initAnimated(0'f32, AnimMode.Spring, stiffness = 100, damping = 30)
    a.setTarget(1'f32)
    for _ in 1 .. 400:
      discard a.update(1 / 60)
      check a.value <= 1.0001'f32
    check a.value == 1'f32

  test "spring kick bounces back through the target":
    var a = initAnimated(1'f32, AnimMode.Spring, stiffness = 210, damping = 17)
    a.snapValue(1.3'f32)
    var dip = 1.3'f32
    for _ in 1 .. 200:
      discard a.update(1 / 60)
      dip = min(dip, a.value)
    check dip < 0.99'f32
    check a.value == 1'f32

  test "rect and colour springs/damps settle exactly":
    var r = initAnimated(rect(0, 0, 10, 10), AnimMode.Spring, stiffness = 170,
      damping = 16)
    r.setTarget(rect(100, 50, 60, 30))
    var c = initAnimated(color(1, 0, 0), AnimMode.Damp, rate = 14)
    c.setTarget(color(0, 0, 1))
    for _ in 1 .. 400:
      discard r.update(1 / 60)
      discard c.update(1 / 60)
    check r.value == rect(100, 50, 60, 30)
    check c.value == color(0, 0, 1)

  test "vec2 damp can run its axes at different rates":
    var a = initAnimated(vec2(0, 0), AnimMode.Damp, rate = 10, rateB = 40)
    a.setTarget(vec2(100, 100))
    discard a.update(0.1)
    check a.value.y > a.value.x
    check abs(a.value.x - 63.2'f32) < 1.5'f32
    check abs(a.value.y - 98.2'f32) < 1.5'f32

  test "snapTo parks the value":
    var a = initAnimated(0'f32, AnimMode.Spring)
    a.setTarget(5'f32)
    discard a.update(0.016)
    a.snapTo(3'f32)
    check a.value == 3'f32 and a.target == 3'f32 and not a.moving

  test "kick injects velocity, spring rides it out and settles":
    var a = initAnimated(0'f32, AnimMode.Spring, stiffness = 210, damping = 14)
    a.kick(300'f32)
    check a.velocity == 300'f32
    var peak = 0'f32
    for _ in 1 .. 400:
      discard a.update(1 / 60)
      peak = max(peak, a.value)
    check peak > 5'f32
    check a.value == 0 and not a.moving

  test "damping ratio converts to a damping coefficient":
    check abs(springDampingFor(100, 1) - 20) < 0.001'f32
    check abs(springDampingFor(100, 0.5) - 10) < 0.001'f32

suite "scroll spring":
  test "wheel glides to the target and lands exactly, retarget-safe":
    var s: ScrollSpring
    s.scrollSpringSnap(0'f32, 200'f32)
    check s.scrollSpringWheel(96'f32, 200'f32)
    check s.target == 96'f32
    var prev = 0'f32
    for _ in 1 .. 10:
      discard s.scrollSpringStep(1 / 60, 200'f32)
      check s.shownOffset > prev          # still travelling, no teleport
      prev = s.shownOffset
    let mid = s.shownOffset
    check s.scrollSpringWheel(96'f32, 200'f32)   # retarget mid-flight
    check s.target == 192'f32
    check abs(s.shownOffset - mid) < 0.001'f32   # value continuous
    var guard = 0
    while s.scrollSpringStep(1 / 60, 200'f32) and guard < 600:
      inc guard
    check guard < 600
    check s.shownOffset == 192'f32 and not s.bouncing

  test "wheel past a bound kicks overscroll that springs back to the bound":
    var s: ScrollSpring
    s.scrollSpringSnap(0'f32, 200'f32)
    check s.scrollSpringWheel(-96'f32, 200'f32)
    check s.target == 0'f32               # destination never leaves bounds
    var deepest = 0'f32
    var moving = true
    var guard = 0
    while moving and guard < 600:
      moving = s.scrollSpringStep(1 / 60, 200'f32)
      deepest = min(deepest, s.shownOffset)
      inc guard
    check guard < 600
    check deepest < -4'f32 and deepest > -160'f32
    check s.shownOffset == 0'f32 and not s.bouncing

  test "wheel away mid-bounce drops the bounce params":
    var s: ScrollSpring
    s.scrollSpringSnap(0'f32, 200'f32)
    discard s.scrollSpringWheel(-96'f32, 200'f32)  # overscroll tug at the top
    for _ in 1 .. 2:
      discard s.scrollSpringStep(1 / 60, 200'f32)
    check s.bouncing and s.shownOffset < 0'f32
    check s.scrollSpringWheel(96'f32, 200'f32)     # reverse before it settles
    check s.target == 96'f32 and not s.bouncing
    var peak = 0'f32
    var moving = true
    var guard = 0
    while moving and guard < 600:
      moving = s.scrollSpringStep(1 / 60, 200'f32)
      peak = max(peak, s.shownOffset)
      check not s.bouncing                         # travel away never re-latches
      inc guard
    check guard < 600
    check peak - s.target < 1'f32                  # follow travel: no overshoot
    check s.shownOffset == 96'f32

    var t: ScrollSpring                           # same at the bottom bound
    t.scrollSpringSnap(200'f32, 200'f32)
    discard t.scrollSpringWheel(96'f32, 200'f32)
    for _ in 1 .. 2:
      discard t.scrollSpringStep(1 / 60, 200'f32)
    check t.bouncing and t.shownOffset > 200'f32
    discard t.scrollSpringWheel(-96'f32, 200'f32)
    check t.target == 104'f32 and not t.bouncing
    var trough = 200'f32
    moving = true
    guard = 0
    while moving and guard < 600:
      moving = t.scrollSpringStep(1 / 60, 200'f32)
      trough = min(trough, t.shownOffset)
      check not t.bouncing
      inc guard
    check guard < 600
    check t.target - trough < 1'f32
    check t.shownOffset == 104'f32

  test "repeated overscroll kicks resist and stay bounded":
    check scrollResist(0) == 1'f32
    check abs(scrollResist(48) - 0.5'f32) < 0.001'f32
    check abs(scrollResist(144) - 0.25'f32) < 0.001'f32
    var s: ScrollSpring
    s.scrollSpringSnap(200'f32, 200'f32)
    var furthest = 200'f32
    for _ in 1 .. 6:
      discard s.scrollSpringWheel(96'f32, 200'f32)
      discard s.scrollSpringStep(1 / 60, 200'f32)
      furthest = max(furthest, s.shownOffset)
    var moving = true
    var guard = 0
    while moving and guard < 900:
      moving = s.scrollSpringStep(1 / 60, 200'f32)
      furthest = max(furthest, s.shownOffset)
      inc guard
    check furthest > 208'f32 and furthest < 380'f32
    check s.shownOffset == 200'f32

  test "limit shrink under the destination parks instead of travelling":
    var s: ScrollSpring
    s.scrollSpringSnap(150'f32, 200'f32)
    check not s.scrollSpringStep(1 / 60, 100'f32)  # content replaced shorter
    check s.target == 100'f32
    check s.shownOffset == 100'f32    # parked at the new bound, no glide
    check not s.bouncing

  test "limit shrink during an overscroll tug leaves the tug riding":
    var s: ScrollSpring
    s.scrollSpringSnap(0'f32, 200'f32)
    discard s.scrollSpringWheel(-96'f32, 200'f32)
    discard s.scrollSpringStep(1 / 60, 200'f32)
    discard s.scrollSpringStep(1 / 60, 100'f32)  # shrank, destination 0 in range
    check s.target == 0'f32
    var deepest = s.shownOffset
    var moving = true
    var guard = 0
    while moving and guard < 600:
      moving = s.scrollSpringStep(1 / 60, 100'f32)
      deepest = min(deepest, s.shownOffset)
      inc guard
    check deepest < 0'f32
    check s.shownOffset == 0'f32

  test "snap parks display and destination (drag tracking)":
    var s: ScrollSpring
    s.scrollSpringSnap(42'f32, 200'f32)
    check s.shownOffset == 42'f32 and s.target == 42'f32
    check not s.scrollSpringStep(1 / 60, 200'f32)
    s.scrollSpringSnap(999'f32, 200'f32)   # destination clamps, display parks
    check s.target == 200'f32 and s.shownOffset == 999'f32

# ------------------------------------------------------------ runtime

var animTarget = 0'f32
var animSeen = 0'f32

proc animPage(): WidgetNode =
  animSeen = animFloat(widgetId("anim/x"), animTarget, mode = AnimMode.Tween,
    curve = EaseLinear, duration = 0.2, parent = widgetId("anim/box"))
  currentUi().gui.build:
    box(widgetId("anim/box"), width = 300'px, height = 44'px,
        id = widgetId("anim/box")):
      PaintCircle(fill: theme.accent,
                  area: localArea(rect(animSeen, 8, 28, 28)))

proc cachedAnimPage(): WidgetNode =
  region(widgetId("anim/cached"), onChange(), animTarget):
    animPage()

proc framesToReach(ui: var WidgetUi; cap = 60): int =
  result = 0
  while animSeen != animTarget and result < cap:
    clockNs += StepNs
    discard ui.frame(animPage)
    inc result

suite "runtime animation":
  setup:
    clockNs = 0
    animTarget = 0
    animSeen = 0

  test "animating schedules the next frame, then goes quiet":
    var ui = fresh()
    discard ui.frame(animPage)
    animTarget = 100
    discard ui.frame(animPage)          # dt 0: started, not yet moved
    check animSeen == 0
    check ui.gui.nextWake().isSome
    check ui.gui.nextWake().get == clockNs + StepNs
    check not ui.gui.frameWanted()       # due next tick, not now
    clockNs += StepNs
    check ui.gui.frameWanted()
    discard framesToReach(currentUi())
    check animSeen == 100
    clockNs += StepNs
    discard ui.frame(animPage)           # the final wake fires, settles
    clockNs += StepNs * 2
    discard ui.frame(animPage)
    check not ui.gui.frameWanted()
    check ui.gui.nextWake().isNone

  test "speed scales the clock":
    var slow = fresh()
    discard slow.frame(animPage)
    animTarget = 100
    discard slow.frame(animPage)
    let slowFrames = slow.framesToReach()
    var fast = fresh()
    clockNs = 0
    animTarget = 0
    animSeen = 0
    discard fast.frame(animPage)
    fast.gui.setAnimationSpeed(2)
    check fast.gui.animationSpeed() == 2
    animTarget = 100
    discard fast.frame(animPage)
    let fastFrames = fast.framesToReach()
    check fastFrames < slowFrames
    check slowFrames >= 10 and slowFrames <= 16

  test "a cached animation accounts for frames where its region did not run":
    var ui = fresh()
    discard ui.frame(cachedAnimPage)
    animTarget = 100
    discard ui.frame(cachedAnimPage)
    for _ in 1 .. 16:
      # Another part of the UI gets a frame just before the animation wakes.
      clockNs += StepNs - 1_000
      discard ui.frame(cachedAnimPage)
      clockNs += 1_000
      discard ui.frame(cachedAnimPage)
    check animSeen == 100
    check ui.gui.nextWake().isNone

  test "disabled animations snap":
    var ui = fresh()
    ui.gui.setAnimationsEnabled(false)
    discard ui.frame(animPage)
    animTarget = 100
    discard ui.frame(animPage)
    check animSeen == 100
    check ui.gui.nextWake().isNone

  test "speed 0 disables":
    var ui = fresh()
    ui.gui.setAnimationSpeed(0)
    check not ui.gui.animationsEnabled()
    discard ui.frame(animPage)
    animTarget = 50
    discard ui.frame(animPage)
    check animSeen == 50

  test "ELLIPSE_ANIM_SPEED is honoured once":
    putEnv("ELLIPSE_ANIM_SPEED", "2.5")
    var ui = fresh()
    check ui.gui.animationSpeed() == 2.5'f32
    delEnv("ELLIPSE_ANIM_SPEED")

# ------------------------------------------------------------- modal fade

var modalShown, modalClosing: bool
var closedCount, dismissedCount: int

proc modalPage(): WidgetNode =
  result = Label( "app")
  if modalShown:
    handleEvents:
      event DialogClosed:
        inc closedCount
      event DialogDismissed:
        inc dismissedCount
      discard Modal( "anim/modal", "Title", [Label(  "Body")],
                    [Button(widgetId("anim/modal/ok"), "OK")],
                    closing = modalClosing)

proc panelY(ui: WidgetUi): float32 =
  widgetBounds(widgetId("anim/modal/panel")).get.y

proc advanceUntilClosed(ui: var WidgetUi; cap = 40): int =
  result = 0
  while closedCount == 0 and result < cap:
    clockNs += StepNs
    discard ui.frame(modalPage)
    inc result
    if closedCount > 0: modalShown = false

suite "modal fade":
  setup:
    clockNs = 0
    modalShown = false
    modalClosing = false
    closedCount = 0
    dismissedCount = 0

  test "entrance fade replays on every reopen":
    var ui = fresh()
    modalShown = true
    discard ui.frame(modalPage)               # dt 0: fade still at 0
    let firstY = ui.panelY
    ui.advance(modalPage, 20)
    let settledY = ui.panelY
    check abs((firstY - settledY) - 12'f32) < 0.01'f32
    modalShown = false                        # stop calling: instant close
    discard ui.frame(modalPage)
    check widgetBounds(widgetId("anim/modal/panel")).isNone
    modalShown = true
    discard ui.frame(modalPage)               # dt 0 again
    check abs((ui.panelY - settledY) - 12'f32) < 0.01'f32
    ui.advance(modalPage, 20)
    check ui.panelY == settledY

  test "closing fades out, slides down and emits DialogClosed once":
    var ui = fresh()
    modalShown = true
    discard ui.frame(modalPage)
    ui.advance(modalPage, 20)
    let settledY = ui.panelY
    modalClosing = true
    invalidateAll()   # external toggle == a watched change for the caller
    ui.advance(modalPage, 4)
    check widgetBounds(widgetId("anim/modal/panel")).isSome
    check ui.panelY > settledY + 3'f32        # sliding back down
    check dismissedCount == 0                 # closing is not a dismissal
    discard ui.advanceUntilClosed()
    check closedCount == 1
    discard ui.frame(modalPage)               # caller stopped calling
    check closedCount == 1
    check widgetBounds(widgetId("anim/modal/panel")).isNone

  test "reopening mid-exit reverses the fade without DialogClosed":
    var ui = fresh()
    modalShown = true
    discard ui.frame(modalPage)
    ui.advance(modalPage, 20)
    let settledY = ui.panelY
    modalClosing = true
    invalidateAll()
    ui.advance(modalPage, 3)
    check ui.panelY > settledY
    modalClosing = false
    invalidateAll()
    ui.advance(modalPage, 20)
    check ui.panelY == settledY
    check closedCount == 0

  test "disabled animations snap the exit closed in one frame":
    var ui = fresh()
    ui.gui.setAnimationsEnabled(false)
    modalShown = true
    discard ui.frame(modalPage)
    modalClosing = true
    invalidateAll()
    discard ui.frame(modalPage)
    check closedCount == 1

# ------------------------------------------------------------- carets

var fieldText = "one\ntwo\nthree"

proc fieldPage(): WidgetNode =
  row([MultilineField(widgetId("field"), fieldText, "Type", width = 300,
                      rows = 3, maxLines = 3)], align = AlignStart)

proc editOf(ui: WidgetUi): EditState =
  edits.getOrDefault(widgetId("field"))

suite "text field caret":
  setup:
    clockNs = 0
    fieldText = "one\ntwo\nthree"

  test "caret glides to its new spot and grows in":
    # Headless suites run without a font, so text widths measure 0;
    # assert on the line axis, which is font-independent.
    var ui = fresh()
    discard ui.frame(fieldPage)
    let bounds = widgetBounds(widgetId("field")).get
    let point = bounds.xy + bounds.wh * 0.5'f32
    discard ui.frame(WidgetInput(pointer: point, pressed: some(point),
      held: true), fieldPage)
    discard ui.frame(WidgetInput(pointer: point), fieldPage)
    ui.advance(fieldPage, 60)
    var edit = ui.editOf()
    check edit.caretAnimInit
    check edit.caretPos.value == edit.caretPos.target
    check edit.caretGrow.value == 1'f32
    check edit.caretPos.value.y > 20'f32 and edit.caretPos.value.y < 34'f32
    # (click landed on the middle line; Up moves to the first line)
    discard ui.frame(WidgetInput(pointer: point,
      keys: @[Up()]), fieldPage)
    edit = ui.editOf()
    check edit.caretPos.target.y < 10'f32     # logical caret up...
    check edit.caretPos.value.y > 20'f32      # ...but still gliding
    check edit.caretGrow.value == 1'f32       # no pop yet: not arrived
    var guard = 0
    while not ui.editOf().caretPos.settled and guard < 90:
      clockNs += StepNs
      discard ui.frame(fieldPage)
      inc guard
    check guard < 90
    check ui.editOf().caretGrow.value == 1'f32  # no pop on arrival
    ui.advance(fieldPage, 60)
    edit = ui.editOf()
    check edit.caretPos.value == edit.caretPos.target
    check edit.caretGrow.value == 1'f32 and edit.caretGrow.settled

var treeState: TreeEditorState

proc treePage(): WidgetNode =
  TreeEditor(widgetId("tree"), treeState, width = 640, height = 260)

proc rectsBox(rs: seq[Rect]): Rect =
  ## Union box of morph rects (outline space), for assertions.
  if rs.len == 0: return rect(0, 0, 0, 0)
  var x0 = rs[0].x
  var y0 = rs[0].y
  var x1 = rs[0].x + rs[0].w
  var y1 = rs[0].y + rs[0].h
  for r in rs:
    x0 = min(x0, r.x); y0 = min(y0, r.y)
    x1 = max(x1, r.x + r.w); y1 = max(y1, r.y + r.h)
  rect(x0, y0, x1 - x0, y1 - y0)

suite "tree editor pill and caret":
  setup:
    clockNs = 0
    registerVendoredDrivers()
    let d = driverForPath("a.md")
    let r = tryTreeEditor(d, "a.md", "# Title\n\nHello world\n\n- one\n",
      defaultCodecLimits())
    doAssert r.ok, r.message
    treeState = r.state

  test "highlighting a new node morphs the pill to its box":
    var ui = fresh()
    discard ui.frame(treePage)
    let bounds = widgetBounds(widgetId("tree")).get
    let point = bounds.xy + bounds.wh * 0.5'f32
    discard ui.frame(WidgetInput(pointer: point, pressed: some(point),
      held: true), treePage)
    discard ui.frame(WidgetInput(pointer: point), treePage)
    check treeState.gotoRenderedPoint(2, 0)   # caret in "Hello world"
    ui.advance(treePage, 130)
    check treeState.pillMorph.settled and treeState.pillCurRects == treeState.pillToRects
    check treeState.caretPosAnim.value == treeState.caretPosAnim.target
    check treeState.caretGrowAnim.value == 1'f32
    let leafBox = rectsBox(treeState.pillToRects)
    # Headless suites have no font, so segment widths measure 0;
    # assert on the box's height/position, which are font-free.
    # Alt+Up twice: paragraph, then the whole document - a new,
    # much taller highlight the pill must morph to.
    discard ui.frame(WidgetInput(pointer: point,
      keys: @[Up(alt: true)]), treePage)
    # (no pulse assertion here: headless, the paragraph box equals
    # the leaf box, so the morph target is unchanged there)
    discard ui.frame(WidgetInput(pointer: point,
      keys: @[Up(alt: true)]), treePage)
    check rectsBox(treeState.pillToRects).h > leafBox.h * 2
    check rectsBox(treeState.pillCurRects).h < rectsBox(treeState.pillToRects).h
    var guard = 0
    while not treeState.pillMorph.settled and guard < 300:
      clockNs += StepNs
      discard ui.frame(treePage)
      inc guard
    check guard < 300
    ui.advance(treePage, 130)
    check treeState.pillMorph.settled and treeState.pillCurRects == treeState.pillToRects
    # Esc drops the selection: pill morphs back to the leaf.
    discard ui.frame(WidgetInput(pointer: point,
      keys: @[Escape()]), treePage)
    ui.advance(treePage, 130)
    check treeState.pillMorph.settled and treeState.pillCurRects == treeState.pillToRects
    check rectsBox(treeState.pillToRects).h <= leafBox.h + 1'f32

  test "pill wraps the final closing paren of a proc":
    # Regression: bridge compound spans end at their last child, so
    # the rendered closers (`])` of a trailing call) fell outside
    # the pill on the node's final line. Needs real font widths.
    doAssert fileExists("assets/fonts/inter/Inter-Regular.ttf")
    var ui = fresh()
    ui.font = loadWidgetFontData(nil,
      readFile("assets/fonts/inter/Inter-Regular.ttf"),
      [readFile("assets/fonts/dejavu/DejaVuSans-Symbols.ttf")])
    let srcText = "proc load(n: Notepad) =\n" &
      "  discard notepad.loadFrom(args[0])\n"
    let built = tryTreeEditor(driverForPath("x.nim"), "x.nim", srcText,
      defaultCodecLimits())
    doAssert built.ok, built.message
    treeState = built.state
    discard ui.frame(treePage)
    let bounds = widgetBounds(widgetId("tree")).get
    let point = bounds.xy + bounds.wh * 0.5'f32
    discard ui.frame(WidgetInput(pointer: point, pressed: some(point),
      held: true), treePage)
    discard ui.frame(WidgetInput(pointer: point), treePage)
    check treeState.gotoRenderedPoint(0, 1)
    discard ui.frame(WidgetInput(pointer: point,
      keys: @[Up(alt: true)]), treePage)
    discard ui.frame(treePage)
    check treeState.caretState.selected
    check cursorSummary(treeState).find(":proc") >= 0
    let lastLine = srcText.splitLines()[1]
    let expectedRight = 10'f32 + textWidth(lastLine, 16) + 6'f32
    let box = rectsBox(treeState.pillToRects)
    check abs((box.x + box.w + 6'f32) - expectedRight) < 0.6'f32
suite "layout anchored transitions":
  test "the highlight resizes, retargets from the visible rectangle, and settles":
    var layout: LayoutState
    let track = widgetId("track")
    let a = widgetId("track/a")
    let b = widgetId("track/b")
    let c = widgetId("track/c")
    layout.setResolved(track, rect(25, 10, 250, 24))
    layout.setResolved(a, rect(25, 10, 50, 24))
    layout.setResolved(b, rect(77, 10, 100, 24))
    layout.setResolved(c, rect(179, 10, 60, 24))
    var channels: AnimationChannels
    let tick = AnimationFrame(enabled: true, dt: 0.1)
    let slide = tween(0.2, EaseLinear)
    check channels.sampleBounds(track, a, layout, slide, tick).isNone
    check channels.sampleBounds(track, b, layout, slide, tick).get == rect(0, 0, 50, 24)
    let midway = channels.sampleBounds(track, b, layout, slide, tick).get
    check midway == rect(26, 0, 75, 24)
    check channels.sampleBounds(track, c, layout, slide, tick).get == midway
    check channels.sampleBounds(track, c, layout, slide, tick).get == rect(90, 0, 67.5, 24)
    check channels.sampleBounds(track, c, layout, slide, tick).isNone
    layout.setResolved(c, rect(179, 10, 90, 24))
    check channels.sampleBounds(track, c, layout, slide, tick).isNone
    check channels.sampleBounds(track, a, layout, slide, tick).get == rect(154, 0, 90, 24)
    check channels.sampleBounds(track, a, layout, slide, AnimationFrame()).isNone
    check channels.sampleBounds(track, a, layout, slide, tick).isNone
    check channels.sampleBounds(track, WidgetId(), layout, slide, tick).isNone
    check channels.sampleBounds(track, b, layout, slide, tick).isNone

suite "toast fade":
  test "a settled toast wakes in time to start its exit fade":
    var ui = fresh()
    ui.gui.setAnimationSpeed(2)
    let now = getMonoTime()
    let expires = now + initDuration(seconds = 10)
    ui.toasts.add ToastNote(message: "Saved", born: now - initDuration(seconds = 1),
      until: expires)
    clockNs = now.ticks
    proc page(): WidgetNode =
      var context = currentUi()
      context.buildWidgetPopups()
      Label("Page")
    discard ui.frame(page)
    let untilWake = expires.ticks - ui.gui.nextWake().get
    check abs(untilWake - 150_000_000'i64) <= 1000
