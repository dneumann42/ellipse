import std/unittest
import ellipse/input/[chords, keymaps]

suite "chord parsing":
  test "plain text and letter chords":
    check parseChord("x") == Chord(kind: Text, ch: 'x')
    check parseChord("X") == Chord(kind: Text, ch: 'X')
    check parseChord("Ctrl+Shift+S") ==
      Chord(kind: Letter, ch: 's', ctrl: true, shift: true)
    check parseChord("control+alt+Delete") ==
      Chord(kind: Delete, ctrl: true, alt: true)
    check parseChord("Esc") == Chord(kind: Escape)
    check parseChord("PgDn") == Chord(kind: PageDown)

  test "plus and other named keys":
    check parseChord("+") == Chord(kind: Text, ch: '+')
    check parseChord("Ctrl++") == Chord(kind: Letter, ch: '+', ctrl: true)
    check parseChord("Ctrl+Plus") == Chord(kind: Letter, ch: '+', ctrl: true)
    check parseChord("Alt+minus") == Chord(kind: Letter, ch: '-', alt: true)
    check parseChord("Space") == Chord(kind: Text, ch: ' ')

  test "unparsable specs are None":
    check parseChord("").kind == None
    check parseChord("Ctrl+").kind == None
    check parseChord("Hyper+X").kind == None
    check parseKeys("Ctrl+X BogusKey") == newSeq[Chord]()
    check parseKeys("").len == 0

  test "sequences keep order":
    let keys = parseKeys("Ctrl+X b")
    check keys.len == 2
    check keys[0] == Chord(kind: Letter, ch: 'x', ctrl: true)
    check keys[1] == Chord(kind: Text, ch: 'b')

  test "matches":
    let ctrlPlus = parseChord("Ctrl++")
    # Ctrl+Plus also matches the '=' key (no shift needed there)
    check matches(KeyEvent(kind: Letter, ch: '=', ctrl: true), ctrlPlus)
    check matches(KeyEvent(kind: Letter, ch: '+', ctrl: true), ctrlPlus)
    check not matches(KeyEvent(kind: Letter, ch: '+'), ctrlPlus)
    # text chords match the character alone, shift already in it
    check matches(KeyEvent(kind: Text, text: "A", shift: true), parseChord("A"))
    check not matches(KeyEvent(kind: Text, text: "a"), parseChord("A"))
    check not matches(KeyEvent(kind: Text, text: "ab"), parseChord("a"))
    # named keys need the modifiers to line up
    check matches(KeyEvent(kind: Escape, ctrl: true), parseChord("Ctrl+Escape"))
    check not matches(KeyEvent(kind: Escape), parseChord("Ctrl+Escape"))
    check not matches(KeyEvent(kind: Text, text: "x"), parseChord("bogus"))

  test "pressed scans a frame":
    let evs = @[KeyEvent(kind: Text, text: "a"),
                KeyEvent(kind: Letter, ch: 's', ctrl: true)]
    check pressed(evs, "Ctrl+S")
    check not pressed(evs, "Ctrl+B")
    check not pressed(newSeq[KeyEvent](), "Ctrl+S")

suite "keymaps":
  setup:
    clearKeymaps()
    cancelKeySequence()

  test "single chord runs and eats the key":
    var hits = 0
    var m: Keymap
    m.name = "m"
    bindKey(m, "Ctrl+S", proc () = inc hits)
    installKeymap(m)
    var keys = @[KeyEvent(kind: Letter, ch: 's', ctrl: true),
                 KeyEvent(kind: Text, text: "x")]
    runKeymaps(keys)
    check hits == 1
    check keys == @[KeyEvent(kind: Text, text: "x")]

  test "unbound keys pass through":
    var m: Keymap
    m.name = "m"
    bindKey(m, "Ctrl+S", proc () = discard)
    installKeymap(m)
    var keys = @[KeyEvent(kind: Text, text: "y")]
    runKeymaps(keys)
    check keys.len == 1

  test "two-chord sequence waits, then fires":
    var hits = 0
    var m: Keymap
    m.name = "m"
    bindKey(m, "Ctrl+X b", proc () = inc hits)
    installKeymap(m)
    var first = @[KeyEvent(kind: Letter, ch: 'x', ctrl: true)]
    runKeymaps(first)
    check hits == 0
    check first.len == 0  # swallowed while the prefix waits
    check pendingKeys() == "Ctrl+X"
    var second = @[KeyEvent(kind: Text, text: "b")]
    runKeymaps(second)
    check hits == 1
    check pendingKeys() == ""

  test "a key that ends a dead prefix is swallowed, not replayed":
    var hits = 0
    var m: Keymap
    m.name = "m"
    bindKey(m, "Ctrl+X b", proc () = inc hits)
    installKeymap(m)
    var keys = @[KeyEvent(kind: Letter, ch: 'x', ctrl: true)]
    runKeymaps(keys)
    var stray = @[KeyEvent(kind: Text, text: "z")]
    runKeymaps(stray)
    check hits == 0
    check stray.len == 0
    check pendingKeys() == ""

  test "inactive keymap does not fire":
    var hits = 0
    var m: Keymap
    m.name = "m"
    m.active = proc (): bool = false
    bindKey(m, "Ctrl+S", proc () = inc hits)
    installKeymap(m)
    var keys = @[KeyEvent(kind: Letter, ch: 's', ctrl: true)]
    runKeymaps(keys)
    check hits == 0
    check keys.len == 1

  test "modal keymap hides the ones below it":
    var low, high = 0
    var below, top: Keymap
    below.name = "below"
    bindKey(below, "Ctrl+S", proc () = inc low)
    top.name = "top"
    top.modal = true
    bindKey(top, "Ctrl+B", proc () = inc high)
    installKeymap(below)
    installKeymap(top)
    var keys = @[KeyEvent(kind: Letter, ch: 's', ctrl: true)]
    runKeymaps(keys)
    check low == 0
    check keys.len == 1  # not consumed either: the modal just hides it
    var keys2 = @[KeyEvent(kind: Letter, ch: 'b', ctrl: true)]
    runKeymaps(keys2)
    check high == 1

  test "newest keymap wins a shared chord":
    var first, second = 0
    var a, b: Keymap
    a.name = "a"
    bindKey(a, "Ctrl+S", proc () = inc first)
    b.name = "b"
    bindKey(b, "Ctrl+S", proc () = inc second)
    installKeymap(a)
    installKeymap(b)
    var keys = @[KeyEvent(kind: Letter, ch: 's', ctrl: true)]
    runKeymaps(keys)
    check first == 0
    check second == 1

  test "reinstalling a name replaces in place":
    var hits = 0
    var m: Keymap
    m.name = "m"
    bindKey(m, "Ctrl+S", proc () = discard)
    installKeymap(m)
    var m2: Keymap
    m2.name = "m"
    bindKey(m2, "Ctrl+B", proc () = inc hits)
    installKeymap(m2)
    var keys = @[KeyEvent(kind: Letter, ch: 's', ctrl: true),
                 KeyEvent(kind: Letter, ch: 'b', ctrl: true)]
    runKeymaps(keys)
    check hits == 1
    check keys.len == 1

  test "uninstall and clear":
    var hits = 0
    var m: Keymap
    m.name = "m"
    bindKey(m, "Ctrl+S", proc () = inc hits)
    installKeymap(m)
    uninstallKeymap("m")
    var keys = @[KeyEvent(kind: Letter, ch: 's', ctrl: true)]
    runKeymaps(keys)
    check hits == 0
    check keys.len == 1
