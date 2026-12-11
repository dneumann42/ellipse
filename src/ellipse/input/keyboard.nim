## Polled keyboard state. The scancode names sdl3 uses stop in this file:
## a game asks for keys by name and never imports sdl3 itself, so the input
## backend can be swapped without touching the game.
{.push gcsafe.}

import sdl3

type
  Key* = enum
    ## Named for what is printed on the cap; digits are `Digit1` and so on.
    A, B, C, D, E, F, G, H, I, J, K, L,
    M, N, O, P, Q, R, S, T, U, V, W, X,
    Y, Z,
    Digit1, Digit2, Digit3, Digit4, Digit5, Digit6, Digit7, Digit8, Digit9, Digit0,
    F1, F2, F3, F4, F5, F6, F7, F8, F9, F10,
    F11, F12,
    Up, Down, Left, Right,
    Space, Enter, Escape, Tab, Backspace, Delete, Insert,
    Home, End, PageUp, PageDown,
    Minus, Equals, LeftBracket, RightBracket, Backslash,
    Semicolon, Quote, Grave, Comma, Period, Slash,
    LShift, RShift, LCtrl, RCtrl, LAlt, RAlt, LGui,
    RGui

proc scancodeOf(key: Key): Scancode =
  case key
  of A: SCANCODE_A
  of B: SCANCODE_B
  of C: SCANCODE_C
  of D: SCANCODE_D
  of E: SCANCODE_E
  of F: SCANCODE_F
  of G: SCANCODE_G
  of H: SCANCODE_H
  of I: SCANCODE_I
  of J: SCANCODE_J
  of K: SCANCODE_K
  of L: SCANCODE_L
  of M: SCANCODE_M
  of N: SCANCODE_N
  of O: SCANCODE_O
  of P: SCANCODE_P
  of Q: SCANCODE_Q
  of R: SCANCODE_R
  of S: SCANCODE_S
  of T: SCANCODE_T
  of U: SCANCODE_U
  of V: SCANCODE_V
  of W: SCANCODE_W
  of X: SCANCODE_X
  of Y: SCANCODE_Y
  of Z: SCANCODE_Z
  of Digit1: SCANCODE_1
  of Digit2: SCANCODE_2
  of Digit3: SCANCODE_3
  of Digit4: SCANCODE_4
  of Digit5: SCANCODE_5
  of Digit6: SCANCODE_6
  of Digit7: SCANCODE_7
  of Digit8: SCANCODE_8
  of Digit9: SCANCODE_9
  of Digit0: SCANCODE_0
  of F1: SCANCODE_F1
  of F2: SCANCODE_F2
  of F3: SCANCODE_F3
  of F4: SCANCODE_F4
  of F5: SCANCODE_F5
  of F6: SCANCODE_F6
  of F7: SCANCODE_F7
  of F8: SCANCODE_F8
  of F9: SCANCODE_F9
  of F10: SCANCODE_F10
  of F11: SCANCODE_F11
  of F12: SCANCODE_F12
  of Up: SCANCODE_UP
  of Down: SCANCODE_DOWN
  of Left: SCANCODE_LEFT
  of Right: SCANCODE_RIGHT
  of Space: SCANCODE_SPACE
  of Enter: SCANCODE_RETURN
  of Escape: SCANCODE_ESCAPE
  of Tab: SCANCODE_TAB
  of Backspace: SCANCODE_BACKSPACE
  of Delete: SCANCODE_DELETE
  of Insert: SCANCODE_INSERT
  of Home: SCANCODE_HOME
  of End: SCANCODE_END
  of PageUp: SCANCODE_PAGEUP
  of PageDown: SCANCODE_PAGEDOWN
  of Minus: SCANCODE_MINUS
  of Equals: SCANCODE_EQUALS
  of LeftBracket: SCANCODE_LEFTBRACKET
  of RightBracket: SCANCODE_RIGHTBRACKET
  of Backslash: SCANCODE_BACKSLASH
  of Semicolon: SCANCODE_SEMICOLON
  of Quote: SCANCODE_APOSTROPHE
  of Grave: SCANCODE_GRAVE
  of Comma: SCANCODE_COMMA
  of Period: SCANCODE_PERIOD
  of Slash: SCANCODE_SLASH
  of LShift: SCANCODE_LSHIFT
  of RShift: SCANCODE_RSHIFT
  of LCtrl: SCANCODE_LCTRL
  of RCtrl: SCANCODE_RCTRL
  of LAlt: SCANCODE_LALT
  of RAlt: SCANCODE_RALT
  of LGui: SCANCODE_LGUI
  of RGui: SCANCODE_RGUI

proc keyHeld*(key: Key): bool =
  ## False when there is no keyboard state to read at all -- no window
  ## yet, no keyboard on the box.
  var numkeys: cint
  let keys = getKeyboardState(numkeys)
  if keys.isNil:
    return false
  keys[scancodeOf(key).int]
