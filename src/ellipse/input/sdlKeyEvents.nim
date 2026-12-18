import sdl3
import ./keyevents
export keyevents

proc printable(cp: Keycode): bool =
  cp >= 32'u32 and cp != 127'u32 and (cp and 0x40000000'u32) == 0

proc keypadKey(scancode: Scancode; numLock: bool): tuple[kind: KeyEventKind, ch: char] =
  case scancode
  of SCANCODE_KP_DIVIDE: (Text, '/')
  of SCANCODE_KP_MULTIPLY: (Text, '*')
  of SCANCODE_KP_MINUS: (Text, '-')
  of SCANCODE_KP_PLUS: (Text, '+')
  of SCANCODE_KP_1 .. SCANCODE_KP_9, SCANCODE_KP_0, SCANCODE_KP_PERIOD:
    let d =
      if scancode == SCANCODE_KP_0: '0'
      elif scancode == SCANCODE_KP_PERIOD: '.'
      else: char(ord('1') + int(scancode) - int(SCANCODE_KP_1))
    if numLock:
      (Text, d)
    else:
      case d
      of '1': (End, '\0')
      of '2': (Down, '\0')
      of '3': (PageDown, '\0')
      of '4': (Left, '\0')
      of '6': (Right, '\0')
      of '7': (Home, '\0')
      of '8': (Up, '\0')
      of '9': (PageUp, '\0')
      of '0': (Insert, '\0')
      of '.': (Delete, '\0')
      else: (None, '\0')
  else: (None, '\0')

proc chordChar(scancode: Scancode): char =
  ## By position (QWERTY letters/digits, so Ctrl+Z stays put anywhere),
  ## else layout unshifted symbol; 0 = types nothing. Digit 0 wraps via mod 10.
  if scancode >= SCANCODE_A and scancode <= SCANCODE_Z:
    return char(ord('a') + int(scancode) - int(SCANCODE_A))
  if scancode >= SCANCODE_1 and scancode <= SCANCODE_0:
    return char(ord('0') + (int(scancode) - int(SCANCODE_1) + 1) mod 10)
  let cp = getKeyFromScancode(scancode, Keymod(0), false)
  if printable(cp) and cp < 127'u32:
    return char(cp)
  return '\0'

proc keyEventFor*(scancode: Scancode; modifiers: Keymod): KeyEvent =
  ## Named keys keep kind under any modifiers. AltGr (Mode) is not Alt:
  ## it picks a layout level. Plain printables = None here; text arrives
  ## separately via EVENT_TEXT_INPUT, already layout-applied.
  let m = uint32(modifiers)
  let mode = (m and KMOD_MODE) != 0
  result = KeyEvent(kind: None,
    shift: (m and KMOD_SHIFT) != 0,
    ctrl: (m and KMOD_CTRL) != 0,
    alt: (m and KMOD_ALT) != 0 and not mode)
  case scancode
  of SCANCODE_RETURN, SCANCODE_KP_ENTER: result.kind = Enter
  of SCANCODE_ESCAPE: result.kind = Escape
  of SCANCODE_TAB: result.kind = Tab
  of SCANCODE_BACKSPACE: result.kind = Backspace
  of SCANCODE_DELETE: result.kind = Delete
  of SCANCODE_INSERT: result.kind = Insert
  of SCANCODE_HOME: result.kind = Home
  of SCANCODE_END: result.kind = End
  of SCANCODE_PAGEUP: result.kind = PageUp
  of SCANCODE_PAGEDOWN: result.kind = PageDown
  of SCANCODE_RIGHT: result.kind = Right
  of SCANCODE_LEFT: result.kind = Left
  of SCANCODE_DOWN: result.kind = Down
  of SCANCODE_UP: result.kind = Up
  of SCANCODE_F1: result.kind = F1
  of SCANCODE_F2: result.kind = F2
  of SCANCODE_F3: result.kind = F3
  of SCANCODE_F4: result.kind = F4
  of SCANCODE_F5: result.kind = F5
  of SCANCODE_F6: result.kind = F6
  of SCANCODE_F7: result.kind = F7
  of SCANCODE_F8: result.kind = F8
  of SCANCODE_F9: result.kind = F9
  of SCANCODE_F10: result.kind = F10
  of SCANCODE_F11: result.kind = F11
  of SCANCODE_F12: result.kind = F12
  else:
    let pad = keypadKey(scancode, (m and KMOD_NUM) != 0)
    if pad.kind != None and pad.kind != Text:
      result.kind = pad.kind
    elif result.ctrl or result.alt:
      let ch = if pad.kind == Text: pad.ch else: chordChar(scancode)
      if ch != '\0':
        result.kind = Letter
        result.ch = ch
