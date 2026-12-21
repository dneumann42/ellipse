type
  KeyEventKind* = enum
    ## Text = composed string (layout/Shift/AltGr applied). Ctrl/Alt on a
    ## printable = Letter with unshifted `ch` (Shift separate). None =
    ## modifier-only or unmapped; queued with its modifier flags so
    ## widgets can track held Ctrl/Shift/Alt across frames.
    None, Text, Letter, Backspace, Delete, Left, Right,
    Up, Down, Home, End, Enter, Escape,
    PageUp, PageDown,
    F1, F2, F3, F4, F5, F6,
    F7, F8, F9, F10, F11, F12,
    Tab,   ## Tab / Shift+Tab: focus traversal
    Insert

  KeyEvent* = object
    kind*: KeyEventKind
    shift*: bool
    ctrl*: bool
    alt*: bool
    ch*: char
    text*: string
