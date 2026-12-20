import std/[algorithm, hashes, monotimes, options, os, sequtils, sets, strutils, tables, times]
import ./animation
import ./drawQueue
import ./runtime/[clock, damage, interest, refresh, regions, schedule, spatial]

export drawQueue, clock, refresh, regions, interest
export damage.Damage, damage.intersects

type
  DebugFlash* = object
    area*: Rect
    reason*: DirtyReason
    solo*: bool
    at*: int64
    name*: string

  FrameRecord* = object
    frame*: int
    at*: int64
    work*: int64
    runs*, skips*, solo*, relayouts*, freed*: int
    damage*: seq[Rect]
    full*: bool
    reasons*: set[DirtyReason]

  RegionEntry* = object
    slot*: int
    run*: bool

  RouteInput* = object
    pointer*: Vec2
    pressed*: Option[Vec2]
    pointerReleased*: Option[Vec2]
    buttonPressed*: Option[Vec2] ## any button down this frame
    buttonReleased*: Option[Vec2] ## any button up this frame
    held*: bool
    wheel*: bool
    wheelDelta*: Vec2
    keys*: int
    text*: bool
    focusBefore*: WidgetId

  Runtime* = object
    layout*: LayoutState
    regions: seq[Region]
    free: seq[int]
    index: Table[WidgetId, int]
    current: int
    clock*: FrameClock
    schedule: Schedule
    grid: SpatialGrid
    damage, externalDamage: Damage
    owners: Table[WidgetId, int]
    focusOwner: Table[WidgetId, int]
    pendingIslands: seq[int]
    layerOwners: seq[int]
    floating: seq[int]
    layered: seq[int]
    pressAny, heldAny, keysAny, textAny: seq[int]
    focusWatch: Table[WidgetId, seq[int]]
    signal*: Signal
    gridDirty: seq[int]
    afterFrame: seq[int]
    carry: seq[tuple[slot: int, reason: DirtyReason]]
    focusAtStart: WidgetId
    nextWanted: bool
    presentWanted: bool
    settle: seq[int]
    redraws: seq[int]
    layerOrder: int
    wanted: bool
    continuous: int
    pointer: Vec2
    hasPointer: bool
    heldCursor: CursorKind
    cursorHeld: bool
    held: bool
    rootBounds: Rect
    metricsKey: tuple[viewport: Rect, fontSize: float32]
    remeasure: bool
    fontChanged: bool
    canvasScale*: float32
    barPanel*, barBorder*: Color
    wheelEaten*: bool
    lastPaintFull*: bool
    lastDamage*: seq[Rect]
    lastDamageFull*: bool
    soloRan: bool
    rootFinished: bool
    background*: Option[Color]
    stats*: RuntimeStats
    debug*: bool
    flashes*: seq[DebugFlash]
    records*: seq[FrameRecord]
    ranNow: seq[tuple[slot: int, reason: DirtyReason, solo: bool]]
    workStart: int64
    animSpeedSetting: float32
    animDisabled: bool
    animReady: bool

  RuntimeStats* = object
    runs*, skips*, solo*, relayouts*, replaced*, freed*: int

const RootSlot = 0

proc rootId(): WidgetId = widgetId("ellipse/root")

proc ensureRoot(rt: var Runtime) =
  if rt.regions.len > 0: return
  rt.regions.add Region(id: rootId(), live: true, parent: -1, dirty: true, ran: -1,
    visited: -1, anchor: rootId())
  rt.index[rootId()] = RootSlot
  rt.current = -1
  rt.signal = Signal()

func frame*(rt: Runtime): int = rt.clock.frame

func frameTime*(rt: Runtime): int64 = rt.clock.now

func frameDelta*(rt: Runtime): int64 = rt.clock.delta

func regionCount*(rt: Runtime): int = rt.index.len

func building*(rt: Runtime): bool = rt.current >= 0

func currentRegion*(rt: Runtime): WidgetId =
  if rt.current >= 0: rt.regions[rt.current].id else: WidgetId()

proc slotOf(rt: Runtime; id: WidgetId): int = rt.index.getOrDefault(id, -1)

proc byDepth(rt: Runtime; slots: openArray[int]; deepest = false): seq[int] =
  var keyed = newSeq[(int, int)](slots.len)
  for i, slot in slots:
    let depth = rt.regions[slot].depth
    keyed[i] = ((if deepest: -depth else: depth), slot)
  keyed.sort()
  for entry in keyed: result.add entry[1]

proc markDirty*(rt: var Runtime; slot: int; reason = Invalidated) =
  if slot < 0 or slot >= rt.regions.len or not rt.regions[slot].live: return
  rt.wanted = true
  if not rt.regions[slot].dirty: rt.regions[slot].reason = reason
  rt.regions[slot].dirty = true
  if rt.current >= 0 and rt.regions[slot].visited == rt.frame and
      not rt.regions[slot].running and rt.regions[slot].ran != rt.frame:
    rt.carry.add (slot, reason)
    rt.nextWanted = true
  var at = slot
  while at > RootSlot and not rt.regions[at].island:
    at = rt.regions[at].parent
    rt.regions[at].pending = true
  let root = max(at, RootSlot)
  if root != RootSlot and root notin rt.pendingIslands:
    rt.pendingIslands.add root

proc takeSignal*(rt: var Runtime) =
  if rt.signal == nil or rt.signal.dirty.len == 0: return
  let ids = move rt.signal.dirty
  rt.signal.dirty = @[]
  for id in ids:
    let slot = rt.slotOf(id)
    if slot < 0 or not rt.regions[slot].live or slot == rt.current: continue
    if rt.regions[slot].running:
      if slot notin rt.afterFrame: rt.afterFrame.add slot
      rt.nextWanted = true
    else:
      rt.markDirty(slot, Invalidated)

proc invalidate*(rt: var Runtime; id: WidgetId) =
  rt.ensureRoot()
  rt.markDirty(rt.slotOf(id))

proc invalidateAll*(rt: var Runtime) =
  rt.ensureRoot()
  for slot in 1 ..< rt.regions.len:
    if rt.regions[slot].live: rt.markDirty(slot)
  rt.wanted = true

proc invalidateLayerOwner*(rt: var Runtime; key: WidgetId) =
  for slot in rt.layerOwners:
    for layer in rt.regions[slot].layers:
      if layer.spec.key == key:
        rt.markDirty(slot)
        return

proc requestFrame*(rt: var Runtime) =
  rt.wanted = true
  rt.nextWanted = true
  rt.presentWanted = true

proc takePresent*(rt: var Runtime): bool =
  result = rt.presentWanted or rt.continuous > 0
  rt.presentWanted = false

proc toggle(list: var seq[int]; slot: int; on: bool) =
  let at = list.find(slot)
  if on and at < 0: list.add slot
  elif not on and at >= 0: list.del(at)

proc reschedule(rt: var Runtime; slot: int) =
  template region: untyped = rt.regions[slot]
  inc region.stamp
  let cadence = region.policy.cadence
  let continuous = cadence.continuous
  if continuous != region.continuous:
    region.continuous = continuous
    rt.continuous += (if continuous: 1 else: -1)
  region.scheduled = 0
  var due = 0'i64
  if cadence.interval > 0:
    due = rt.clock.gridAfter(cadence.interval, cadence.wall)
  if cadence.frames > 0:
    let byFrames = rt.clock.gridAfter(cadence.frames.int64 * rt.clock.period, false)
    due = if due == 0: byFrames else: min(due, byFrames)
  if due > 0:
    region.scheduled = due
    rt.schedule.add(due, slot, region.stamp)

proc wakeAt*(rt: var Runtime; time: int64) =
  rt.ensureRoot()
  let slot = max(rt.current, RootSlot)
  rt.schedule.add(time, -1 - slot, 0)

proc wakeAt*(rt: var Runtime; time: MonoTime) = rt.wakeAt(time.ticks)

proc wakeIn*(rt: var Runtime; delay: Duration) =
  rt.clock.start()
  rt.wakeAt(rt.clock.now + delay.inNanoseconds)

proc ensureAnimConfig(rt: var Runtime) =
  ## env defaults (ELLIPSE_ANIM_SPEED / ELLIPSE_NO_ANIMATION), read once on
  ## first use - zero Runtime = speed 1, animations on
  if rt.animReady: return
  rt.animReady = true
  if getEnv("ELLIPSE_NO_ANIMATION") in ["1", "true", "yes", "on"]:
    rt.animDisabled = true
  let raw = getEnv("ELLIPSE_ANIM_SPEED")
  if raw.len > 0:
    try:
      let v = parseFloat(raw)
      if v <= 0: rt.animDisabled = true
      else: rt.animSpeedSetting = clamp(v.float32, 0.05'f32, 8'f32)
    except ValueError:
      discard

proc animationSpeed*(rt: var Runtime): float32 =
  rt.ensureAnimConfig()
  if rt.animSpeedSetting > 0: rt.animSpeedSetting else: 1'f32

proc animationsEnabled*(rt: var Runtime): bool =
  rt.ensureAnimConfig()
  not rt.animDisabled

proc setAnimationSpeed*(rt: var Runtime; speed: float32) =
  ## 2 = twice as fast. 0 or less disables - values snap to target
  rt.ensureAnimConfig()
  if speed <= 0:
    rt.animDisabled = true
  else:
    rt.animDisabled = false
    rt.animSpeedSetting = clamp(speed, 0.05'f32, 8'f32)

proc setAnimationsEnabled*(rt: var Runtime; on: bool) =
  rt.ensureAnimConfig()
  rt.animDisabled = not on

proc animationDt*(rt: var Runtime): float32 =
  ## 0 when disabled - values snap instead
  rt.ensureAnimConfig()
  if rt.animDisabled: return 0
  rt.animationSpeed * (rt.clock.delta.float32 / 1e9'f32)

proc wakeNextFrame*(rt: var Runtime) =
  ## one more run next tick, then sleep again - how animating widgets get
  ## frames without going continuous
  rt.ensureRoot()
  rt.clock.start()
  let period = if rt.clock.period > 0: rt.clock.period else: DefaultPeriod
  rt.wakeAt(rt.clock.now + period)

proc liveDeadline(rt: Runtime; deadline: Deadline): bool =
  if deadline.slot < 0:
    let slot = -1 - deadline.slot
    slot < rt.regions.len and rt.regions[slot].live
  else:
    deadline.slot < rt.regions.len and rt.regions[deadline.slot].live and
      rt.regions[deadline.slot].stamp == deadline.stamp

proc nextWake*(rt: var Runtime): Option[int64] =
  while rt.schedule.len > 0 and not rt.liveDeadline(rt.schedule.peek):
    discard rt.schedule.pop()
  if rt.schedule.len > 0: some(rt.schedule.peek.due) else: none(int64)

proc frameWanted*(rt: var Runtime; now: int64): bool =
  if rt.regions.len == 0: return true
  rt.takeSignal()
  if rt.wanted or rt.continuous > 0 or rt.settle.len > 0 or rt.pendingIslands.len > 0:
    return true
  let next = rt.nextWake()
  next.isSome and next.get <= now

proc frameWanted*(rt: var Runtime): bool = rt.frameWanted(rt.clock.read())

proc popDeadlines(rt: var Runtime) =
  let now = rt.clock.now
  var popped = 0
  while rt.schedule.len > 0 and rt.schedule.peek.due <= now:
    let deadline = rt.schedule.pop()
    inc popped
    if not rt.liveDeadline(deadline): continue
    if deadline.slot < 0:
      rt.markDirty(-1 - deadline.slot, TimerTick)
    else:
      rt.regions[deadline.slot].scheduled = 0
      rt.markDirty(deadline.slot, TimerTick)
  if rt.schedule.len > 64 and rt.schedule.len > 4 * rt.index.len:
    var stamps = newSeq[tuple[live: bool, stamp: uint32]](rt.regions.len)
    for slot, region in rt.regions: stamps[slot] = (region.live, region.stamp)
    rt.schedule.compact(proc(deadline: Deadline): bool =
      if deadline.slot < 0:
        let slot = -1 - deadline.slot
        slot < stamps.len and stamps[slot].live
      else:
        deadline.slot < stamps.len and stamps[deadline.slot].live and
          stamps[deadline.slot].stamp == deadline.stamp)

proc unregisterInterests(rt: var Runtime; slot: int) =
  rt.pressAny.toggle(slot, false)
  rt.heldAny.toggle(slot, false)
  rt.keysAny.toggle(slot, false)
  rt.textAny.toggle(slot, false)
  for entry in rt.regions[slot].interests:
    if entry.kind == FocusBox:
      if entry.id in rt.focusWatch:
        rt.focusWatch[entry.id].toggle(slot, false)
        if rt.focusWatch[entry.id].len == 0: rt.focusWatch.del(entry.id)


proc registerInterests(rt: var Runtime; slot: int) =
  for entry in rt.regions[slot].interests:
    case entry.kind
    of PressAny: rt.pressAny.toggle(slot, true)
    of HeldAny: rt.heldAny.toggle(slot, true)
    of KeysAny: rt.keysAny.toggle(slot, true)
    of TextAny: rt.textAny.toggle(slot, true)
    of FocusBox: rt.focusWatch.mgetOrPut(entry.id, @[]).toggle(slot, true)
    else: discard
  if slot notin rt.gridDirty: rt.gridDirty.add slot

proc drain(rt: var Runtime) =
  rt.takeSignal()

proc note*(rt: var Runtime; kind: InterestKind; id = WidgetId(); key = 0) =
  if rt.current < 0 or rt.current >= rt.regions.len: return
  template interests: untyped = rt.regions[rt.current].interests
  for entry in interests:
    if entry == (kind, id, key): return
  interests.add (kind, id, key)

proc contextWrite*(rt: var Runtime; key: int) =
  for slot in 0 ..< rt.regions.len:
    if not rt.regions[slot].live or slot == rt.current: continue
    for entry in rt.regions[slot].interests:
      if entry.kind == ContextRead and entry.key == key:
        rt.markDirty(slot, Invalidated)
        break

proc forgetBoxes(rt: var Runtime; slot: int) =
  for entry in rt.regions[slot].boxes:
    if rt.owners.getOrDefault(entry.id, -1) == slot:
      rt.owners.del(entry.id)
      rt.layout.dropResolved(entry.id)
  rt.regions[slot].boxes.setLen(0)

proc release(rt: var Runtime; slot: int) =
  if not rt.regions[slot].live: return
  for child in rt.regions[slot].children:
    if rt.regions[child].live and rt.regions[child].parent == slot:
      rt.release(child)
  template region: untyped = rt.regions[slot]
  if region.hasSubtree: rt.damage.add region.subtree
  rt.forgetBoxes(slot)
  for stop in region.focus:
    if rt.focusOwner.getOrDefault(stop.id, -1) == slot:
      rt.focusOwner.del(stop.id)
  rt.grid.remove(slot)
  rt.unregisterInterests(slot)
  rt.layerOwners.toggle(slot, false)
  rt.floating.toggle(slot, false)
  rt.layered.toggle(slot, false)
  if region.continuous: dec rt.continuous
  if rt.index.getOrDefault(region.id, -1) == slot: rt.index.del(region.id)
  let stamp = region.stamp + 1
  region = Region(stamp: stamp, parent: -1, ran: -1, visited: -1)
  rt.free.add slot
  inc rt.stats.freed

proc allocate(rt: var Runtime; id: WidgetId; parent: int): int =
  if rt.free.len > 0:
    result = rt.free.pop()
    let stamp = rt.regions[result].stamp
    rt.regions[result] = Region(stamp: stamp)
  else:
    result = rt.regions.len
    rt.regions.add Region()
  rt.regions[result].id = id
  rt.regions[result].live = true
  rt.regions[result].parent = parent
  rt.regions[result].depth = rt.regions[parent].depth + 1
  rt.regions[result].dirty = true
  rt.regions[result].ran = -1
  rt.regions[result].visited = -1
  rt.index[id] = result

proc attributeEvents(rt: var Runtime; slot: int) =
  if slot <= RootSlot or slot >= rt.regions.len: return
  template region: untyped = rt.regions[slot]
  if region.parent >= 0 and rt.layout.eventsHandledSince(region.eventMark):
    let parent = region.parent
    if rt.regions[parent].running: rt.regions[parent].forcing = true
    if parent != RootSlot and parent notin rt.afterFrame: rt.afterFrame.add parent
    rt.nextWanted = true
  region.eventMark = rt.layout.eventMark

proc startRun(rt: var Runtime; slot: int) =
  rt.drain()
  if rt.current >= 0: rt.attributeEvents(rt.current)
  template region: untyped = rt.regions[slot]
  region.running = true
  region.returnTo = rt.current
  region.savedScope = rt.layout.idScope
  rt.layout.setIdScope(if slot == RootSlot: "" else: scopeOf(region.id))
  region.focusMark = rt.layout.focusMark
  if not region.recorded:
    region.previous = region.segment.takePlacements()
    region.recorded = true
  region.segment.clear()
  region.layers.setLen(0)
  region.visiting.setLen(0)
  region.widgetCounts.setLen(0)
  region.eventMark = rt.layout.eventMark
  rt.unregisterInterests(slot)
  region.interests.setLen(0)
  rt.current = slot

proc patchParent(rt: var Runtime; slot: int; previousAnchor: WidgetId)
proc descends(rt: Runtime; slot, ancestor: int): bool

proc collectChildren(rt: var Runtime; slot: int) =
  let visiting = rt.regions[slot].visiting
  var orderChanged = visiting.len != rt.regions[slot].children.len
  for i, child in rt.regions[slot].children:
    if not orderChanged and visiting[i] != child: orderChanged = true
    if rt.regions[child].live and rt.regions[child].parent == slot and
        rt.regions[child].visited != rt.frame:
      rt.release(child)
  if orderChanged:
    for child in visiting:
      if rt.regions[child].hasSubtree: rt.damage.add rt.regions[child].subtree
  rt.regions[slot].children = visiting

proc measureRegion(rt: var Runtime; slot: int) =
  template region: untyped = rt.regions[slot]
  let viewport = if region.hosted: region.hostViewport else: rt.layout.viewport
  let size = region.memo.measureInto(region.content, viewport, rt.layout.fontSize)
  region.measured = true
  region.measuredAt = rt.frame
  let shape = region.content.nodeShape
  region.ovModeY = computedOverflow(shape.overflowX, shape.overflowY).y
  if region.hosted:
    let placeholder = box(region.id, region.hostWidth, region.hostHeight,
                          region.id).withSizing(region.hostGrow,
                            region.hostShrink, region.hostLimits)
    region.boxContent = false
    region.inset = (0'f32, 0'f32, 0'f32, 0'f32)
    region.anchor = region.id
    region.changedShape = region.placeholder.isEmpty or
      placeholder.nodeShape != region.placeholder.nodeShape
    region.size = size
    region.placeholder = placeholder
    return
  if region.scrolled and not region.filling:
    let width = if region.viewport.w > 0: region.viewport.w else: size.width
    let limits = if shape.limits.min.isAutomatic:
                   SizeLimits(min: px(0), max: shape.limits.max)
                 else: shape.limits
    let placeholder = box(region.id, px(width), px(region.viewport.h),
      region.id).withSizing(shape.grow, shape.shrink, limits)
    region.boxContent = false
    region.inset = (0'f32, 0'f32, 0'f32, 0'f32)
    region.anchor = region.id
    region.changedShape = region.placeholder.isEmpty or
      placeholder.nodeShape != region.placeholder.nodeShape
    region.size = size
    region.placeholder = placeholder
    return
  if region.ovModeY in {OvAuto, OvScroll, OvHidden} and not shape.isBox:
    ## CSS overflow on the content root: filling scroll container.
    ## The viewport syncs from placed bounds in layoutRegion; the
    ## placeholder is the parent-allocated box, content scrolls inside
    region.scrolled = true
    region.filling = true
    region.boxContent = false
    region.inset = shape.padding.insetPixels(viewport, rt.layout.fontSize)
    let placeholder = placeholderFor(region.id, region.content, size,
      intrinsicOf(region.memo), region.inset)
    region.anchor = region.id
    region.changedShape = region.placeholder.isEmpty or size != region.size or
      placeholder.nodeShape != region.placeholder.nodeShape
    region.size = size
    region.placeholder = placeholder
    return
  region.boxContent = shape.isBox
  region.inset = if shape.isBox: (0'f32, 0'f32, 0'f32, 0'f32)
                 else: shape.padding.insetPixels(viewport, rt.layout.fontSize)
  let placeholder = if shape.isBox: region.content
                    else: placeholderFor(region.id, region.content, size,
                      intrinsicOf(region.memo), region.inset)
  region.anchor = if shape.isBox: region.content.id else: region.id
  region.changedShape = region.placeholder.isEmpty or size != region.size or
    placeholder.nodeShape != region.placeholder.nodeShape
  region.size = size
  region.placeholder = placeholder

func fillTrack(bounds: Rect): Rect =
  rect(bounds.x + bounds.w - 9, bounds.y, 9'f32, bounds.h)

proc paintFillBar(artist: Artist2D; bounds: Rect; state: BarState) =
  if state.page <= 0 or bounds.w <= 9 or bounds.h <= 0: return
  let track = fillTrack(bounds)
  if state.content <= state.page:
    if state.scrollAlways:
      artist.fillRoundedRect(track, 4, state.border)
    return
  artist.fillRoundedRect(track, 4, state.panel)
  let thumb = min(bounds.h, max(20'f32, bounds.h * state.page / state.content))
  let offset = (bounds.h - thumb) *
    clamp(state.offset / (state.content - state.page), 0'f32, 1'f32)
  artist.fillRoundedRect(rect(track.x, track.y + offset, track.w, thumb), 4,
    state.border)

proc finishRun(rt: var Runtime; slot: int; content: sink LayoutNode[WidgetId]) =
  rt.drain()
  template region: untyped = rt.regions[slot]
  rt.current = region.returnTo
  rt.layout.setIdScope(region.savedScope)
  region.running = false
  for stop in region.focus:
    if rt.focusOwner.getOrDefault(stop.id, -1) == slot:
      rt.focusOwner.del(stop.id)
  region.focus = rt.layout.focusSince(region.focusMark)
  for stop in region.focus:
    let owner = rt.focusOwner.getOrDefault(stop.id, -1)
    if owner < 0 or owner >= rt.regions.len or not rt.regions[owner].live or
        not rt.descends(owner, slot):
      rt.focusOwner[stop.id] = slot
  rt.collectChildren(slot)
  rt.registerInterests(slot)
  rt.attributeEvents(slot)
  if region.parent >= 0 and rt.regions[region.parent].running:
    rt.regions[region.parent].eventMark = rt.layout.eventMark
  rt.layerOwners.toggle(slot, region.layers.len > 0)
  region.content = content
  region.ran = rt.frame
  region.dirty = false
  region.pending = false
  region.relayout = true
  region.redraw = true
  if slot notin rt.redraws: rt.redraws.add slot
  rt.reschedule(slot)
  inc rt.stats.runs
  if slot == RootSlot: return
  let previousAnchor = region.anchor
  rt.measureRegion(slot)
  if region.filling and region.ovModeY in {OvAuto, OvScroll}:
    if region.barState == nil: region.barState = BarState()
    let state = region.barState
    state.panel = rt.barPanel
    state.border = rt.barBorder
    state.scrollAlways = region.ovModeY == OvScroll
    state.offset = region.scrollSpring.shownOffset
    state.content = region.size.height
    state.page = region.bounds.h
    let bar = CustomDraw(signature: hash(0),
      paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
        paintFillBar(artist, bounds, state))
    region.segment.enqueue(region.id, bar)
    # the bar is drawn into this region's own bounds, not a box of its
    # own: declare its cursor here (finishRun runs outside a build, so
    # note() would hit the parent region)
    var barInterest = (kind: CursorBox, id: region.id, key: ord(ckNsResize))
    if barInterest notin region.interests: region.interests.add barInterest
  if region.changedShape and region.returnTo != region.parent:
    rt.patchParent(slot, previousAnchor)

proc abortRun*(rt: var Runtime; slot: int) =
  if slot < 0 or slot >= rt.regions.len or not rt.regions[slot].running: return
  rt.drain()
  template region: untyped = rt.regions[slot]
  rt.current = region.returnTo
  rt.layout.setIdScope(region.savedScope)
  region.running = false
  region.dirty = true
  rt.registerInterests(slot)

proc descends(rt: Runtime; slot, ancestor: int): bool =
  var at = rt.regions[slot].parent
  while at >= 0:
    if at == ancestor: return true
    at = rt.regions[at].parent

proc markLayoutPath(rt: var Runtime; slot: int) =
  var at = rt.regions[slot].parent
  while at >= 0 and not rt.regions[at].layoutBelow:
    rt.regions[at].layoutBelow = true
    at = rt.regions[at].parent

proc patchParent(rt: var Runtime; slot: int; previousAnchor: WidgetId) =
  var child = slot
  var anchor = previousAnchor
  while child > RootSlot:
    let parent = rt.regions[child].parent
    if parent < 0: return
    let id = anchor
    let replacement = rt.regions[child].placeholder
    var patched = rt.regions[parent].content.replacePlaceholder(id, replacement)
    if not patched:
      for layer in rt.regions[parent].layers.mitems:
        if layer.spec.node.replacePlaceholder(id, replacement):
          patched = true
          break
    if not patched: return
    rt.regions[parent].relayout = true
    rt.markLayoutPath(parent)
    if parent == RootSlot:
      discard rt.regions[RootSlot].memo.measureInto(rt.regions[RootSlot].content,
        rt.rootBounds, rt.layout.fontSize)
      return
    anchor = rt.regions[parent].anchor
    rt.measureRegion(parent)
    if not rt.regions[parent].changedShape: return
    child = parent

proc noteScroll(rt: var Runtime; slot: int) =
  template region: untyped = rt.regions[slot]
  let shown: tuple[offset, content, page: float32] =
    (region.scrollSpring.shownOffset, region.size.height, region.bounds.h)
  if shown == region.scrollShown: return
  region.scrollShown = shown
  if region.barState != nil:
    region.barState.offset = shown.offset
    region.barState.content = shown.content
    region.barState.page = shown.page
    # The cached draw command reads mutable bar state, so its placement
    # comparison won't detect a moving thumb.
    let track = fillTrack(region.bounds)
    rt.damage.add(if region.clipped: intersect(track, region.clip) else: track)
  for other in 0 ..< rt.regions.len:
    if not rt.regions[other].live or other == rt.current: continue
    for entry in rt.regions[other].interests:
      if entry.kind == ScrollRead and entry.id == region.id:
        rt.markDirty(other, Invalidated)
        break

proc setViewport*(rt: var Runtime; slot: int; size: tuple[w, h: float32]) =
  template region: untyped = rt.regions[slot]
  if region.scrolled and region.viewport == size: return
  region.scrolled = true
  region.viewport = size
  if not region.running and region.measured:
    rt.measureRegion(slot)
    region.relayout = true

proc setHostViewport*(rt: var Runtime; slot: int; viewport: Rect;
                          width = Length(); height = Length(); grow = 1'f32;
                          shrink = 1'f32; limits = SizeLimits()) =
  ## subtree thinks viewport is the window; clipped to its placeholder.
  ## layout syncs hostViewport to placed bounds + re-runs once after a
  ## move so viewport readers converge
  if slot < 0 or slot >= rt.regions.len: return
  template region: untyped = rt.regions[slot]
  let changed = not region.hosted or region.hostViewport != viewport or
    region.hostWidth != width or region.hostHeight != height or
    region.hostGrow != grow or region.hostShrink != shrink or
    region.hostLimits != limits
  if not changed: return
  region.hosted = true
  region.hostViewport = viewport
  region.hostWidth = width
  region.hostHeight = height
  region.hostGrow = grow
  region.hostShrink = shrink
  region.hostLimits = limits
  if not region.running and region.measured:
    rt.measureRegion(slot)
    region.relayout = true

func currentViewport*(rt: Runtime): Rect =
  if rt.current >= 0 and rt.current < rt.regions.len and
      rt.regions[rt.current].hosted:
    rt.regions[rt.current].hostViewport
  else:
    rt.layout.viewport

func scrollLimitOf(region: Region): float32 =
  if region.placed: max(0'f32, region.size.height - region.bounds.h)
  else: high(float32)

proc setScrollStep*(rt: var Runtime; id: WidgetId; step: float32) =
  let slot = rt.slotOf(id)
  if slot >= 0: rt.regions[slot].scrollStep = step

func hasScrollSpring*(rt: Runtime; id: WidgetId): bool =
  let slot = rt.slotOf(id)
  slot >= 0 and rt.regions[slot].scrollSpring.anim.initialized

func scrollTargetOf*(rt: Runtime; id: WidgetId): float32 =
  let slot = rt.slotOf(id)
  if slot < 0: 0'f32 else: rt.regions[slot].scrollSpring.target

func scrollSpringOf*(rt: Runtime; id: WidgetId): ScrollSpring =
  let slot = rt.slotOf(id)
  if slot < 0: ScrollSpring() else: rt.regions[slot].scrollSpring

proc scrollMetrics*(rt: Runtime; id: WidgetId): tuple[offset, content, page: float32] =
  ## offset is the live display offset (may overscroll past either end)
  let slot = rt.slotOf(id)
  if slot < 0 or not rt.regions[slot].scrolled: return
  let region = rt.regions[slot]
  (region.scrollSpring.shownOffset, region.size.height, region.bounds.h)

proc scrollTo*(rt: var Runtime; id: WidgetId; offset: float32) =
  ## snap display+destination (scrollbar drags, programmatic parking);
  ## wheel motion goes through the spring in routeFillBars instead
  let slot = rt.slotOf(id)
  if slot < 0 or not rt.regions[slot].scrolled: return
  template region: untyped = rt.regions[slot]
  region.scrollSpring.scrollSpringInit(region.scrollSpring.shownOffset)
  let limit = region.scrollLimitOf
  if region.scrollSpring.shownOffset == offset and
      region.scrollSpring.target == clamp(offset, 0'f32, limit):
    return
  region.scrollSpring.scrollSpringSnap(offset, limit)
  region.relayout = true
  rt.markLayoutPath(slot)
  rt.wanted = true

proc scrollWheelSlot(rt: var Runtime; slot: int; delta: float32): bool =
  template region: untyped = rt.regions[slot]
  region.scrollSpring.scrollSpringInit(region.scrollSpring.shownOffset)
  result = region.scrollSpring.scrollSpringWheel(delta, region.scrollLimitOf)
  if result: rt.wanted = true

proc stepScrolls(rt: var Runtime) =
  ## advance every live scroll spring one frame (in update, before
  ## layout, so boxes move this frame); wake again while any is moving
  var moving = false
  let enabled = rt.animationsEnabled()
  let dt = rt.animationDt()
  for slot in 1 ..< rt.regions.len:
    template region: untyped = rt.regions[slot]
    if not region.live or not region.scrolled: continue
    if not region.scrollSpring.anim.initialized: continue
    let limit = region.scrollLimitOf
    let was = region.scrollSpring.shownOffset
    if enabled:
      if region.scrollSpring.scrollSpringStep(dt, limit): moving = true
    else:
      region.scrollSpring.scrollSpringSnap(region.scrollSpring.target, limit)
    if region.scrollSpring.shownOffset != was:
      region.relayout = true
      rt.markLayoutPath(slot)
  if moving: rt.wakeNextFrame()

proc enterRegion*(rt: var Runtime; id: WidgetId; policy: Refresh; deps: Hash;
                  hasDeps: bool; island = false): RegionEntry =
  if rt.current < 0:
    raise newException(ValueError, "declare regions while building a GUI frame")
  if id == WidgetId():
    raise newException(ValueError, "regions require a widget ID")
  let parent = rt.current
  var slot = rt.slotOf(id)
  if slot >= 0 and (rt.regions[slot].visited == rt.frame or rt.regions[slot].running or
      slot == RootSlot):
    raise newException(ValueError, "duplicate region ID: " & id.widgetIdLabel)
  if slot >= 0 and rt.regions[slot].parent != parent:
    let previousParent = rt.regions[slot].parent
    if previousParent >= 0:
      rt.regions[previousParent].children.keepItIf(it != slot)
    rt.regions[slot].parent = parent
    rt.regions[slot].depth = rt.regions[parent].depth + 1
    rt.regions[slot].dirty = true
  if slot < 0:
    slot = rt.allocate(id, parent)
  template region: untyped = rt.regions[slot]
  region.visited = rt.frame
  rt.regions[parent].visiting.add slot
  rt.regions[parent].segment.addChild(slot)
  if region.policy != policy:
    region.policy = policy
    rt.reschedule(slot)
  region.island = island
  let depsChanged = hasDeps != region.hasDeps or deps != region.deps
  region.deps = deps
  region.hasDeps = hasDeps
  let forced = rt.regions[parent].forcing
  let run = region.ran < 0 or region.dirty or region.pending or forced or
    depsChanged or region.placeholder.isEmpty
  if run and region.ran != rt.frame:
    region.forcing = region.ran < 0 or region.dirty or forced or depsChanged or
      region.placeholder.isEmpty
    if rt.debug:
      let reason = if region.ran < 0: NewRegion
                   elif region.dirty: region.reason
                   elif depsChanged: DepsChanged
                   elif forced: ParentRan
                   else: Descendant
      rt.ranNow.add (slot, reason, false)
    rt.startRun(slot)
    return RegionEntry(slot: slot, run: true)
  rt.layout.appendFocus(region.focus)
  inc rt.stats.skips
  RegionEntry(slot: slot, run: false)

proc leaveRegion*(rt: var Runtime; entry: RegionEntry; content: sink LayoutNode[WidgetId]) =
  rt.finishRun(entry.slot, content)

func mixKey(a, b: uint64): uint64 =
  var z = (a xor b) + 0x9E3779B97F4A7C15'u64
  z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
  z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
  z xor (z shr 31)

proc enterWidget*(rt: var Runtime; label: string; name: uint32; id: WidgetId): RegionEntry =
  if rt.current < 0 or rt.regions.len == 0:
    return RegionEntry(slot: -1, run: true)
  let parent = rt.current
  var key: uint64
  if id != WidgetId():
    key = mixKey(eventIdentity(id), uint64(name))
  else:
    var occurrence = 0
    var found = false
    for entry in rt.regions[parent].widgetCounts.mitems:
      if entry.name == name:
        occurrence = entry.count
        inc entry.count
        found = true
        break
    if not found: rt.regions[parent].widgetCounts.add (name, 1)
    key = mixKey(mixKey(eventIdentity(rt.regions[parent].id), uint64(name)),
      uint64(occurrence))
  let regionId = automaticWidgetId(label, int(key shr 1))
  rt.enterRegion(regionId, onChange(), 0, true)

proc freshId*(rt: var Runtime; label: string): WidgetId =
  ## nth call with this label in a run gets same id every frame - placements key on it
  if rt.current < 0 or rt.regions.len == 0:
    raise newException(ValueError, "fresh IDs require a building GUI frame")
  let parent = rt.current
  let name = hash(label).uint32
  var occurrence = 0
  var found = false
  for entry in rt.regions[parent].widgetCounts.mitems:
    if entry.name == name:
      occurrence = entry.count
      inc entry.count
      found = true
      break
  if not found: rt.regions[parent].widgetCounts.add (name, 1)
  let key = mixKey(mixKey(eventIdentity(rt.regions[parent].id), uint64(name)),
    uint64(occurrence))
  automaticWidgetId(label, int(key shr 1))

proc leaveWidget*(rt: var Runtime; entry: RegionEntry;
                  content: sink LayoutNode[WidgetId]): LayoutNode[WidgetId] =
  if entry.slot < 0: return content
  rt.finishRun(entry.slot, content)
  rt.regions[entry.slot].placeholder

proc abortWidget*(rt: var Runtime; entry: RegionEntry) =
  if entry.slot >= 0: rt.abortRun(entry.slot)

proc placeholder*(rt: Runtime; entry: RegionEntry): LayoutNode[WidgetId] =
  rt.regions[entry.slot].placeholder

proc remeasureLayout(rt: var Runtime) =
  var slots: seq[int]
  for slot in 1 ..< rt.regions.len:
    if rt.regions[slot].live and rt.regions[slot].measured and
        rt.regions[slot].content.usesViewport:
      slots.add slot
  for slot in rt.byDepth(slots, deepest = true):
    if slot >= rt.regions.len or not rt.regions[slot].live: continue
    let previousAnchor = rt.regions[slot].anchor
    rt.measureRegion(slot)
    if rt.regions[slot].changedShape:
      rt.patchParent(slot, previousAnchor)

proc beginFrame*(rt: var Runtime; viewport: Rect; fontSize: float32) =
  rt.ensureRoot()
  rt.ensureAnimConfig()
  rt.clock.tick()
  rt.layout.beginFrame(viewport, fontSize)
  let key = (viewport, fontSize)
  let fontChanged = fontSize != rt.metricsKey.fontSize
  let viewportChanged = viewport != rt.metricsKey.viewport
  let oldViewport = rt.metricsKey.viewport
  rt.remeasure = fontChanged or viewportChanged
  rt.fontChanged = fontChanged
  rt.metricsKey = key
  rt.rootBounds = viewport
  rt.soloRan = false
  rt.rootFinished = false
  rt.focusAtStart = rt.layout.focusedId
  rt.popDeadlines()
  rt.workStart = monotonicNs()
  rt.stats = RuntimeStats()
  rt.ranNow.setLen(0)
  for slot in rt.settle:
    rt.markDirty(slot, Settled)
  rt.settle.setLen(0)
  for slot in rt.afterFrame:
    rt.markDirty(slot, DepsChanged)
  rt.afterFrame.setLen(0)
  let carried = move rt.carry
  rt.carry = @[]
  for entry in carried:
    if entry.slot < rt.regions.len and rt.regions[entry.slot].live and
        rt.regions[entry.slot].dirty:
      rt.markDirty(entry.slot, entry.reason)
  rt.takeSignal()
  if rt.continuous > 0:
    for slot in 1 ..< rt.regions.len:
      if rt.regions[slot].live and rt.regions[slot].continuous:
        rt.markDirty(slot, TimerTick)
  if fontChanged:
    rt.damage.addFull()
    for slot in 1 ..< rt.regions.len:
      if rt.regions[slot].live: rt.markDirty(slot, Resized)
  elif viewportChanged:
    if viewport.x != oldViewport.x or viewport.y != oldViewport.y:
      rt.damage.addFull()
    else:
      if viewport.w > oldViewport.w:
        rt.damage.add(rect(oldViewport.x + oldViewport.w, viewport.y,
          viewport.w - oldViewport.w, max(0'f32, oldViewport.h - 4)))
      if viewport.h > oldViewport.h:
        rt.damage.add(rect(viewport.x, oldViewport.y + oldViewport.h,
          viewport.w, viewport.h - oldViewport.h))
    rt.remeasureLayout()
    for slot in 1 ..< rt.regions.len:
      if not rt.regions[slot].live: continue
      for entry in rt.regions[slot].interests:
        if entry.kind == ViewportRead:
          rt.markDirty(slot, Resized)
          break
  rt.current = -1
  rt.regions[RootSlot].forcing = false
  rt.startRun(RootSlot)
  rt.regions[RootSlot].visited = rt.frame

proc paint*(rt: var Runtime; id: WidgetId; command: sink DrawCommand) =
  if rt.current < 0:
    raise newException(ValueError, "begin a GUI frame before building or rendering it")
  rt.regions[rt.current].segment.enqueue(id, command)

proc paint*(rt: var Runtime; bounds: Rect; command: sink DrawCommand) =
  if rt.current < 0:
    raise newException(ValueError, "begin a GUI frame before building or rendering it")
  rt.regions[rt.current].segment.enqueue(bounds, command)

proc paintAt*(rt: var Runtime; at: int; id: WidgetId; command: sink DrawCommand) =
  if rt.current < 0:
    raise newException(ValueError, "begin a GUI frame before building or rendering it")
  rt.regions[rt.current].segment.insert(at, id, command)

proc floatLayer*(rt: var Runtime; layer: sink LayerSpec[WidgetId]) =
  if rt.current < 0:
    raise newException(ValueError, "begin a GUI frame before building or rendering it")
  inc rt.layerOrder
  rt.regions[rt.current].layers.add RegionLayer(order: rt.layerOrder, spec: layer)

proc rootSegment*(rt: var Runtime): var DrawQueue = rt.regions[RootSlot].segment

proc finishRoot*(rt: var Runtime; tree: LayoutNode[WidgetId]; bounds: Rect) =
  if rt.rootFinished: return
  rt.rootFinished = true
  rt.rootBounds = bounds
  if rt.current != RootSlot:
    var at = rt.current
    while at >= 0 and at != RootSlot:
      rt.abortRun(at)
      at = rt.current
  rt.finishRun(RootSlot, tree)
  rt.layout.setMetrics(bounds, rt.layout.fontSize)
  discard rt.regions[RootSlot].memo.measureInto(rt.regions[RootSlot].content,
    bounds, rt.layout.fontSize)

proc spliceFocus(rt: var Runtime; slot: int; old: seq[FocusStop]) =
  let fresh = rt.regions[slot].focus
  var at = rt.regions[slot].parent
  while at >= 0:
    template stops: untyped = rt.regions[at].focus
    let start = if old.len > 0: stops.find(old[0]) else: -1
    if start >= 0:
      stops = stops[0 ..< start] & fresh & stops[min(start + old.len, stops.len) .. ^1]
    elif fresh.len > 0:
      stops.add fresh
    at = rt.regions[at].parent

proc soloIslands*(rt: var Runtime): seq[WidgetId] =
  let queue = rt.byDepth(rt.pendingIslands)
  rt.pendingIslands = @[]
  for slot in queue:
    if slot < rt.regions.len and rt.regions[slot].live and rt.regions[slot].island and
        rt.regions[slot].ran != rt.frame and (rt.regions[slot].dirty or rt.regions[slot].pending):
      result.add rt.regions[slot].id

func isLive*(rt: Runtime; id: WidgetId): bool = rt.slotOf(id) >= 0

proc beginSolo*(rt: var Runtime; id: WidgetId): RegionEntry =
  let slot = rt.slotOf(id)
  if slot < 0 or rt.regions[slot].ran == rt.frame or rt.current < 0:
    return RegionEntry(slot: slot, run: false)
  if rt.debug:
    rt.ranNow.add (slot, (if rt.regions[slot].dirty: rt.regions[slot].reason
                          elif rt.regions[slot].pending: Descendant
                          else: ParentRan), true)
  rt.regions[slot].soloFocus = rt.regions[slot].focus
  let resume = rt.current
  rt.regions[slot].forcing = true
  rt.startRun(slot)
  rt.regions[slot].returnTo = -1
  rt.regions[slot].parentRunning = resume
  RegionEntry(slot: slot, run: true)

proc endSolo*(rt: var Runtime; entry: RegionEntry; content: sink LayoutNode[WidgetId]) =
  let slot = entry.slot
  let mark = rt.regions[slot].focusMark
  let resume = rt.regions[slot].parentRunning
  rt.finishRun(slot, content)
  rt.current = resume
  let all = rt.layout.focusSince(0)
  rt.layout.setFocusOrder(all[0 ..< min(mark, all.len)])
  rt.spliceFocus(slot, rt.regions[slot].soloFocus)
  rt.soloRan = true
  inc rt.stats.solo

proc abortSolo*(rt: var Runtime; entry: RegionEntry) =
  if entry.slot < 0: return
  let resume = rt.regions[entry.slot].parentRunning
  rt.abortRun(entry.slot)
  rt.current = resume

proc placeBoxes(rt: var Runtime; slot: int; bounds: Rect): bool =
  template region: untyped = rt.regions[slot]
  var placement: LayoutPlacement[WidgetId]
  if slot == RootSlot:
    placement = region.memo.rootInto(region.content, bounds)
  else:
    if not region.measured or
        (rt.remeasure and region.measuredAt != rt.frame):
      rt.measureRegion(slot)
    if region.scrolled:
      ## display may overscroll past either bound (spring); hard-cap the
      ## placement shift so a wild kick can't fling content off-screen
      let shown = clamp(region.scrollSpring.shownOffset, -bounds.h, region.size.height)
      let reserve = if region.filling and region.barShown: 13'f32 else: 0'f32
      let area = rect(bounds.x, bounds.y - shown,
        max(0'f32, bounds.w - reserve), max(region.size.height, bounds.h))
      placement = region.memo.placeInto(region.content, area)
    else:
      placement = region.memo.placeInto(region.content, bounds)
  when defined(ellipseEditorPreview):
    region.containers = move(placement.containers)
  let placed = move(placement.boxes)
  # Duplicate / still-placed scans are O(n^2) in the slot's box count;
  # big slots (root segments owning many direct boxes) use a hash set.
  # WidgetId hashes are cached at construction, so set probes are cheap.
  let useSet = placed.len > 24 or region.boxes.len > 24
  var placedSet: HashSet[WidgetId]
  if useSet:
    placedSet = initHashSet[WidgetId](placed.len * 2)
    for box in placed:
      if box.id == WidgetId():
        raise newException(ValueError, "declare boxes with a layout state or explicit ID")
      if box.id in placedSet:
        raise newException(ValueError, "duplicate widget ID: " & box.id.widgetIdLabel)
      placedSet.incl(box.id)
  for i, box in placed:
    if not useSet:
      if box.id == WidgetId():
        raise newException(ValueError, "declare boxes with a layout state or explicit ID")
      for j in 0 ..< i:
        if placed[j].id == box.id:
          raise newException(ValueError, "duplicate widget ID: " & box.id.widgetIdLabel)
    let owner = rt.owners.getOrDefault(box.id, -1)
    if owner >= 0 and owner != slot and rt.regions[owner].live:
      raise newException(ValueError, "duplicate widget ID: " & box.id.widgetIdLabel)
  var moved = placed.len != region.boxes.len
  for i, entry in region.boxes:
    if not moved and (placed[i].id != entry.id or placed[i].bounds != entry.bounds):
      moved = true
    var stillPlaced = false
    if useSet:
      stillPlaced = entry.id in placedSet
    else:
      for box in placed:
        if box.id == entry.id:
          stillPlaced = true
          break
    if not stillPlaced and rt.owners.getOrDefault(entry.id, -1) == slot:
      rt.owners.del(entry.id)
      rt.layout.dropResolved(entry.id)
  region.boxes.setLen(placed.len)
  let clip = if region.clipped: some(region.clip) else: none(Rect)
  for i, box in placed:
    region.boxes[i] = (box.id, box.bounds)
    rt.owners[box.id] = slot
    rt.layout.setResolved(box.id, box.bounds)
    rt.layout.setClip(box.id, clip)
  region.bounds = bounds
  if region.scrolled: rt.noteScroll(slot)
  region.placed = true
  region.relayout = false
  inc rt.stats.relayouts
  moved

when defined(ellipseEditorPreview):
  proc previewContainersAt*(rt: Runtime; point: Vec2): seq[Rect] =
    for region in rt.regions:
      if not region.live or not region.placed or
          rt.layout.occluded(region.anchor, point.x, point.y):
        continue
      for bounds in region.containers:
        let visible = if region.clipped: intersect(bounds, region.clip) else: bounds
        if visible.w > 1 and visible.h > 1 and
            point.x >= visible.x and point.x < visible.x + visible.w and
            point.y >= visible.y and point.y < visible.y + visible.h and
            visible notin result:
          result.add visible

proc layoutRegion(rt: var Runtime; slot: int; bounds: Rect)

proc watchesPointer(rt: Runtime; slot: int): bool =
  for entry in rt.regions[slot].interests:
    if entry.kind in {HoverBox, PointerArea}: return true

proc layoutChild(rt: var Runtime; child: int; all: bool) =
  let bounds = rt.layout.widgetBounds(rt.regions[child].anchor)
  let floating = bounds.isNone or rt.layout.layerOf(rt.regions[child].anchor) > 0
  rt.regions[child].floating = floating
  rt.floating.toggle(child, floating)
  if floating: return
  let outer = bounds.get.expand(rt.regions[child].inset)
  if all or rt.regions[child].relayout or rt.regions[child].layoutBelow or
      rt.regions[child].bounds != outer or not rt.regions[child].placed:
    rt.layoutRegion(child, outer)

proc layoutChildren(rt: var Runtime; slot: int; all: bool) =
  var hosted: seq[int]
  for child in rt.regions[slot].children:
    if not rt.regions[child].live: continue
    if rt.owners.getOrDefault(rt.regions[child].anchor, slot) != slot:
      hosted.add child
    else:
      rt.layoutChild(child, all)
  for child in hosted:
    if rt.regions[child].live: rt.layoutChild(child, all)

proc clipFor(rt: Runtime; slot: int; bounds: Rect): tuple[on: bool, area: Rect] =
  let host = rt.owners.getOrDefault(rt.regions[slot].anchor, rt.regions[slot].parent)
  if host >= 0 and host != slot and not rt.regions[slot].floating and rt.regions[host].clipped:
    result = (true, rt.regions[host].clip)
  if rt.regions[slot].ovModeY notin {OvVisible, OvInherit}:
    result = (true, if result.on: intersect(result.area, bounds) else: bounds)
  if rt.regions[slot].hosted:
    result = (true, if result.on: intersect(result.area, bounds) else: bounds)
  if rt.regions[slot].scrolled:
    result = (true, if result.on: intersect(result.area, bounds) else: bounds)

proc needsPlaced(rt: Runtime; slot: int; bounds: Rect): bool =
  result = rt.regions[slot].relayout or not rt.regions[slot].placed or
    rt.regions[slot].bounds != bounds or
    (rt.remeasure and (rt.fontChanged or rt.regions[slot].content.usesViewport))

proc layoutRegion(rt: var Runtime; slot: int; bounds: Rect) =
  template region: untyped = rt.regions[slot]
  if region.hosted and region.hostViewport != bounds:
    region.hostViewport = bounds
    if region.measured:
      rt.measureRegion(slot)
    region.relayout = true
    rt.markDirty(slot, Resized)
  if region.filling and region.scrolled:
    let vp = (bounds.w, bounds.h)
    if region.viewport != vp:
      region.viewport = vp
    let shown = region.ovModeY in {OvAuto, OvScroll} and
      (region.ovModeY == OvScroll or region.size.height > bounds.h)
    if shown != region.barShown:
      region.barShown = shown
      region.relayout = true
      region.redraw = true
      if slot notin rt.redraws: rt.redraws.add slot
  let clip = rt.clipFor(slot, bounds)
  if clip.on != region.clipped or (clip.on and clip.area != region.clip):
    region.clipped = clip.on
    region.clip = clip.area
    region.relayout = true
    region.redraw = true
    if slot notin rt.redraws: rt.redraws.add slot
  if region.boxContent and slot != RootSlot:
    when defined(ellipseEditorPreview):
      region.containers.setLen(0)
      if region.content.isPreviewContainer:
        region.containers.add bounds
    if rt.needsPlaced(slot, bounds):
      let moved = not region.placed or region.bounds != bounds
      region.bounds = bounds
      region.placed = true
      region.relayout = false
      if moved:
        region.redraw = true
        if slot notin rt.redraws: rt.redraws.add slot
      if slot notin rt.gridDirty: rt.gridDirty.add slot
    rt.layoutChildren(slot, false)
    region.layoutBelow = false
    return
  if rt.needsPlaced(slot, bounds):
    let moved = rt.placeBoxes(slot, bounds)
    if moved:
      region.redraw = true
      if slot notin rt.redraws: rt.redraws.add slot
      if slot != RootSlot and rt.hasPointer and rt.watchesPointer(slot) and
          rt.pointer.x >= bounds.x and rt.pointer.x < bounds.x + bounds.w and
          rt.pointer.y >= bounds.y and rt.pointer.y < bounds.y + bounds.h and
          region.ran == rt.frame and slot notin rt.settle:
        rt.settle.add slot
    if slot notin rt.gridDirty: rt.gridDirty.add slot
    rt.layoutChildren(slot, true)
  elif region.layoutBelow:
    rt.layoutChildren(slot, false)
  region.layoutBelow = false

proc markLayer(rt: var Runtime; slot, layer: int) =
  if slot notin rt.redraws: rt.redraws.add slot
  for entry in rt.regions[slot].boxes:
    if entry.id != rt.regions[slot].id:
      rt.layout.setLayerOf(entry.id, layer)
  for child in rt.regions[slot].children:
    if rt.regions[child].live and rt.regions[child].parent == slot:
      rt.markLayer(child, layer)

proc placeFloating(rt: var Runtime; slot: int)

proc layoutFloating(rt: var Runtime) =
  var done: seq[int]
  while true:
    var order: seq[int]
    for slot in rt.byDepth(rt.floating):
      if slot notin done: order.add slot
    if order.len == 0: break
    for slot in order:
      done.add slot
      rt.placeFloating(slot)

proc placeFloating(rt: var Runtime; slot: int) =
  if not rt.regions[slot].live: return
  let id = rt.regions[slot].anchor
  let inner = rt.layout.widgetBounds(id)
  if inner.isNone:
    rt.layoutChildren(slot, false)
    return
  let bounds = some(inner.get.expand(rt.regions[slot].inset))
  rt.layoutRegion(slot, bounds.get)
  let layer = rt.layout.layerOf(id)
  rt.markLayer(slot, layer)
  if slot notin rt.gridDirty: rt.gridDirty.add slot

proc damagePlacement(rt: var Runtime; p: DrawPlacement) =
  if not p.visible: return
  let edge = p.stroke + 1
  if p.stroke > 0 and p.area.w > 4 * edge and p.area.h > 4 * edge:
    let a = p.area
    for strip in [rect(a.x, a.y, a.w, edge), rect(a.x, a.y + a.h - edge, a.w, edge),
                  rect(a.x, a.y, edge, a.h), rect(a.x + a.w - edge, a.y, edge, a.h)]:
      let part = intersect(strip, p.shown)
      if part.w > 0 and part.h > 0: rt.damage.add part
  else:
    rt.damage.add p.extent

proc diff(rt: var Runtime; previous: openArray[DrawPlacement]; queue: DrawQueue) =
  var aligned = previous.len == queue.len
  if aligned:
    for i in 0 ..< queue.len:
      if previous[i].key != queue.placement(i).key:
        aligned = false
        break
  if aligned:
    for i in 0 ..< queue.len:
      let before = previous[i]
      let after = queue.placement(i)
      if before.signature != after.signature or before.visible != after.visible or
          after.volatile:
        rt.damagePlacement(before)
        rt.damagePlacement(after)
    return
  var byKey = initTable[Hash, int](previous.len)
  for i, before in previous: byKey[before.key] = i
  var matched = newSeq[bool](previous.len)
  var lastMatch = -1
  for i in 0 ..< queue.len:
    let after = queue.placement(i)
    let at = byKey.getOrDefault(after.key, -1)
    if at >= 0 and not matched[at]:
      matched[at] = true
      let before = previous[at]
      if at < lastMatch or before.signature != after.signature or after.volatile:
        rt.damagePlacement(before)
        rt.damagePlacement(after)
      lastMatch = max(lastMatch, at)
    else:
      rt.damagePlacement(after)
  for i, before in previous:
    if not matched[i]: rt.damagePlacement(before)

proc refreshExtent(rt: var Runtime; slot: int) =
  template region: untyped = rt.regions[slot]
  region.hasExtent = false
  region.maxLayer = 0
  for i in 0 ..< region.segment.len:
    let p = region.segment.placement(i)
    if not p.visible: continue
    region.maxLayer = max(region.maxLayer, p.rank.layer)
    region.extent = if region.hasExtent: union(region.extent, p.extent) else: p.extent
    region.hasExtent = true

proc refreshSubtreeSelf(rt: var Runtime; slot: int) =
  template region: untyped = rt.regions[slot]
  var has = region.hasExtent
  var area = region.extent
  var layer = region.maxLayer
  for child in region.children:
    if not rt.regions[child].live or not rt.regions[child].hasSubtree: continue
    layer = max(layer, rt.regions[child].subtreeLayer)
    area = if has: union(area, rt.regions[child].subtree) else: rt.regions[child].subtree
    has = true
  region.hasSubtree = has
  region.subtree = area
  region.subtreeLayer = layer

proc refreshSubtrees(rt: var Runtime; touched: openArray[int]) =
  ## one bottom-up pass over the touched slots and their ancestors:
  ## each parent recomputes its subtree union once per frame instead
  ## of once per touched descendant (the old per-slot ancestor walk)
  var slots: seq[int]
  for slot in touched:
    var at = slot
    while at >= 0 and at notin slots:
      slots.add at
      at = rt.regions[at].parent
  for slot in rt.byDepth(slots, deepest = true):
    if rt.regions[slot].live: rt.refreshSubtreeSelf(slot)

proc placeDrawing(rt: var Runtime; slot: int) =
  template region: untyped = rt.regions[slot]
  if not region.recorded:
    region.previous = region.segment.takePlacements()
  region.segment.place(rt.layout)
  if region.clipped: region.segment.clipPlacements(region.clip)
  rt.diff(region.previous, region.segment)
  region.previous.setLen(0)
  region.recorded = false
  region.redraw = false
  rt.refreshExtent(slot)
  rt.layered.toggle(slot, region.maxLayer > 0)
  inc rt.stats.replaced

proc refreshGrid(rt: var Runtime; slot: int) =
  template region: untyped = rt.regions[slot]
  var entries: seq[SpatialEntry]
  var areas: seq[Rect]
  if region.placed:
    areas.add(if region.clipped: intersect(region.bounds, region.clip) else: region.bounds)
  for layer in region.layers:
    let hit = rt.layout.widgetBounds(layer.spec.key)
    if hit.isSome: areas.add hit.get
  for entry in region.interests:
    case entry.kind
    of HoverBox, PressBox, WheelBox, CursorBox:
      var area = rect(0, 0, 0, 0)
      if entry.kind == CursorBox and entry.id == region.id and
          region.filling and region.barShown:
        # fill scrollbar: the painted strip, not the whole region
        area = fillTrack(region.bounds)
        if region.clipped: area = intersect(area, region.clip)
      else:
        let bounds = rt.layout.widgetBounds(entry.id)
        if bounds.isSome:
          let clip = rt.layout.clipOf(entry.id)
          area = if clip.isSome: intersect(bounds.get, clip.get) else: bounds.get
      if area.w > 0 and area.h > 0:
        entries.add SpatialEntry(owner: slot, area: area, kind: ord(entry.kind),
          layer: rt.layout.layerOf(entry.id), depth: region.depth,
          cursor: if entry.kind == CursorBox: CursorKind(entry.key)
                  else: ckDefault,
          id: entry.id)
    of PointerArea, WheelArea:
      for area in areas:
        if area.w > 0 and area.h > 0:
          entries.add SpatialEntry(owner: slot, area: area, kind: ord(entry.kind),
            layer: rt.layout.layerOf(region.id), depth: region.depth)
    else: discard
  rt.grid.set(slot, entries)

proc cursorAt*(rt: Runtime; point: Vec2): CursorKind =
  ## cursor of the topmost declared box at point (layer, then depth);
  ## boxes under a higher layer's hit rect don't count (modal backdrop)
  if rt.cursorHeld: return rt.heldCursor
  result = ckDefault
  var best = (-1, -1)
  for entry in rt.grid.query(point):
    if InterestKind(entry.kind) != CursorBox or entry.cursor == ckDefault:
      continue
    if rt.layout.occluded(entry.id, point.x, point.y): continue
    let rank = (entry.layer, entry.depth)
    if rank >= best:
      best = rank
      result = entry.cursor

proc currentCursor*(rt: Runtime): CursorKind =
  if not rt.hasPointer: ckDefault else: rt.cursorAt(rt.pointer)

proc update*(rt: var Runtime) =
  if rt.regions.len == 0: return
  rt.stepScrolls()
  rt.layoutRegion(RootSlot, rt.rootBounds)
  var layers: seq[RegionLayer]
  for slot in rt.layerOwners:
    if rt.regions[slot].live:
      for layer in rt.regions[slot].layers: layers.add layer
  layers.sort(proc(a, b: RegionLayer): int = cmp(a.order, b.order))
  var specs = newSeq[LayerSpec[WidgetId]](layers.len)
  for i, layer in layers: specs[i] = layer.spec
  discard rt.layout.placeIncrementalLayers(specs)
  rt.layoutFloating()
  rt.layout.finishIncrementalFrame()
  for slot in rt.layerOwners:
    if slot notin rt.gridDirty: rt.gridDirty.add slot
  for slot in rt.gridDirty:
    if slot < rt.regions.len and rt.regions[slot].live: rt.refreshGrid(slot)
  rt.gridDirty.setLen(0)
  var touched = move rt.redraws
  rt.redraws = @[]
  for list in [rt.layerOwners, rt.floating, rt.layered]:
    for slot in list:
      if slot notin touched: touched.add slot
  for slot in rt.byDepth(touched, deepest = true):
    if rt.regions[slot].live: rt.placeDrawing(slot)
  rt.refreshSubtrees(touched)
  if rt.layout.externalLayers.len > 0: rt.externalDamage = rt.damage
  else: rt.externalDamage.clear()
  let focus = rt.layout.focusedId
  if focus != rt.focusAtStart:
    for id in [rt.focusAtStart, focus]:
      for owner in rt.focusWatch.getOrDefault(id):
        if rt.regions[owner].live and rt.regions[owner].ran != rt.frame:
          rt.markDirty(owner, InputEvent)
  rt.takeSignal()
  rt.remeasure = false
  rt.current = -1
  rt.wanted = rt.nextWanted or rt.pendingIslands.len > 0 or rt.settle.len > 0 or
    rt.regions[RootSlot].dirty or rt.regions[RootSlot].pending
  rt.nextWanted = false
  if rt.debug:
    var record = FrameRecord(frame: rt.frame, at: rt.clock.now,
      work: monotonicNs() - rt.workStart, runs: rt.stats.runs, skips: rt.stats.skips,
      solo: rt.stats.solo, relayouts: rt.stats.relayouts, freed: rt.stats.freed)
    for entry in rt.ranNow:
      if not rt.regions[entry.slot].live or entry.slot == RootSlot: continue
      record.reasons.incl entry.reason
      let area = if rt.regions[entry.slot].placed: rt.regions[entry.slot].bounds
                 else: rect(0, 0, 0, 0)
      rt.flashes.add DebugFlash(area: area, reason: entry.reason, solo: entry.solo,
        at: rt.clock.now, name: rt.regions[entry.slot].id.widgetIdLabel)
    rt.records.add record
    if rt.records.len > 120: rt.records.delete(0)
  rt.ranNow.setLen(0)

proc pruneFlashes*(rt: var Runtime; now, lifetime: int64) =
  var kept: seq[DebugFlash]
  for flash in rt.flashes:
    if now - flash.at < lifetime: kept.add flash
  rt.flashes = kept

iterator passes(rt: Runtime): tuple[layer, part: int] =
  yield (0, 1)
  for layer in 1 .. rt.layout.layerCount:
    yield (layer, 0)
    yield (layer, 1)

proc replay(rt: var Runtime; slot: int; rank: tuple[layer, part: int];
            clip: Option[Rect]; artist: Artist2D)

proc replayItems(rt: var Runtime; slot: int; rank: tuple[layer, part: int];
                 clip: Option[Rect]; artist: Artist2D) =
  for item in rt.regions[slot].segment.items:
    case item.kind
    of ChildItem:
      if item.index < rt.regions.len and rt.regions[item.index].live and
          rt.regions[item.index].parent == slot:
        rt.replay(item.index, rank, clip, artist)
    of CommandItem:
      let p = rt.regions[slot].segment.placement(item.index)
      if p.visible and p.rank == rank and (clip.isNone or p.extent.intersects(clip.get)):
        rt.regions[slot].segment.paint(item.index, artist)

proc replay(rt: var Runtime; slot: int; rank: tuple[layer, part: int];
            clip: Option[Rect]; artist: Artist2D) =
  if not rt.regions[slot].hasSubtree: return
  if rank.layer > rt.regions[slot].subtreeLayer: return
  if clip.isSome and not rt.regions[slot].subtree.intersects(clip.get): return
  if rank.layer != 0 or not rt.regions[slot].clipped:
    rt.replayItems(slot, rank, clip, artist)
    return
  let area = rt.regions[slot].clip
  let inner = if clip.isSome: intersect(clip.get, area) else: area
  if inner.w <= 0 or inner.h <= 0: return
  let previous = artist.drawClip
  artist.setDrawClip(some(if previous.isSome: intersect(previous.get, area) else: area))
  try:
    rt.replayItems(slot, rank, some(inner), artist)
  finally:
    artist.setDrawClip(previous)

proc replayAll*(rt: var Runtime; artist: Artist2D; clip = none(Rect)) =
  if rt.regions.len == 0: return
  for rank in rt.passes:
    rt.replay(RootSlot, rank, clip, artist)

proc externalNeedsPaint*(rt: Runtime; bounds: Rect): bool =
  rt.externalDamage.covers(bounds)

proc replayExternal*(rt: var Runtime; artist: Artist2D; layer: ExternalLayer) =
  let bounds = some(layer.panel)
  artist.setDrawClip(bounds)
  try:
    for rank in rt.passes:
      if rank.layer > 0 and rt.layout.surfaceOf(rt.layout.layerKey(rank.layer)) == layer.key:
        rt.replay(RootSlot, rank, bounds, artist)
  finally:
    artist.setDrawClip(none(Rect))

proc hasDamage*(rt: Runtime): bool = rt.damage.pending

proc discardDamage*(rt: var Runtime) = rt.damage.clear()

proc damageAll*(rt: var Runtime) = rt.damage.addFull()

proc takeDamage*(rt: var Runtime; viewport: Rect): tuple[rects: seq[Rect], full: bool] =
  rt.damage.take(viewport)

proc paintDamage*(rt: var Runtime; artist: Artist2D; canvas: Canvas; viewport: Rect): bool =
  let (rects, full) = rt.damage.take(viewport)
  rt.lastDamage = rects
  rt.lastDamageFull = full
  if rt.debug and rt.records.len > 0 and rt.records[^1].frame == rt.frame:
    rt.records[^1].damage = rects
    rt.records[^1].full = full
  rt.lastPaintFull = full
  if rects.len == 0: return false
  let anchored = rt.canvasScale > 0 and canvas != nil
  let capacityOk = not anchored or
    (canvas.size.x >= (viewport.x + viewport.w) * rt.canvasScale and
     canvas.size.y >= (viewport.y + viewport.h) * rt.canvasScale)
  let logical = some(if anchored and capacityOk:
    vec2(canvas.size.x / rt.canvasScale, canvas.size.y / rt.canvasScale)
  else:
    vec2(viewport.x + viewport.w, viewport.y + viewport.h))
  rt.lastPaintFull = full or not capacityOk
  let background = rt.background
  if full or background.isNone or not capacityOk:
    artist.setTarget(canvas, some(background.get(transparent2D)), logical)
    rt.replayAll(artist)
    return true
  artist.setTarget(canvas, none(Color), logical)
  let previous = artist.drawClip
  for area in rects:
    artist.setDrawClip(some(area))
    artist.fillRect(area, background.get)
    rt.replayAll(artist, some(area))
  artist.setDrawClip(previous)
  true

proc dirtyAll(rt: var Runtime; slots: seq[int]) =
  for slot in slots: rt.markDirty(slot, InputEvent)

proc dirtyFocus(rt: var Runtime; id: WidgetId) =
  if id == WidgetId(): return
  for slot in rt.focusWatch.getOrDefault(id): rt.markDirty(slot, InputEvent)

proc routeFocus*(rt: var Runtime; before, after: WidgetId) =
  if before == after: return
  rt.dirtyFocus(before)
  rt.dirtyFocus(after)
  rt.wanted = true

func inside(bounds: Rect; point: Vec2): bool =
  point.x >= bounds.x and point.x < bounds.x + bounds.w and
    point.y >= bounds.y and point.y < bounds.y + bounds.h

proc routeFillBars(rt: var Runtime; input: RouteInput) =
  rt.cursorHeld = false
  for slot in 1 ..< rt.regions.len:
    if not rt.regions[slot].live or not rt.regions[slot].filling or
        not rt.regions[slot].scrolled or not rt.regions[slot].placed:
      continue
    let bounds = rt.regions[slot].bounds
    let scrollable = rt.regions[slot].size.height - bounds.h
    if scrollable <= 0: continue
    let thumb = min(bounds.h, max(20'f32, bounds.h * bounds.h /
      rt.regions[slot].size.height))
    let slide = bounds.h - thumb
    if slide <= 0: continue
    let track = fillTrack(bounds)
    if rt.regions[slot].barHeld:
      rt.cursorHeld = true
      rt.heldCursor = ckNsResize
      if rt.layout.occluded(rt.regions[slot].id, input.pointer.x, input.pointer.y):
        rt.regions[slot].barHeld = false
        rt.cursorHeld = false
      elif input.pointerReleased.isSome or not input.held:
        rt.regions[slot].barHeld = false
        rt.cursorHeld = false
      else:
        let at = input.pointer.y - track.y
        rt.scrollTo(rt.regions[slot].id,
          clamp((at - rt.regions[slot].barGrab) / slide, 0'f32, 1'f32) * scrollable)
      continue
    if input.pressed.isSome and track.inside(input.pressed.get) and
        not rt.layout.occluded(rt.regions[slot].id,
          input.pressed.get.x, input.pressed.get.y):
      let at = input.pressed.get.y - track.y
      let current = slide * clamp(rt.regions[slot].scrollSpring.shownOffset,
        0'f32, scrollable) / scrollable
      rt.regions[slot].barGrab = if at >= current and at < current + thumb:
        at - current else: thumb / 2
      rt.regions[slot].barHeld = true
      rt.cursorHeld = true
      rt.heldCursor = ckNsResize
      rt.scrollTo(rt.regions[slot].id,
        clamp((at - rt.regions[slot].barGrab) / slide, 0'f32, 1'f32) * scrollable)
      rt.wanted = true
  if input.wheelDelta == vec2(0, 0): return
  var candidates: seq[int]
  for slot in 1 ..< rt.regions.len:
    let region = rt.regions[slot]
    if not region.live or not region.scrolled or not region.placed or
        region.floating:
      continue
    if not region.bounds.inside(input.pointer): continue
    if region.clipped and not region.clip.inside(input.pointer): continue
    ## a layer above (modal/popover) masks the wheel exactly like clicks
    if rt.layout.occluded(region.id, input.pointer.x, input.pointer.y): continue
    candidates.add slot
  ## deepest scrolled region under the pointer takes the wheel (filling
  ## CSS scrollers and scrollArea views alike - one spring machine)
  for slot in rt.byDepth(candidates, deepest = true):
    let stepPx = if rt.regions[slot].scrollStep > 0: rt.regions[slot].scrollStep
                 else: 48'f32
    if rt.scrollWheelSlot(slot, -input.wheelDelta.y * stepPx):
      rt.wheelEaten = true
      break

proc route*(rt: var Runtime; input: RouteInput) =
  rt.ensureRoot()
  rt.routeFillBars(input)
  let previous = rt.pointer
  let moved = not rt.hasPointer or input.pointer != rt.pointer
  if moved:
    var candidates = rt.grid.query(input.pointer)
    if rt.hasPointer: candidates.add rt.grid.query(previous)
    for entry in candidates:
      case InterestKind(entry.kind)
      of HoverBox:
        if not rt.hasPointer or entry.contains(previous) != entry.contains(input.pointer):
          rt.markDirty(entry.owner, InputEvent)
      of PointerArea:
        rt.markDirty(entry.owner, InputEvent)
      else: discard
    if input.held or rt.held: rt.dirtyAll(rt.heldAny)
  rt.pointer = input.pointer
  rt.hasPointer = true
  if input.pressed.isSome or input.buttonPressed.isSome:
    let point = if input.pressed.isSome: input.pressed.get
                else: input.buttonPressed.get
    for entry in rt.grid.query(point):
      if InterestKind(entry.kind) in {PressBox, PointerArea}:
        rt.markDirty(entry.owner, InputEvent)
    rt.dirtyAll(rt.pressAny)
    rt.dirtyAll(rt.heldAny)
    if input.pressed.isSome:
      rt.dirtyFocus(input.focusBefore)
  if input.pointerReleased.isSome or input.buttonReleased.isSome:
    let point = if input.pointerReleased.isSome: input.pointerReleased.get
                else: input.buttonReleased.get
    for entry in rt.grid.query(point):
      if InterestKind(entry.kind) in {PressBox, PointerArea}:
        rt.markDirty(entry.owner, InputEvent)
    rt.dirtyAll(rt.pressAny)
    rt.dirtyAll(rt.heldAny)
  if rt.held and not input.held:
    rt.dirtyAll(rt.heldAny)
    rt.dirtyAll(rt.pressAny)
  rt.held = input.held
  if input.wheel:
    for entry in rt.grid.query(input.pointer):
      if InterestKind(entry.kind) in {WheelArea, WheelBox}: rt.markDirty(entry.owner, InputEvent)
  if input.keys > 0:
    rt.dirtyAll(rt.keysAny)
    rt.dirtyFocus(rt.layout.focusedId)
  if input.text:
    rt.dirtyAll(rt.textAny)
    rt.dirtyFocus(rt.layout.focusedId)
  if input.keys > 0 or input.text or input.pressed.isSome or
      input.buttonPressed.isSome or input.pointerReleased.isSome or
      input.buttonReleased.isSome: rt.wanted = true
  rt.routeFocus(input.focusBefore, rt.layout.focusedId)

