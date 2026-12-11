## Focus uses the previous frame's tab order and resolved pointer targets.

proc beginFocusFrame(state: var FocusState) =
  state.current = @[]
  state.gained = WidgetId()
  state.activated = WidgetId()
  state.press = none(tuple[x, y: float32])

proc setFocus(state: var FocusState; id: WidgetId) =
  if state.id != id:
    state.id = id
    inc state.serial

proc focusedId*(): WidgetId =
  if activeLayout != nil: activeLayout[].focus.id else: WidgetId()

func focusedId*(state: LayoutState): WidgetId = state.focus.id

proc focused*(id: WidgetId): bool =
  id != WidgetId() and id == focusedId()

proc setFocus*(id: WidgetId) =
  if activeLayout != nil:
    activeLayout[].focus.setFocus(id)

proc blur*() = setFocus(WidgetId())

proc focusSerial*(): uint64 =
  if activeLayout != nil: activeLayout[].focus.serial else: 0'u64

proc gainedFocus*(id: WidgetId): bool =
  activeLayout != nil and id != WidgetId() and activeLayout[].focus.gained == id

proc keyActivated*(id: WidgetId): bool =
  focused(id) and activeLayout[].focus.activated == id

proc moveFocus(state: var FocusState; direction: int) =
  var ranked: seq[FocusEntry]
  for entry in state.completed:
    if entry.tabIndex > 0:
      var at = ranked.len
      while at > 0 and ranked[at - 1].tabIndex > entry.tabIndex:
        dec at
      ranked.insert(entry, at)
  for entry in state.completed:
    if entry.tabIndex == 0:
      ranked.add entry
  if ranked.len == 0: return
  for i, entry in ranked:
    if entry.id == state.id:
      state.setFocus(ranked[(i + direction + ranked.len) mod ranked.len].id)
      return
  state.setFocus(if direction > 0: ranked[0].id else: ranked[^1].id)

proc focusNext*() =
  if activeLayout != nil: activeLayout[].focus.moveFocus(1)

proc focusPrev*() =
  if activeLayout != nil: activeLayout[].focus.moveFocus(-1)

proc applyFocusInput*(state: var LayoutState; inputs: openArray[FocusInput]) =
  ## Apply keyboard input after beginFrame and before declaring widgets.
  for input in inputs:
    case input
    of FocusNext: state.focus.moveFocus(1)
    of FocusPrevious: state.focus.moveFocus(-1)
    of FocusActivate: state.focus.activated = state.focus.id

proc focusPress*(state: var LayoutState; x, y: float32) =
  ## Record a new pointer press in layout coordinates after beginFrame.
  state.focus.press = some((x, y))

proc pointerOver(state: LayoutState; id: WidgetId): bool =
  if state.focus.press.isNone or not state.resolved.hasKey(id): return false
  let (x, y) = state.focus.press.get
  if state.occluded(id, x, y): return false
  let bounds = state.resolved[id]
  x >= bounds.x and x < bounds.x + bounds.w and
    y >= bounds.y and y < bounds.y + bounds.h

proc registerFocus*(id: WidgetId; tabIndex = 0;
                    inside = WidgetId(); inside2 = WidgetId()) =
  if activeLayout == nil or id == WidgetId(): return
  let state = activeLayout
  let focus = addr state[].focus
  for entry in focus[].current:
    if entry.id == id: return
  focus[].current.add (id, tabIndex)
  if focus[].press.isSome:
    if state[].pointerOver(id):
      focus[].setFocus(id)
    elif focused(id) and not (state[].pointerOver(inside) or state[].pointerOver(inside2)):
      blur()
  if focused(id) and focus[].seenSerial != focus[].serial:
    focus[].gained = id
    focus[].seenSerial = focus[].serial

proc finishFocusFrame(state: var LayoutState) =
  state.focus.completed = state.focus.current
  if state.focus.id == WidgetId(): return
  for entry in state.focus.completed:
    if entry.id == state.focus.id and state.resolved.hasKey(entry.id):
      return
  state.focus.setFocus(WidgetId())
