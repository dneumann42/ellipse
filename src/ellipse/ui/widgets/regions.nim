import std/[hashes, macros, monotimes, tables, times]
import ./context

type NoDeps* = object

template region*(ui: var WidgetUi; id: WidgetId; policy: Refresh;
                 deps: typed; body: untyped): WidgetNode =
  block:
    let regionKey = id
    let depsHash = when deps is NoDeps: Hash(0) else: hash(deps)
    ui.flushReads()
    let entry = ui.gui.enterRegion(regionKey, policy, depsHash, deps isnot NoDeps)
    if entry.run:
      var content: WidgetNode
      var done = false
      try:
        content = body
        done = true
      finally:
        ui.flushReads()
        if not done: ui.gui.abortRegion(entry)
      ui.gui.leaveRegion(entry, content)
    ui.gui.placeholder(entry)

template region*(ui: var WidgetUi; id: WidgetId; policy: Refresh;
                 body: untyped): WidgetNode =
  region(ui, id, policy, NoDeps(), body)

template region*(ui: var WidgetUi; id: WidgetId; body: untyped): WidgetNode =
  region(ui, id, onChange(), NoDeps(), body)

macro island*(ui: untyped; id: typed; policy: typed; body: untyped): untyped =
  let param = if ui.kind == nnkIdent: ui else: ident("ui")
  result = quote do:
    block:
      let islandKey = `id`
      let islandBody: IslandBody = proc(`param`: var WidgetUi): WidgetNode {.closure.} =
        `body`
      `ui`.islands[islandKey] = islandBody
      `ui`.flushReads()
      let entry = `ui`.gui.enterRegion(islandKey, `policy`, Hash(0), false, island = true)
      if entry.run:
        var content: WidgetNode
        var done = false
        try:
          content = islandBody(`ui`)
          done = true
        finally:
          `ui`.flushReads()
          if not done: `ui`.gui.abortRegion(entry)
        `ui`.gui.leaveRegion(entry, content)
      `ui`.gui.placeholder(entry)

template island*(ui: untyped; id: WidgetId; body: untyped): untyped =
  island(ui, id, onChange(), body)

proc invalidate*(ui: var WidgetUi; id: WidgetId) = ui.gui.invalidate(id)

proc invalidateAll*(ui: var WidgetUi) = ui.gui.invalidateAll()

proc requestFrame*(ui: var WidgetUi) = ui.gui.requestFrame()

proc wakeAt*(ui: var WidgetUi; time: MonoTime) = ui.gui.wakeAt(time)

proc wakeIn*(ui: var WidgetUi; delay: Duration) = ui.gui.wakeIn(delay)

func frameIndex*(ui: WidgetUi): int = ui.gui.frameIndex

func frameTime*(ui: WidgetUi): int64 = ui.gui.frameTime

func frameDelta*(ui: WidgetUi): float32 = ui.gui.frameDelta
