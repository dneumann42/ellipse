## Reusable widgets, immediate-mode layout and typed widget events.

import ./[drawQueue, events]
export drawQueue, events

proc emptySlot*() =
  discard

type HotWidgetDispatch* = proc(entry, widget: string; args: pointer): cint {.closure, gcsafe.}

var hotWidgetDispatch {.threadvar.}: HotWidgetDispatch

proc setHotWidgetDispatch*(dispatch: HotWidgetDispatch) =
  ## Installs the host's dispatcher for widgets compiled with -d:ellipseHotApp.
  hotWidgetDispatch = dispatch

proc hotWidget*(entry, widget: string; args: pointer): cint =
  if hotWidgetDispatch != nil:
    hotWidgetDispatch(entry, widget, args)
  else:
    0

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
