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
  let shift = (m and KMOD_SHIFT) != 0
  let ctrl = (m and KMOD_CTRL) != 0
  let alt = (m and KMOD_ALT) != 0 and not mode
  var kind: KeyEventKind = None
  var ch = '\0'
  case scancode
  of SCANCODE_RETURN, SCANCODE_KP_ENTER: kind = Enter
  of SCANCODE_ESCAPE: kind = Escape
  of SCANCODE_TAB: kind = Tab
  of SCANCODE_BACKSPACE: kind = Backspace
  of SCANCODE_DELETE: kind = Delete
  of SCANCODE_INSERT: kind = Insert
  of SCANCODE_HOME: kind = Home
  of SCANCODE_END: kind = End
  of SCANCODE_PAGEUP: kind = PageUp
  of SCANCODE_PAGEDOWN: kind = PageDown
  of SCANCODE_RIGHT: kind = Right
  of SCANCODE_LEFT: kind = Left
  of SCANCODE_DOWN: kind = Down
  of SCANCODE_UP: kind = Up
  of SCANCODE_F1: kind = F1
  of SCANCODE_F2: kind = F2
  of SCANCODE_F3: kind = F3
  of SCANCODE_F4: kind = F4
  of SCANCODE_F5: kind = F5
  of SCANCODE_F6: kind = F6
  of SCANCODE_F7: kind = F7
  of SCANCODE_F8: kind = F8
  of SCANCODE_F9: kind = F9
  of SCANCODE_F10: kind = F10
  of SCANCODE_F11: kind = F11
  of SCANCODE_F12: kind = F12
  else:
    let pad = keypadKey(scancode, (m and KMOD_NUM) != 0)
    if pad.kind != None and pad.kind != Text:
      kind = pad.kind
    elif ctrl or alt:
      ch = if pad.kind == Text: pad.ch else: chordChar(scancode)
      if ch != '\0':
        kind = Letter
  result = fromKind(kind, shift = shift, ctrl = ctrl, alt = alt, ch = ch)
