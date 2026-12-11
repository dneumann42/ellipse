## Keyboard shortcuts: chords written the way menus print them, gathered
## into keymaps that run before the widget tree sees the keys.
##
## A binding may be a key *sequence*, chords separated by spaces, as in
## Emacs: `bindKey(m, "Ctrl+X b", ...)`. Its first chord starts the sequence
## and is taken from the widgets; the next key either continues it, finishes
## it (the action runs), or -- bound to nothing after the prefix -- cancels
## it and is swallowed. `pendingKeys` names the prefix typed so far.
##
## `runKeymaps` takes one frame's `seq[KeyEvent]` (a `WidgetInput.keys`)
## and removes the events a binding handled.

import ./chords
import ./keymaps
import ./keyevents
export chords, keymaps, keyevents
