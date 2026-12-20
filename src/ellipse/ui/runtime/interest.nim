import ../widgetIds

type
  InterestKind* = enum
    HoverBox, PressBox, FocusBox, PointerArea, PressAny, HeldAny, WheelArea,
    KeysAny, TextAny, ContextRead, StateRead, WheelBox, ScrollRead, ViewportRead,
    CursorBox, ResizeCursorEdge, WheelAbove

  CursorKind* = enum
    ## platform-neutral; hosts map these onto native cursors (SDL3 system
    ## cursors in guiPlugin). declared per widget box via noteCursor and
    ## resolved by hit-testing, like CSS `cursor:` - the declaration
    ## persists while the owning region is skipped
    ckDefault, ckPointer, ckText, ckCrosshair, ckWait, ckProgress, ckMove,
    ckNotAllowed, ckNwseResize, ckNeswResize, ckEwResize, ckNsResize,
    ckNwResize, ckNResize, ckNeResize, ckEResize, ckSeResize, ckSResize,
    ckSwResize, ckWResize

  Interest* = tuple[kind: InterestKind, id: WidgetId, key: int]

  Signal* = ref object
    dirty*: seq[WidgetId]
