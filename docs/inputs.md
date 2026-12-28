# Handling input — pointer, keyboard, actions, and forms

Ellipse rebuilds the widget tree every frame (`buildUi`), and input
is sampled while the tree is built. There are four layers, from
highest to lowest level. Pick the highest one that fits:

| Layer | Mechanism | Use it for |
|---|---|---|
| Controls | `var` bindings on input widgets (`TextField`, `Switch`, `Slider`, …) | storing a value |
| Widget events | `event Pressed`, `handleEvents`, `emit`/`emits` | reacting to a change (log, side effect, submit) |
| Queries | `activated`, `hovered`, `focused`, `pressIn`, `input.keys`, `ui.pressed("ctrl+s")` | custom widgets, drags, shortcuts |
| Actions | `defineActions` / `bindAction` / `Action.pressed` | app- and game-level hotkeys, gamepads |

The golden rules:

- **State lives outside the widget tree.** Widgets are rebuilt every
  frame; a value stored in a local `var` inside a widget proc resets
  on the next frame. Bind controls to a field of your plugin state
  (or a `Watched[T]` cell, see below) and pass that state in.
- **Locals are per-frame flags only.** `var hit = false`, collect an
  event, apply it, done — all within the same build.
- **The binding already wrote.** `Switch`/`Checkbox` flip your `bool`
  themselves; `ComboBox` writes your `int`. Events are for reactions,
  never for applying the value a second time.
- **Ids are forever.** Give every interactive widget a stable
  `widgetId("section/name")`. Bounds, focus, edit state, and events
  are all keyed by it.

## 1. Binding values directly

Most input widgets take the value by `var` and write it in place.
You own the storage; the widget never keeps a copy of the value
(only transient edit state such as the caret).

```nim
type AppState = object
  name: string
  admin: bool
  role: int

widget PersonRow(state: var AppState) -> WidgetNode {.Region.}:
  let nameField = TextField(widgetId("form/name"), state.name, "Grace Hopper")
  let adminBox = Switch(widgetId("form/admin"), "Administrator", state.admin)
  let roleBox = ComboBox(widgetId("form/role"), "form/role",
    ["Engineer", "Designer", "Support"], state.role)
  column([nameField, adminBox, roleBox], gap = 8'px, align = AlignStart)
```

Typing in the field updates `state.name` live; clicking the switch
flips `state.admin`. Writing the field from code (a reset button, a
load) is just an assignment — the widget shows the new value on the
next frame.

### The control reference

| Widget | Call shape | Writes | Emits |
|---|---|---|---|
| `TextField(id, value: var string, placeholder = "", width = 300'f32)` | single line | on every edit | `TextChanged(text)`, `TextCommitted(text)` |
| `MultilineField(id, value: var string, placeholder = "", width, rows = 3, maxLines = 6, grow)` | multi-line | on every edit | `TextChanged`, `TextCommitted` |
| `IntNumberField(key, value: var int, step = 1, minimum, maximum)` | digits + `−`/`+` steppers | parsed edits, steps, wheel | `NumberChanged` (via `NumberField`) |
| `NumberField(id, key, value: var float, step, minimum, maximum, decimals = 2, width, stepper = true)` | as above, float | clamped to `[minimum, maximum]` | `NumberChanged(value)` |
| `Slider(id, key, value: var float, minimum = 0.0, maximum = 1.0, step = 0.0, width, enabled = true)` | drag, click, arrows, wheel | quantized if `step > 0` | `SliderChanged(value)` |
| `Checkbox(id, label, checked: var bool)` | click / activation | flipped | `Toggled(on)` |
| `Switch(id, label, on: var bool)` | click / activation | flipped | `Toggled(on)` |
| `ComboBox(id, key, labels, selected: var int, placeholder = "Pick one", width)` | popup list, auto-scrolls when long | chosen index | `Picked(index)` |
| `MultiSelect(id, key, labels, selection: var Selection, placeholder, width)` | popup checklist, stays open while toggling | bit in the set | `Picked(index)` per flip |
| `TabStrip(key, labels, selected: var int)` | segmented row | chosen index | `Picked(index)` |
| `Button(id, label, selected = false, width, height, enabled = true, flat)` | click | — | `Pressed` |

Conventions worth copying from the gallery (`apps/gallery`):

- `ComboBox`, `MultiSelect`, `Slider`, `NumberField` take the pair
  `(widgetId(key), key)` — the string key derives child ids
  (popup, rows, thumbs) so all pieces share one namespace.
- `IntNumberField` and `TabStrip` take just the string key.
- Out-of-range selection renders the placeholder: init a required
  combo to `-1` and it shows `"Choose a team"` until picked.

Behaviour details that save debugging later:

- **Text fields** commit on Enter (single-line) and on blur;
  **Escape cancels** back to the value at focus time. While focused,
  invalid intermediate text (e.g. a half-typed number) never reaches
  your variable for `NumberField`: unparseable text is ignored and
  the last good value kept; parsed values clamp to min/max.
- **Number fields**: `↑`/`↓` step, mouse wheel steps (and steals the
  wheel from any scroll container under the pointer, like a native
  spinbox), Shift multiplies the step by 10, Enter commits and
  leaves the field.
- **Slider**: drag/click on the track, arrows, PageUp/PageDown,
  Home/End, wheel; Shift = 10×. `step = 0` is continuous. The stored
  value is only clamped/quantized when interaction writes it — a
  programmatic out-of-range value paints clamped but is not
  rewritten underneath you.
- **Checkboxes/switches/buttons** also activate from the keyboard
  when focused (Enter/Space) — see `activated` below.

### `Watched[T]` cells and `bound()`

Plain fields are written through the `var` chain. When other regions
must rerun because a value changed *elsewhere* (a counter incremented
by a shortcut, a form reset by a submit button), store it in a
`Watched[T]` cell instead. Declare interest with `watches`, read with
`.value`, write with `:=`:

```nim
type AppState = object
  count: Watched[int]
  title: Watched[string]

proc initAppState(): AppState =
  AppState(count: watched(0), title: watched(""))

widget CounterView(state: var AppState) -> WidgetNode {.Region.}:
  watches state.count
  var plus = false
  let increment = Button(widgetId("counter/plus"), "+", width = 44'px):
    event Pressed:
      plus = true
  if plus:
    state.count := state.count.value + 1
  currentUi().gui.build:
    row(gap = 10'px, align = AlignCenter):
      Label($state.count.value, size = 40'f32, height = 54'f32)
      increment
```

A `Watched[T]` also plugs straight into a control with `bound()`:
the template copies the cell into a local `var`, builds the widget
against the local, and writes it back (`cell := local`) — one line,
no manual sync:

```nim
widget BoundFields(state: var AppState) -> WidgetNode {.Region.}:
  watches state.title, state.count
  let field = state.title.bound(text):
    TextField(widgetId("bound/title"), text, "Type here", width = 220)
  let qty = state.count.bound(value):
    IntNumberField("bound/count", value, 1, 0, 99)
  row([Labeled("Title", field), Labeled("Quantity", qty)],
    gap = 16'px, align = AlignStart)
```

Two companion templates on the same cell:

- `cell.change(x): body` — copy out, mutate `x`, write back. Use for
  editing a whole `Watched[SomeObject]` in a submit handler.
- Compare before/after a `bound()` call to run a side effect when
  the user changes a value (the gallery's animation-speed field
  applies the new speed only when the bound value actually moved).
  Note the widget already wrote the cell via `bound()` — you are
  observing, not applying.

```nim
widget SpeedField(state: var AppState) -> WidgetNode {.Region.}:
  watches state.speed
  let before = state.speed.value
  let field = state.speed.bound(speed):
    NumberField(widgetId("controls/animspeed"), "controls/animspeed",
                speed, 0.25, 0.25, 4.0)
  if state.speed.value != before:
    state.submitted.add "speed " & $state.speed.value & "x"
  Labeled("Animation speed", field)
```

Never pass `cell.value.field` as a `var` argument — `.value` is a
`lent` borrow and controls need writable storage. Go through
`bound()`/`change()`, or bind plain fields.

## 2. Buttons and the `Pressed` event

A `Button` carries no value; it reports `Pressed`. The idiom —
used all over the gallery — is a tiny helper that turns the event
into a `var bool` flag your caller checks after building:

```nim
proc actionBtn(id: WidgetId; label: string; fired: var bool;
               selected = false; width = Length()): WidgetNode =
  var hit = false
  result = Button(id, label, selected = selected, width = width):
    event Pressed:
      hit = true
  if hit: fired = true
```

Use it anywhere instead of threading event handlers through:

```nim
var save = false
let saveBtn = actionBtn(widgetId("form/save"), "Save person", save,
  selected = true)
if save:
  state.submitted.add state.form.value.draft.name
```

For a one-off button you can inline the same shape (this is the
pattern the counter above uses): build the `Button` with an
`event Pressed:` body setting a local flag, then act on the flag
below the call. The flag is consumed in the same frame — that is
the whole contract.

`selected = true` paints the button as the accent/default action;
`enabled = false` greys it out and ignores input.

## 3. Widget events: `emit`, `emits`, `handleEvents`

Input widgets declare the events they can emit (`emits Toggled`,
`emits Picked(index)`, `emits TextChanged`, …). To react, wrap the
widget call in `handleEvents:` with `event Name(e):` handlers.
Collect results into locals and apply them *after* the widget call:

```nim
widget ObservedFields(state: var AppState) -> WidgetNode {.Region.}:
  var flips: seq[tuple[index: int, on: bool]]
  var switchNode: WidgetNode
  handleEvents:
    event Toggled(e):
      flips.add (0, e.on)
    switchNode = Switch(widgetId("obs/admin"), "Administrator",
      state.adminFlag)
  for flip in flips:
    state.submitted.add(if flip.on: "admin on" else: "admin off")
```

Why collect-then-apply? Handlers run while the emitting widget is
being built. Mutating shared state mid-build can change what later
widgets in the same frame read; collecting into a local and applying
right after keeps one pass consistent (this is exactly how
`MultiSelect` itself applies checkbox flips). The `var` binding has
already been updated by the widget (`state.adminFlag` flipped), so
the event is for reactions: logging, enabling a dependent control,
marking a form dirty.

Payloads worth knowing:

| Event | Payload | From |
|---|---|---|
| `Pressed` | (none) | `Button`, table cells |
| `Toggled` | `on: bool` | `Checkbox`, `Switch`, `Collapser` |
| `Picked` | `index: int` | `ComboBox`, `MultiSelect`, `TabStrip`, `Table` |
| `TextChanged` / `TextCommitted` | `text: string` | `TextField`, `MultilineField` |
| `NumberChanged` | `value: float` | `NumberField`, `IntNumberField` |
| `SliderChanged` | `value: float` | `Slider` |
| `MenuPicked` | `label: string` | `MenuTree` |
| `DialogDismissed` / `DialogClosed` | `reason: string` / (none) | `Modal` |

`TextCommitted` fires on Enter and on blur; `TextChanged` on every
edit. Prefer `TextCommitted` for "user finished this field"
reactions (search-as-you-type is the legitimate use of
`TextChanged`).

You can emit your own events from custom widgets: declare
`emits MyEvent` in the widget body and `emit MyEvent(id: id, …)`
when it happens; callers use `handleEvents` the same way.

## 4. Low-level queries (custom widgets)

When a stock control is not enough, widget procs can query the
interaction state directly. These are ambient inside widget bodies
(and inside `ui.build:`):

| Query | Meaning |
|---|---|
| `activated(id)` | clicked by pointer **or** Enter/Space while focused |
| `clicked(id)` | pointer click landed (press, unoccluded, top layer) |
| `hovered(id)` | pointer is over the widget |
| `focused(id)` / `isFocused(id)` | widget holds keyboard focus |
| `gainedFocus(id)` | gained focus this frame |
| `visualState(id, enabled = true)` | `Normal`/`Hovered`/`Depressed`/`Focused`/`Disabled` |
| `pressIn(id)` | `Option[Vec2]` — press point this frame, if it landed here |
| `capture(id, cursor)` | keep receiving the held pointer until release |
| `capturing(id)` | `Option[Vec2]` — current pointer position while captured |
| `takeWheelOver(id)` | consume this frame's wheel delta over the widget (returns `vec2(0,0)` if taken/not over) |
| `takeKey(Escape)` | consume a pending key stroke of that kind |
| `input.hasKey(Enter)` | peek without consuming |

A minimal custom push-button, with the standard styling helpers
(`controlFill`/`controlBorder` give you all four visual states):

```nim
widget PressPad(state: var AppState) -> WidgetNode {.Region.}:
  let id = widgetId("pad")
  if activated(id):
    state.count := state.count.value + 1
  let vst = visualState(id)
  let caption = if vst == WidgetState.Depressed: "held"
                elif hovered(id): "hovered"
                else: "press me"
  currentUi().gui.build:
    box(id, id = id, width = 120'px, height = 36'px):
      fill(controlFill(id, false))
      textPaint(caption, 14, theme.text)
```

Mark such widgets `{.Focusable, Interactive, Region.}` if they
should join Tab navigation and get press semantics (as `Button`
does), or just `{.Region.}` for display-with-a-query widgets.

### Drags: press, capture, follow

`capture` is the drag primitive: after a press inside the widget,
call it once; you then receive `capturing(id)` (the live pointer
position) every frame until release, even outside your bounds:

```nim
widget DragStrip(state: var AppState) -> WidgetNode {.Region.}:
  let id = widgetId("drag/strip")
  var active = false
  if pressIn(id).isSome:
    capture(id, CursorKind.EwResize)
    active = true
  if capturing(id).isSome:
    active = true
  if active:
    state.count := state.count.value + 1
  currentUi().gui.build:
    box(id, id = id, width = 180'px, height = 28'px):
      fill(theme.field)
      textPaint("drag me", 14, theme.text)
```

This is the same shape as `Slider`'s thumb handling (it also
registers the press before first layout so a widget that just
appeared is immediately draggable). For richer drags (ghost
previews, drop targets), build on `capturing` + your own drag state
in the plugin state.

## 5. Keyboard

Three granularities:

**Per-widget strokes** — iterate `input.keys` in a widget proc.
This is how shortcuts scoped to a region, and custom key handling
in controls, work:

```nim
widget Shortcuts(state: var AppState) -> WidgetNode {.Region.}:
  for stroke in input.keys:
    case stroke:
    of Letter(ch):
      if stroke.ctrl:
        case ch:
        of 's': state.submitted.add "saved"
        else: discard
    else: discard
  Label("Ctrl+S to save", size = 13, height = 22)
```

**Chords anywhere in `buildUi`** — `ui.pressed("ctrl+s")` parses a
chord string (`"ctrl+shift+p"`, `"alt+enter"`, …) against this
frame's key events; `ui.released(chord)` for the up-edge:

```nim
proc buildUi(ui: var WidgetUi, root: var WidgetNode,
             state: var AppState) =
  if ui.pressed("ctrl+s"):
    state.submitted.add "saved (chord)"
  root = ui.build:
    ...
```

**Consumption** — `takeKey(kind)` removes the first matching stroke
from this frame's queue and returns whether it found one. Popups
use it for Escape (close on Esc without the key leaking to widgets
behind); use it when your widget claims a key:

```nim
if currentPopup() == id and takeKey(Escape):
  setCurrentPopup(WidgetId())
```

### Focus

All `Focusable` widgets (every input control above) participate
automatically: Tab moves forward, Shift+Tab back, clicking focuses,
and only the modal/layer focus chain of the topmost surface receives
keys. `focused(id)` tells you who holds it; `blur()` releases it
(text and number fields blur themselves on commit). The canonical
form-submit shortcut is Enter while a field is focused:

```nim
if input.hasKey(Enter) and focused(widgetId("form/name")):
  save = true
```

### Text editing keys

Text and multiline fields share one editor (`editField` in
`src/ellipse/ui/widgets/editing.nim`):

| Key | Effect |
|---|---|
| typing, Backspace, Delete | edit; deletes the selection if any |
| `←`/`→`, `Home`, `End`, `↑`/`↓` (multiline) | move caret (Shift extends selection) |
| `Ctrl`/`Alt` + `←`/`→` | jump by word |
| `Ctrl+A` / `Ctrl+E` / `Ctrl+B` / `Ctrl+F` | line start / end / char back / char forward |
| `Ctrl+P` / `Ctrl+N` | previous / next line (multiline) |
| `Ctrl+K` / `Ctrl+U` / `Ctrl+W` / `Ctrl+H` / `Ctrl+D` | kill to line end / start / word back / char back / char (or word forward with `Alt+D`) |
| `Ctrl+Y` | yank the last kill |
| `Ctrl+O` | open a new line above (multiline) |
| `Enter` | commit (single-line) / newline (multiline) |
| `Escape`, `Ctrl+G` | cancel: restore the value from focus time, blur |
| blur (click away, Tab) | commits |

## 6. Application actions

For input that is not about a widget — game movement, global
hotkeys, gamepads — Ellipse has a separate application-level action
system (`ellipse/input/actions`). You define an enum, bind physical
sources to it, and query live state from any system:

```nim
import ellipse/input/actions

type UiAction* = enum
  UiConfirm, UiCancel, UiSave

defineActions(UiAction)

proc registerActions() =
  resetActions(UiAction)
  bindAction(UiConfirm, Enter, Space, PadSouth)
  bindAction(UiCancel, Escape, PadEast)
  bindAction(UiSave, S, PadWest)

plugin App:
  var appState = initAppState()

  proc load(app: var Application) =
    discard app.setWindowTitle("pazuzu")
    registerActions()

  proc update(appState: var AppState) =
    if UiSave.pressed:
      appState.submitted.add "saved"
    if UiCancel.down:
      discard appState.submitted.pop()
```

Facts that matter:

- `bindAction` is a varargs macro; each argument binds by its own
  type — `Key` (keyboard), `MouseButton`, `PadButton`, or an axis
  tuple `(PadAxisLeftX, -1)`. Rebinding replaces the previous
  bindings; `clearActionBinding(action)` removes them. A bracketed
  list (`bindAction(Jump, [Z, Space])`) also works.
- Queries are **pure and non-consuming**: `Action.pressed`,
  `.down`, `.released` read live state. Edges stay pending until
  `consumeActionEdges(EnumType)` runs (frame glue does this after
  systems on a stepped frame) or expire after a few frames — so a
  press is never lost just because no fixed step ran that frame,
  and several systems can read the same edge. In a multi-step
  system, capture `pressed` once at entry (module doc in
  `actions.nim` spells this out).
- `down` is the OR of all bound sources: releasing one of two held
  sources does not drop the action. Pad axes are digital (active
  past a threshold in the bound direction).
- Actions are keyed by enum *type name* + ordinal, so several enums
  coexist, and one physical key can drive actions in different
  enums independently (e.g. `X` = attack in game, confirm in UI).
- Call `resetActions(EnumType)` before (re)binding on load so
  hotload cycles don't stack bindings (`registerGameActions` in
  gothivania does exactly this).

One caveat: actions are fed by the raw SDL event stream, separate
from the routed widget input. They therefore fire **even while a
text field is focused** — typing `S` into a field also puts
`UiSave.down` true. Gate action handling on focus when that matters
(e.g. skip app actions while `focused(someTextField)`), or use
chords (`ui.pressed("ctrl+s")`, §5) for save-style commands, which
bindAction cannot express (bindings are single sources, no
modifiers).

## 7. Forms

A form is a draft object plus a validation proc plus a submit
action. The gallery's member form (`apps/gallery/src/gallery/
memberform.nim`) is the reference implementation; the shape is:

1. **Draft in state.** Hold the whole form as one object so submit
   and reset are single assignments. `Watched[PersonForm]` when
   other regions must re-render on submit/reset; a plain field when
   only the form itself rerenders:

```nim
const
  RoleNames = ["Engineer", "Designer", "Product manager", "Support", "Contractor"]
  TeamNames = ["Platform", "Renderer", "Widgets", "Tooling"]
  AccessNames = ["Source code", "CI pipelines", "Production", "Billing"]

type
  Person = object
    name*, email*, bio*: string
    role*, team*, hours*: int
    rating*: float
    admin*: bool
    access*: Selection

  PersonForm = object
    draft*: Person
    agreed*, tried*: bool

proc initPersonForm(): PersonForm =
  PersonForm(draft: Person(team: -1, access: {0}, hours: 40, rating: 85.0))
```

(`team: -1` = "nothing chosen yet": the combo shows its placeholder
and validation fails until picked. `access: {0}` pre-grants the
first option.)

2. **Fields bind to the draft through a `var` chain.** The editor
   widget takes `form: var PersonForm`; every control binds a field
   of the draft directly. `Labeled(label, control)` stacks a muted
   caption over the control and lets it grow:

```nim
widget PersonFields(form: var PersonForm) -> WidgetNode {.Region.}:
  var groups = @[
    row([Labeled("Full name", TextField(widgetId("form/name"), form.draft.name, "Grace Hopper")),
         Labeled("Email", TextField(widgetId("form/email"), form.draft.email, "grace@example.com"))],
        gap = 12'px, align = AlignStart),
    row([Labeled("Role", ComboBox(widgetId("form/role"), "form/role",
                                    RoleNames, form.draft.role)),
         Labeled("Team", ComboBox(widgetId("form/team"), "form/team",
                                    TeamNames, form.draft.team, "Choose a team"))],
        gap = 12'px, align = AlignStart),
    Labeled("Access areas", MultiSelect(widgetId("form/access"), "form/access",
                                          AccessNames, form.draft.access)),
    row([Labeled("Hours / week", IntNumberField("form/hours", form.draft.hours, 1, 1, 60)),
         Labeled("Hourly rate", NumberField(widgetId("form/rate"), "form/rate",
                                              form.draft.rating, 5.0, 0.0, 500.0))],
        gap = 12'px, align = AlignStart),
    Labeled("Bio", MultilineField(widgetId("form/bio"), form.draft.bio, "A few lines...")),
    Switch(widgetId("form/admin"), "Administrator", form.draft.admin),
    Checkbox(widgetId("form/agree"), "I've checked this person's details", form.agreed)]
  if form.tried:
    for message in validation(form):
      let node = currentUi().gui.build:
        box(WidgetId(), height = 22'px):
          textPaint(message, 14, theme.danger)
      groups.add node
  column(groups, gap = 5'px)
```

3. **Validation is a pure proc** over the draft — no widget code,
   easy to unit-test:

```nim
proc validation(form: PersonForm): seq[string] =
  let person = form.draft
  if person.name.strip.len == 0: result.add "A name is required."
  let at = person.email.find('@')
  if at < 1 or person.email.find('.', at + 2) < 0 or ' ' in person.email:
    result.add "Enter a valid email address."
  if person.team notin 0 ..< TeamNames.len: result.add "Pick a team."
  if person.role == 4 and person.hours > 30:
    result.add "Contractors are capped at 30 hours per week."
  if not form.agreed: result.add "Confirm the member's details."
```

4. **Submit sets `tried`, then branches.** Errors only render once
   `tried` is set, so users don't get yelled at mid-typing. On
   success, consume the draft and reset the form in one assignment;
   on failure, stay put and the errors appear above (`tried`
   branch in the editor):

```nim
widget FormPage(state: var AppState) -> WidgetNode {.Region.}:
  watches state.form
  let editor = state.form.bound(form):
    PersonFields(form)
  var save = false
  let saveBtn = actionBtn(widgetId("form/save"), "Save person", save,
    selected = true)
  if input.hasKey(Enter) and focused(widgetId("form/name")):
    save = true
  if save:
    var ok = false
    state.form.change(form):
      form.tried = true
      ok = validation(form).len == 0
    if ok:
      state.submitted.add state.form.value.draft.name
      state.form := initPersonForm()
  column([editor, saveBtn], gap = 10'px, align = AlignStart)
```

Notes on the moving parts:

- `state.form.bound(form)` hands `PersonFields` a writable local
  copy and writes it back every frame; `change(form)` does the same
  copy-out/copy-back for the submit handler, so `tried` sticks.
- If the form field is plain (not `Watched`), pass `state.form`
  directly as the `var PersonForm` and assign `state.form =
  initPersonForm()` on submit — the editor re-renders with the
  reset because `buildUi` reruns on input/damage.
- The Enter-to-submit check runs before the `save` branch so a
  keyboard submit and a button click share one code path (the
  gallery's prompt dialog does the same).
- Cross-field rules (contractor hours cap) belong in `validation`,
  not in the fields: number fields clamp to their own min/max, the
  form owns the business rule.
- A "reset/clear" button is one assignment:
  `state.form := initPersonForm()` (or `state.form = PersonForm()`
  for the plain-field variant).

### Choosing plain fields vs `Watched` for a form

| | Plain field in app state | `Watched[Form]` + `bound`/`change` |
|---|---|---|
| Editor binding | `PersonFields(state.form)` — writes through the `var` chain | `state.form.bound(form): PersonFields(form)` |
| Rerenders when submit/reset happens elsewhere | yes, `buildUi` reruns on the click that caused it | yes, and any other `watches state.form` region too |
| Best for | single-screen forms, dialogs | forms read from several regions (table + editor + badge), hotload previews |

## 8. Disabled and focus styling

`Button` and `Slider` accept `enabled = false`: they paint muted
and ignore pointer, wheel, and keys. The other stock controls
derive their state through `visualState(id)` internally (including
a parent-forced disabled state used by galleries/demos to preview
states). In custom widgets, follow the same rule — pass your
enabled flag to `visualState(id, enabled)` and let it decide the
paint; don't invent a parallel disabled check.

Focused controls paint an accent outline (`controlBorder` turns
accent when focused); your custom widgets get it free by painting
with `controlFill`/`controlBorder` and drawing the outline when
`focused(id)` / `visualState(id) == WidgetState.Focused`.

## 9. Testing input headlessly

`ellipse/ui/testing` provides `UiSim`: scripted frames with a fake
clock, no window or GPU. `click(id)` presses and releases at the
widget's centre, `typeText` sends one key event per character
(`\n` = Enter, `\t` = Tab), `drag`/`wheel`/`sendKey`/`sendKeys`
cover the rest:

```nim
import std/unittest
import ellipse/ui/testing
import ellipse/ui/widgets

var name = ""
var clicks = 0

widget ProbeView() -> WidgetNode {.Region.}:
  var hit = false
  let btn = Button(widgetId("probe/btn"), "Click me"):
    event Pressed:
      hit = true
  if hit: inc clicks
  let field = TextField(widgetId("probe/name"), name, "Your name")
  column([btn, field], gap = 8'px, align = AlignStart)

suite "input probe":
  test "click fires Pressed and typing edits the bound string":
    let sim = newUiSim(proc(): WidgetNode = ProbeView())
    discard sim.idle()
    discard sim.click(widgetId("probe/btn"))
    check clicks == 1
    discard sim.click(widgetId("probe/name"))
    discard sim.typeText("Ada")
    check name == "Ada"
```

The gallery and uisnap suites drive whole apps this way
(`apps/gallery/tests/testGallery.nim` wraps the same `WidgetInput`
frames with `center`/`click`/`typeText` helpers). Assert on your
state, not on pixels: if the binding, event, or submit path works,
the state shows it.

## 10. Good-practice checklist

- One `var` field (or `Watched` cell) per value, owned by plugin
  state; widgets receive `var` chains into it. Never bind a local
  copy (`let s = state.name; TextField(s)` edits a throwaway).
- Stable, unique, hierarchical ids: `"form/name"`, `"panel/list"`.
  Derive child ids with `childId(key, "spin")`, never by hand-counting
  sibling positions — list reordering must not rekey controls.
- React through flags/events collected in the same proc, applied
  after the widget call. Don't toggle a second time from its own
  event.
- Validate on submit behind a `tried` flag; keep validation a pure
  proc over the draft. Cross-field rules live there, not in fields.
- Prefer constraints in the control (min/max/step/decimals,
  placeholder + `-1` sentinel for required combos) and re-check the
  same invariants in `validation` — controls constrain input, the
  form owns correctness.
- Enter submits when a field is focused; Esc cancels edits (built
  into text fields) and closes popups (`takeKey(Escape)` for custom
  ones). Don't invent conflicting bindings for keys the editor
  already owns while a field is focused.
- App actions for global/game input; widget input for UI. Remember
  actions see raw keys even while typing — gate or use chords.
- Test with `UiSim`: click, type, drag, assert state.

## 11. Troubleshooting

- **Control ignores clicks.** Check the id: `sim.bounds(id)` /
  `widgetBounds(id)` must resolve. A fresh id per frame (counter,
  memory address) orphans focus/edit state and hit-testing. Also
  check occlusion: a modal/popover layer above the pointer swallows
  the press — by design.
- **Value resets every frame.** You bound a local, or the state
  object is recreated in `buildUi`. State must be a plugin
  `applicationStates` var (or a field of an injected state object)
  with a stable address.
- **Readout is stale** (label shows the old count). The region did
  not subscribe: add `watches cell` in the widget proc for
  `Watched` cells. Plain fields re-read on every `buildUi` frame;
  if your region is cached and nothing woke it, that is the
  framework telling you the value only changes via input — which
  already wakes the region that consumed it.
- **Double toggle / double submit.** You applied the event on top
  of the binding. `Switch` flipped the bool; your `Toggled` handler
  should only *observe* (`e.on` mirrors the new value). Same for
  combos: `selected` is already written when `Picked` fires.
- **Slider snaps to steps / value jumps.** `step > 0` quantizes by
  design; use `step = 0.0` for continuous. Remember the stored
  value is only clamped on interaction.
- **Number field shows stale text while focused.** It keeps your
  in-progress edit string while focused and re-renders from the
  value on blur/commit — expected; commit with Enter to see the
  normalized display.
- **Popup won't close on Esc.** Built-in popups (`ComboBox`,
  `MultiSelect`) handle Esc and outside-press for you. Custom
  popovers must call `takeKey(Escape)` / check
  `pressedOutside(popKey, anchorId)` themselves (§5).
- **Hotkey fires while typing in a text field.** That's the
  actions layer (§6 caveat): gate on focus, or switch the binding
  to a chord via `ui.pressed`.