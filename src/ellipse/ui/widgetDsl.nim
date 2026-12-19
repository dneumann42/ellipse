import ./[drawQueue, events]
export drawQueue, events

proc emptySlot*() =
  discard

type HotWidgetDispatch* = proc(entry, widget: string; args: pointer): cint {.closure, gcsafe.}

var hotWidgetDispatch {.threadvar.}: HotWidgetDispatch

proc setHotWidgetDispatch*(dispatch: HotWidgetDispatch) =
  ## host side for -d:ellipseHotApp widgets (see mwidget)
  hotWidgetDispatch = dispatch

proc hotWidget*(entry, widget: string; args: pointer): cint =
  if hotWidgetDispatch != nil:
    hotWidgetDispatch(entry, widget, args)
  else:
    0

type
  WidgetParamSpec* = object
    ## one registered widget parameter (uisnap prop panel source)
    name*: string
    typ*: string ## repr of declared type; empty when inferred from default
    hasDefault*: bool
    defaultText*: string ## repr of the declared default (opt-in:
      ## widget authors may give params defaults; editors fill from it)
    isSlot*: bool ## proc/block slot parameter (trailing block binds here)
    injected*: bool ## macro-injected (Focusable id/tabIndex); hide in editors

  WidgetCatalogEntry* = object
    name*: string
    category*: string ## from category pragma; 'custom' when undeclared
    module*: string
    features*: seq[string] ## Focusable/Hot/Interactive/Container/Region
    events*: seq[string] ## declared event names (incl. Interactive defaults)
    params*: seq[WidgetParamSpec]

var widgetCatalogData: seq[WidgetCatalogEntry]

proc registerWidget*(name, category, module: string;
                     features, events: seq[string];
                     params: seq[WidgetParamSpec]) =
  ## called once per widget definition at module init (macro-emitted);
  ## re-registration of the same name replaces (hot reload / HotLib copy)
  for i in 0 ..< widgetCatalogData.len:
    if widgetCatalogData[i].name == name:
      widgetCatalogData[i] = WidgetCatalogEntry(name: name,
        category: category, module: module, features: features,
        events: events, params: params)
      return
  widgetCatalogData.add WidgetCatalogEntry(name: name, category: category,
    module: module, features: features, events: events, params: params)

proc widgetCatalog*(): seq[WidgetCatalogEntry] =
  ## every widget-macro definition linked into this binary, link order
  widgetCatalogData

proc findWidget*(name: string): tuple[found: bool, entry: WidgetCatalogEntry] =
  for e in widgetCatalogData:
    if e.name == name:
      return (true, e)
  (false, WidgetCatalogEntry())

proc widgetCategories*(): seq[string] =
  ## distinct categories, sorted (uisnap palette grouping)
  var seen: seq[string]
  for e in widgetCatalogData:
    if e.category notin seen: seen.add e.category
  for i in 1 ..< seen.len:
    var j = i
    while j > 0 and seen[j - 1] > seen[j]:
      swap(seen[j - 1], seen[j]); dec j
  seen

proc widgetsInCategory*(category: string): seq[WidgetCatalogEntry] =
  for e in widgetCatalogData:
    if e.category == category: result.add e

include ./deps/mwidget

defineEvent Pressed()
defineEvent Released()
defineEvent HoverEntered()
defineEvent HoverLeft()
defineEvent FocusGained()
defineEvent FocusLost()
defineEvent Toggled(id: WidgetId, on: bool)
defineEvent Picked(id: WidgetId, index: int)
defineEvent TextChanged(id: WidgetId, text: string)
defineEvent TextCommitted(id: WidgetId, text: string)
defineEvent NumberChanged(id: WidgetId, value: float)
defineEvent MenuPicked(label: string)
