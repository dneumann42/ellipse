import ../widgetIds

type
  InterestKind* = enum
    HoverBox, PressBox, FocusBox, PointerArea, PressAny, HeldAny, WheelArea,
    KeysAny, TextAny, ContextRead, StateRead, WheelBox, ScrollRead, ViewportRead

  Interest* = tuple[kind: InterestKind, id: WidgetId, key: int]

  Signal* = ref object
    dirty*: seq[WidgetId]
