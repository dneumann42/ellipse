## Chord parsing: written the way menus print them (`Ctrl+Shift+S`).

{.push gcsafe.}

import std/strutils
import ./keyevents
export keyevents

type
  Chord* = object
    ## `kind == None` marks a chord that did not parse.
    kind*: KeyEventKind
    ch*: char      ## the key's character: Letter (a chord) or Text
    ctrl*, shift*, alt*: bool

func lowerAscii(s: string): string =
  result = ""
  for c in s:
    if c >= 'A' and c <= 'Z':
      result.add char(ord(c) + 32)
    else:
      result.add c

func namedKey(name: string): KeyEventKind =
  case name
  of "enter", "return": Enter
  of "escape", "esc": Escape
  of "tab": Tab
  of "backspace": Backspace
  of "delete", "del": Delete
  of "insert", "ins": Insert
  of "left": Left
  of "right": Right
  of "up": Up
  of "down": Down
  of "home": Home
  of "end": End
  of "pageup", "pgup": PageUp
  of "pagedown", "pgdn": PageDown
  of "f1": F1
  of "f2": F2
  of "f3": F3
  of "f4": F4
  of "f5": F5
  of "f6": F6
  of "f7": F7
  of "f8": F8
  of "f9": F9
  of "f10": F10
  of "f11": F11
  of "f12": F12
  else: None

proc parseChord*(spec: string): Chord =
  ## `"Ctrl+Shift+S"` -> its `Chord`. A chord that does not parse has
  ## `kind == None`. A '+' right after a separator (or alone) is the key
  ## itself: "Ctrl++" and "+" both name plus. For Text chords Shift is
  ## already in `ch`.
  result = Chord(kind: None)
  var parts: seq[string] = @[]
  var cur = ""
  var i = 0
  while i < spec.len:
    let c = spec[i]
    if c == '+' and cur.len > 0:
      parts.add cur
      cur = ""
    else:
      cur.add c
    inc i
  if cur.len > 0:
    parts.add cur
  if parts.len == 0:
    return
  var ctrl = false
  var shift = false
  var alt = false
  var j = 0
  while j < parts.len - 1:
    case lowerAscii(parts[j])
    of "ctrl", "control": ctrl = true
    of "shift": shift = true
    of "alt": alt = true
    else: return
    inc j
  let key = parts[^1]
  let lk = lowerAscii(key)
  var ch = '\0'
  if key.len == 1:
    ch = lk[0]
  elif lk == "plus":
    ch = '+'
  elif lk == "minus":
    ch = '-'
  elif lk == "space":
    ch = ' '
  if ch != '\0':
    if ctrl or alt:
      result = Chord(kind: Letter, ch: ch, ctrl: ctrl, shift: shift, alt: alt)
    else:
      result = Chord(kind: Text, ch: (if key.len == 1: key[0] else: ch))
    return
  let k = namedKey(lk)
  if k != None:
    result = Chord(kind: k, ctrl: ctrl, shift: shift, alt: alt)

proc matches*(ev: KeyEvent, c: Chord): bool =
  ## True when `ev` is `c`. Text chords match on `ch` alone (Shift is in
  ## the character); Ctrl+Plus also matches the '=' key.
  case c.kind
  of None:
    false
  of Letter:
    if ev.kind != Letter or ev.ctrl != c.ctrl or ev.alt != c.alt:
      false
    elif c.ch == '+':
      ev.ch == '+' or ev.ch == '='
    else:
      ev.ch == c.ch and ev.shift == c.shift
  of Text:
    ev.kind == Text and ev.text.len == 1 and ev.text[0] == c.ch
  else:
    ev.kind == c.kind and ev.ctrl == c.ctrl and ev.alt == c.alt and
      ev.shift == c.shift

proc parseKeys*(spec: string): seq[Chord] =
  ## `"Ctrl+X b"` -> its chords, in order. Empty when any chord does not
  ## parse (or there is none).
  for part in spec.split(' '):
    if part.len == 0:
      continue
    let c = parseChord(part)
    if c.kind == None:
      return @[]
    result.add c

proc pressed*(evs: openArray[KeyEvent]; chord: string): bool =
  ## Whether `chord` went down among `evs`; a one-off check that needs no keymap.
  let c = parseChord(chord)
  for ev in evs:
    if matches(ev, c):
      return true
  false
