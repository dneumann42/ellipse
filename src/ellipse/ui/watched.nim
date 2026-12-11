import std/macros
import ./widgetIds
import ./runtime/interest

type
  WatchHub = ref object
    subscribers: seq[tuple[signal: Signal, region: WidgetId]]

  Watched*[T] = object
    current: T
    hub: WatchHub

proc watched*[T](value: sink T): Watched[T] =
  Watched[T](current: value, hub: WatchHub())

proc value*[T](cell: Watched[T]): lent T = cell.current

converter toValue*[T](cell: Watched[T]): lent T = cell.current

proc subscribe*[T](cell: Watched[T]; signal: Signal; region: WidgetId) =
  if cell.hub == nil: return
  for entry in cell.hub.subscribers:
    if entry.signal == signal and entry.region == region: return
  cell.hub.subscribers.add (signal, region)

proc `:=`*[T](cell: var Watched[T]; value: sink T) =
  if cell.hub == nil: cell.hub = WatchHub()
  if cell.current == value: return
  cell.current = value
  for entry in cell.hub.subscribers:
    entry.signal.dirty.add entry.region

proc `$`*[T](cell: Watched[T]): string =
  mixin `$`
  $cell.current

template change*[T](cell: var Watched[T]; name, body: untyped): untyped =
  block:
    var name = cell.current
    body
    cell := name

template bound*[T](cell: var Watched[T]; name, body: untyped): untyped =
  block:
    var name = cell.current
    let boundValue = body
    cell := name
    boundValue
