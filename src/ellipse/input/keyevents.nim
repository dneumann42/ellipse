## The keyboard events the UI reads, produced by the SDL translator in
## `ellipse/applications` and consumed by the widgets via
## `WidgetInput.keys` (see `./context`).

type
  KeyEventKind* = enum
    ## What a `KeyEvent` carries. Printable input arrives as `Text`:
    ## the composed string, layout, Shift, CapsLock and AltGr applied. The
    ## rest are the named keys the UI edits and navigates with. Ctrl/Alt
    ## held on any printable key makes a chord instead: `Letter` with
    ## `ch` the key's *unshifted* char -- the lowered letter, the digit,
    ## '-', '=', '/', '[', ... (Shift travels in `shift`). `None` marks
    ## ignored keys and never enters the queue.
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
    ch*: char          ## Letter only: the chord's unshifted char
    text*: string      ## Text only: the composed string of one keypress
