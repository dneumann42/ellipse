## Keymaps: bindings run before the widget tree sees the keys.

{.push gcsafe.}

import ./chords

type
  KeyAction* = proc () {.closure.}
  KeyWhen* = proc (): bool {.closure.}

  Binding = object
    chords: seq[Chord]   ## one chord, or a sequence
    action: KeyAction

  Keymap* = object
    ## Bindings that run together. `active` (nil: always) switches the
    ## whole map, and `modal` makes it hide the keymaps installed before it
    ## while it is active.
    name*: string
    active*: KeyWhen
    modal*: bool
    bindings: seq[Binding]

var keymaps {.threadvar.}: seq[Keymap]
keymaps = @[]
var pending {.threadvar.}: seq[KeyEvent]
pending = @[]

func describe(ev: KeyEvent): string =
  if ev.ctrl: result.add "Ctrl+"
  if ev.alt: result.add "Alt+"
  if ev.shift and ev.kind != Text: result.add "Shift+"
  case ev.kind
  of Letter: result.add (if ev.ch in {'a'..'z'}: char(ord(ev.ch) - 32) else: ev.ch)
  of Text: result.add ev.text
  else:
    result.add $ev.kind

proc pendingKeys*(): string =
  ## The key sequence typed so far, `""` when none is: "Ctrl+X".
  for i, ev in pending:
    if i > 0: result.add ' '
    result.add describe(ev)

proc cancelKeySequence*() =
  pending.setLen(0)

proc bindKey*(m: var Keymap, chord: string, action: KeyAction) =
  ## Run `action` when `chord` goes down while `m` is active; `chord` may be
  ## a space-separated sequence ("Ctrl+X b"). A chord that does not parse is
  ## a programming error: it is reported and skipped.
  let cs = parseKeys(chord)
  if cs.len == 0:
    echo "ellipse/keys: keymap `", m.name, "`: cannot parse chord `",
      chord, "`"
    return
  m.bindings.add Binding(chords: cs, action: action)

proc installKeymap*(m: Keymap) =
  ## Put `m` on top of the keymap stack, replacing an installed keymap of
  ## the same name in place (it keeps its position).
  for i in 0 ..< keymaps.len:
    if keymaps[i].name == m.name:
      keymaps[i] = m
      return
  keymaps.add m

proc uninstallKeymap*(name: string) =
  var kept: seq[Keymap] = @[]
  for m in keymaps:
    if m.name != name:
      kept.add m
  keymaps = kept

proc clearKeymaps*() =
  keymaps.setLen(0)

proc isActive(m: Keymap): bool =
  let p = m.active
  if p == nil:
    return true
  p()

proc dispatchKey(ev: KeyEvent): bool =
  ## Run the first binding the typed sequence (`pending` and `ev`) matches,
  ## newest active keymap first, no further down than the topmost active
  ## modal one. A strict prefix of a binding waits for more keys; a key
  ## that ends a prefix nothing continues is swallowed.
  var typed = pending
  typed.add ev
  var prefix = false
  var i = keymaps.len - 1
  while i >= 0:
    if isActive(keymaps[i]):
      let bs = keymaps[i].bindings
      for b in bs:
        if b.chords.len < typed.len:
          continue
        var same = true
        for k in 0 ..< typed.len:
          if not matches(typed[k], b.chords[k]):
            same = false
            break
        if not same:
          continue
        if b.chords.len == typed.len:
          pending.setLen(0)
          let act = b.action
          act()
          return true
        prefix = true
      if keymaps[i].modal:
        break
    dec i
  if prefix:
    pending = typed
    return true
  if pending.len > 0:
    pending.setLen(0)
    return true
  false

proc runKeymaps*(keys: var seq[KeyEvent]) =
  ## Offer one frame's key events to the installed keymaps and take out
  ## the ones a binding handled. Call it before declaring widgets.
  if keymaps.len == 0 or keys.len == 0:
    return
  var kept: seq[KeyEvent] = @[]
  var taken = false
  for ev in keys:
    if dispatchKey(ev):
      taken = true
    else:
      kept.add ev
  if taken:
    keys = kept
