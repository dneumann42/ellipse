type
  KeyEventKind* = enum
    ## Text = composed string (layout/Shift/AltGr applied). Ctrl/Alt on a
    ## printable = Letter with unshifted ch (Shift separate). None =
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
    shift*: bool
    ctrl*: bool
    alt*: bool
    case
    of None:
      discard
    of Text:
      text*: string
    of Letter:
      ch*: char
    of Backspace:
      discard
    of Delete:
      discard
    of Left:
      discard
    of Right:
      discard
    of Up:
      discard
    of Down:
      discard
    of Home:
      discard
    of End:
      discard
    of Enter:
      discard
    of Escape:
      discard
    of PageUp:
      discard
    of PageDown:
      discard
    of F1:
      discard
    of F2:
      discard
    of F3:
      discard
    of F4:
      discard
    of F5:
      discard
    of F6:
      discard
    of F7:
      discard
    of F8:
      discard
    of F9:
      discard
    of F10:
      discard
    of F11:
      discard
    of F12:
      discard
    of Tab:
      discard
    of Insert:
      discard

proc kindOf*(ev: KeyEvent): KeyEventKind =
  case ev:
  of None: None
  of Text: Text
  of Letter: Letter
  of Backspace: Backspace
  of Delete: Delete
  of Left: Left
  of Right: Right
  of Up: Up
  of Down: Down
  of Home: Home
  of End: End
  of Enter: Enter
  of Escape: Escape
  of PageUp: PageUp
  of PageDown: PageDown
  of F1: F1
  of F2: F2
  of F3: F3
  of F4: F4
  of F5: F5
  of F6: F6
  of F7: F7
  of F8: F8
  of F9: F9
  of F10: F10
  of F11: F11
  of F12: F12
  of Tab: Tab
  of Insert: Insert

proc fromKind*(kind: KeyEventKind; shift: bool = false;
               ctrl: bool = false; alt: bool = false;
               ch: char = '\0'; text: string = ""): KeyEvent =
  case kind:
  of None: result = None(shift: shift, ctrl: ctrl, alt: alt)
  of Text: result = Text(shift: shift, ctrl: ctrl, alt: alt, text: text)
  of Letter: result = Letter(shift: shift, ctrl: ctrl, alt: alt, ch: ch)
  of Backspace: result = Backspace(shift: shift, ctrl: ctrl, alt: alt)
  of Delete: result = Delete(shift: shift, ctrl: ctrl, alt: alt)
  of Left: result = Left(shift: shift, ctrl: ctrl, alt: alt)
  of Right: result = Right(shift: shift, ctrl: ctrl, alt: alt)
  of Up: result = Up(shift: shift, ctrl: ctrl, alt: alt)
  of Down: result = Down(shift: shift, ctrl: ctrl, alt: alt)
  of Home: result = Home(shift: shift, ctrl: ctrl, alt: alt)
  of End: result = End(shift: shift, ctrl: ctrl, alt: alt)
  of Enter: result = Enter(shift: shift, ctrl: ctrl, alt: alt)
  of Escape: result = Escape(shift: shift, ctrl: ctrl, alt: alt)
  of PageUp: result = PageUp(shift: shift, ctrl: ctrl, alt: alt)
  of PageDown: result = PageDown(shift: shift, ctrl: ctrl, alt: alt)
  of F1: result = F1(shift: shift, ctrl: ctrl, alt: alt)
  of F2: result = F2(shift: shift, ctrl: ctrl, alt: alt)
  of F3: result = F3(shift: shift, ctrl: ctrl, alt: alt)
  of F4: result = F4(shift: shift, ctrl: ctrl, alt: alt)
  of F5: result = F5(shift: shift, ctrl: ctrl, alt: alt)
  of F6: result = F6(shift: shift, ctrl: ctrl, alt: alt)
  of F7: result = F7(shift: shift, ctrl: ctrl, alt: alt)
  of F8: result = F8(shift: shift, ctrl: ctrl, alt: alt)
  of F9: result = F9(shift: shift, ctrl: ctrl, alt: alt)
  of F10: result = F10(shift: shift, ctrl: ctrl, alt: alt)
  of F11: result = F11(shift: shift, ctrl: ctrl, alt: alt)
  of F12: result = F12(shift: shift, ctrl: ctrl, alt: alt)
  of Tab: result = Tab(shift: shift, ctrl: ctrl, alt: alt)
  of Insert: result = Insert(shift: shift, ctrl: ctrl, alt: alt)

proc `==`*(a, b: KeyEvent): bool =
  if a.kindOf != b.kindOf or a.shift != b.shift or a.ctrl != b.ctrl or
      a.alt != b.alt:
    return false
  case a:
  of Letter(ch):
    case b:
    of Letter(ch2): result = ch == ch2
    else: result = false
  of Text(text):
    case b:
    of Text(text2): result = text == text2
    else: result = false
  else:
    result = true
