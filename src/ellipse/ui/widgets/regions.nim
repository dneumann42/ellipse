import std/[hashes, macros, monotimes, tables, times]
import ./context

type NoDeps* = object

template region*(id: WidgetId; policy: Refresh;
                 deps: typed; body: untyped): WidgetNode =
  block:
    var regionUi = currentUi()
    let regionKey = id
    let depsHash = when deps is NoDeps: Hash(0) else: hash(deps)
    regionUi.flushReads()
    let entry = regionUi.gui.enterRegion(regionKey, policy, depsHash, deps isnot NoDeps)
    if entry.run:
      var content: WidgetNode
      var done = false
      try:
        content = body
        done = true
      finally:
        regionUi.flushReads()
        if not done: regionUi.gui.abortRegion(entry)
      regionUi.gui.leaveRegion(entry, content)
    regionUi.gui.placeholder(entry)

template region*(id: WidgetId; policy: Refresh;
                 body: untyped): WidgetNode =
  region(id, policy, NoDeps(), body)

template region*(id: WidgetId; body: untyped): WidgetNode =
  region(id, onChange(), NoDeps(), body)

macro island*(id: typed; policy: typed; body: untyped): untyped =
  result = quote do:
    block:
      let islandKey = `id`
      let islandBody: IslandBody = proc(): WidgetNode {.closure.} =
        `body`
      currentUi().islands[islandKey] = islandBody
      currentUi().flushReads()
      let entry = currentUi().gui.enterRegion(islandKey, `policy`, Hash(0), false, island = true)
      if entry.run:
        var content: WidgetNode
        var done = false
        try:
          content = islandBody()
          done = true
        finally:
          currentUi().flushReads()
          if not done: currentUi().gui.abortRegion(entry)
        currentUi().gui.leaveRegion(entry, content)
      currentUi().gui.placeholder(entry)

template island*(id: WidgetId; body: untyped): untyped =
  island(id, onChange(), body)

proc invalidate*(ui: var WidgetUi; id: WidgetId) = ui.gui.invalidate(id)

proc invalidateAll*(ui: var WidgetUi) = ui.gui.invalidateAll()

proc requestFrame*(ui: var WidgetUi) = ui.gui.requestFrame()

proc wakeAt*(ui: var WidgetUi; time: MonoTime) = ui.gui.wakeAt(time)

proc wakeIn*(ui: var WidgetUi; delay: Duration) = ui.gui.wakeIn(delay)

func frameIndex*(ui: WidgetUi): int = ui.gui.frameIndex

func frameTime*(ui: WidgetUi): int64 = ui.gui.frameTime

func frameDelta*(ui: WidgetUi): float32 = ui.gui.frameDelta

# ambient forwards
proc invalidate*(id: WidgetId) = currentUi().gui.invalidate(id)
proc requestFrame*() = currentUi().gui.requestFrame()
proc wakeAt*(time: MonoTime) = currentUi().gui.wakeAt(time)
proc wakeIn*(delay: Duration) = currentUi().gui.wakeIn(delay)
