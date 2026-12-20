# External dialog and popover windows

Ellipse dialogs, alerts, and popovers can run in their own native window,
in a separate helper process, placed at an exact offset on a chosen monitor.
Widget state, layout, and callbacks stay in your application; only draw
commands and input cross the process boundary.

Runnable examples live beside this document:

- [examples/externalDialog.nim](examples/externalDialog.nim) — Nim, full
  application: centered external dialog, explicit-monitor alert, anchored
  popover, monitor picker.
- [examples/external-dialog.owl](examples/external-dialog.owl) — the same
  through the Owl bindings.

The gallery has the same demo built in: build and run `nimble gallery`, open
the **Dialogs** page, and use its *External windows* section (monitor combo,
X/Y fields, placement status line).

## How it works

```
your app (parent)                         ellipse-overlay (helper, one per window)
  Modal / popover declared                  native window on the chosen monitor
        |                                         ^
        |  offscreen canvas -> RGBA frame         | presents texture
        +---- ellipse-overlay/4 pipe ------------+
        |  normalized pointer/keys/cursor         |
        <-------------------------------------------+
        |  placement status, dismissal reason     |
```

The parent renders the panel into an offscreen canvas exactly as it would
in-app, then streams pixels to the helper over a versioned pipe
(`ellipse-overlay/4`). Frames use run-length encoding when it reduces
the payload. Resizable Wayland windows use shared-memory buffers so the
helper can keep processing window events while the compositor presents.
The helper creates the native window, does the
platform placement, presents the frames, and sends input back normalized to
`0..1`; the parent maps it into panel coordinates and routes it through the
normal widget input path. Nested floaters inside an external panel (a menu
opened from a dialog button, say) are laid out in the external surface's own
coordinates.

## Building and packaging

```sh
nimble overlayHelper   # -> bin/ellipse-overlay (bin/ellipse-overlay.exe on Windows)
nimble externalExample # builds the example in docs/examples/
```

Ship `ellipse-overlay` beside your application executable. The helper is
looked up in the executable's own directory; for embedded hosts, the Owl JIT,
and development builds, set `ELLIPSE_OVERLAY_HELPER` to its absolute path:

```sh
ELLIPSE_OVERLAY_HELPER=$PWD/bin/ellipse-overlay ../owl/bin/owl -r docs/examples/external-dialog.owl
```

Linux desktop builds require Wayland. `nimble waylandRuntime` builds the
bundled SDL libraries with the Wayland and offscreen drivers; keep
`libSDL3*.so*` (and their license files) beside the Linux executables, as
the release tarball does. Native file dialogs are separate and use the
desktop portal.

## Nim API

Pass `presentation = ...` to `Modal`, `ui.popover`, `ui.messageBox`,
`ui.alert`, `ui.confirm`, `ui.ask`, or `ui.prompt`. Omit it (the default
`OverlayPresentation()`) for the usual in-app presentation.

Two placement modes:

| Call | Placement |
| --- | --- |
| `externalOverlay()` | **Relative**: a dialog is centered over the parent window; a popover is placed at its anchor. |
| `externalOverlay(monitor, x, y, requireExact = false, onStatus = nil)` | **Explicit**: top-left corner at offset `x, y` from the chosen monitor's top-left corner. An empty `monitor` selects the first enumerated monitor. |

Two calling patterns, and mixing them up is the most common mistake:

- `Modal` and `ui.popover` are **declared every frame** while open. Stop
  declaring them when they close.
- `messageBox`/`alert`/`confirm`/`ask`/`prompt` **queue a request on every
  call**. Call them once, on the frame the launching button was pressed.

### Enumerating monitors

Call `overlayMonitors()` after video initialization — do it once in
your plugin's `load` proc (as the example and the gallery do) to fill a
picker; the overlay renderer also enumerates lazily when a window opens.
(On Linux the enumeration runs on a private Wayland connection, so it is
safe to call while the GUI event pump thread is running.)
Each `OverlayMonitor` has `id`, `name`, `x`, `y`, `width`, `height`, `scale`,
and `units`. IDs are session-local — a Wayland output name such as `DP-1`, or
a Windows monitor device name — so treat them as labels for the current
session, not durable identities, and do not rely on enumeration order.

Coordinates are **monitor-relative, not desktop-global**: `x`/`y` are offsets
from the selected monitor's top-left corner, in that monitor's units —
logical coordinates on Wayland, physical pixels on Windows. (The monitor's
own `x`/`y` origin is applied for you.) On a secondary monitor at a negative
desktop position, `x = 100` still means 100 units in from that monitor's
corner.

### Placement status

Poll `ui.overlayStatus(key)` (key as `WidgetId` or string), or pass an
`onStatus` callback to `externalOverlay` — callbacks are the practical
option for the message helpers, whose keys are generated for you. The
callback receives an `OverlayStatus` with a `placement` and a
human-readable `detail`:

| Value | Meaning |
| --- | --- |
| `overlayInactive` | no such window |
| `overlayPending` | helper starting |
| `overlayPositioned` | requested position verified (Windows) |
| `overlayLayerAnchored` | anchored on the named output via layer-shell (Wayland) |
| `overlayCompositorPlaced` | compositor chose the monitor/position; `detail` says why |
| `overlayFailed` | no window; `detail` says why |
| `overlayClosed` | window closed |

## Example (Nim)

From [examples/externalDialog.nim](examples/externalDialog.nim). The centered
dialog is declared every frame, exactly like an in-app `Modal`:

```nim
if showDialog:
  var dismissed = ""
  let okButton = Button(widgetId("ext/dialog/ok"), ui, "OK"):
    event Pressed: dialogOk = true
  let body = @[Label(ui, "This dialog is a separate native window.")]
  handleEvents:
    event DialogDismissed(e):
      dismissed = e.reason
    discard Modal(ui, "ext/dialog", "External dialog", body, [okButton],
      presentation = externalOverlay(
        onStatus = proc(status: OverlayStatus) {.closure.} =
          dialogStatus[] = status))
  if dialogOk:
    showDialog = false
    answer = "Dialog confirmed"
  elif dismissed.len > 0:
    showDialog = false
    answer = "Dialog dismissed (" & dismissed & ")"
```

An alert at an exact monitor offset is a one-shot call on the press frame:

```nim
if alertPressed:
  ui.alert("Placed at the requested offset on the selected monitor.",
    title = "External alert",
    presentation = externalOverlay(monitor.id, int32(posX), int32(posY)))
```

And an anchored popover with outside-click dismissal:

```nim
let popoverStatus = ui.overlayStatus("ext/popover")
if showPopover and ui.pressedOutside(widgetId("ext/popover"),
      widgetId("ext/open-popover")) and
    popoverStatus.placement != overlayFailed:
  showPopover = false
if showPopover:
  ui.popover(widgetId("ext/popover"), widgetId("ext/open-popover"), closeButton,
    title = "External popover", presentation = externalOverlay())
```

Build and run it from the repository root:

```sh
nimble externalExample
./bin/external-dialog
```

Set `ELLIPSE_EXAMPLE_OPEN_DIALOG=1` to open the external dialog at startup —
handy as a smoke test that the helper was packaged correctly.

## Getting the position right, per platform

Explicit placement must fit: `x >= 0`, `y >= 0`, and the whole window inside
the monitor (`x + width <= monitor.width`, likewise for height). A panel
that does not fit **fails placement** rather than being clamped — check the
status and surface the `detail`. Relative placement, by contrast, is clamped
onto the monitor.

What "at `x, y`" means depends on what the platform allows a client to
control:

| Platform | Explicit `externalOverlay(id, x, y)` | Relative `externalOverlay()` |
| --- | --- | --- |
| Windows | Exact: the window is moved and the position read back; success reports `overlayPositioned`. A mismatch reports `overlayCompositorPlaced`, or `overlayFailed` with `requireExact`. | Centered over the parent window (dialog) or at the anchor (popover), clamped to the parent's monitor. |
| Linux, Sway | Popovers: exact via layer-shell on the named output (`overlayLayerAnchored`). Modal dialogs are regular floating windows instead: placed with a Sway IPC `move` and verified against the tree geometry (`overlayPositioned`), so they stay user-draggable with Mod+mouse like any other window. | Parent geometry is read from Sway's IPC (`SWAYSOCK`): dialogs center over the parent window's content area as regular floating windows, popovers sit at their anchor on the parent's own output. |
| Linux, other layer-shell compositors (river, …) | Exact via layer-shell on the named output: `overlayLayerAnchored`. | Dialogs are associated with the parent through xdg-foreign (`set_parent_of`), so the compositor places them relative to the parent (`overlayCompositorPlaced`); if no exported parent handle is available, the dialog is layer-anchored centered on the parent's output. Relative popovers stay in-app — an anchor belongs to the parent's client, and generic Wayland exposes no geometry to reproduce it exactly. Give the popover an explicit monitor placement to externalize it here. |
| Linux, no layer-shell (e.g. stock GNOME) | The compositor places the xdg toplevel by its own policy: `overlayCompositorPlaced`. Its monitor and position are not guaranteed. | Same via xdg-foreign when available. |

Pass `requireExact = true` when the position is a hard requirement: if exact
placement is unavailable the status is `overlayFailed` and no window
appears, instead of a window in the wrong place.

Special cases that follow from the above:

- Wayland popovers with **explicit** placement work everywhere layer-shell
  works; only *relative* (anchor) popovers fall back to in-app on generic
  Wayland.
- Monitor hotplug, moves, and display changes are handled live: the parent
  re-enumerates monitors and repositions (or fails with
  `The overlay monitor was disconnected` if the target vanished).
- Sizes are in the monitor's units (see above): on a scaled Windows display
  the helper window and its texture are scaled by the display scale; on
  Wayland the logical size is used and the texture is rendered at `scale`
  for crispness.

## Dismissal and input

Everything you already handle for in-app overlays keeps working:

- `Modal`: Escape (while the external window holds keyboard focus), a click
  in the parent outside the dialog (a backdrop click), and the native window
  close button all dismiss, with the usual `DialogDismissed` reasons
  `escape` / `backdrop` / `close`. A failed external modal additionally
  emits `DialogDismissed` once with reason `external-error`; read
  `ui.overlayStatus(key).detail` for the cause, then stop declaring it.
- Popovers: use `pressedOutside(key, anchors...)` to close on press outside
  the popover and its anchor. Native close, Escape (while the popover holds
  keyboard focus), and focus loss also dismiss a non-modal popover. A
  spurious focus gain/loss pair as the popover maps — while keyboard focus
  actually stays with the popover's anchor surface (e.g. its dialog) — is
  ignored rather than dismissing the popover instantly.
- While an external modal is open, parent pointer and key input stay blocked
  (the modal surface owns routing), just as in-app.
- `passThrough` popovers are click-through where the platform supports it
  (empty input region on layer-shell, layered transparent style on Windows)
  and report `overlayFailed` if that cannot be set.

## Window actions: minimize / fullscreen

A dialog header (or any `WindowDecoration` bar) can ask its native helper
window to minimize or toggle fullscreen:

- Nim: `Modal` header buttons (`header.minimize` / `header.fullscreen`)
  become native window requests when the dialog is external; hosts can
  also call `ui.requestOverlayWindowAction(key, "minimize" | "fullscreen")`
  directly (queued if the window has not spawned yet).
- The fullscreen button fills the usable area of the monitor currently
  showing the pane or dialog, including after it moves to another monitor.
- The helper executes them itself: minimize is Sway-aware — under Sway it
  sends its own window to the scratchpad (`[pid=N] move scratchpad` over
  Sway IPC, restore with `scratchpad show` / `$mod+minus`); elsewhere it
  falls back to `SDL_MinimizeWindow`. Fullscreen toggles
  `SDL_SetWindowFullscreen` (best-effort on layer-shell compositors).
- The current wire protocol is `ellipse-overlay/4`. After upgrading,
  rebuild your application and run `nimble overlayHelper` to rebuild its
  helper. Both sides must use the same version.
- Undocked dock panes (`Dock` widget) use *windowed* presentations:
  regular persistent toplevel windows rather than transient layer
  surfaces — they stay draggable, scratchpad-able, and do not dismiss on
  focus loss. Their in-window redock/replace buttons run in the parent
  process like all widget state.
- A popped-out pane is its own OS window (not a float inside the main
  window), opened at the exact size and screen position the pane
  occupied in the UI: the pane's rect is captured at undock and the
  window is anchored at the parent window's origin plus that offset
  (Sway: parent geometry + placement both go through IPC, and resizes
  are applied/confirmed with IPC `resize set`; other Wayland
  compositors choose the position, as with any xdg toplevel). The
  window is *resizable* — drag a window edge (or use Sway `resize set` /
  resize mode) reports the new logical size back to the parent, which
  re-lays the pane out at that size instead of forcing the old size.
  In-app floats (headless/streaming hosts, where no native window
  exists) land on the same rect and get an equivalent corner-grip drag.

The compositor handles dragging from the title area of undocked panes
and external dialogs with a draggable header. On Sway, Mod+mouse also
moves those windows. External dialogs do not
play the entrance/exit fade (a `closing = true` external modal reports
`DialogClosed` immediately); each external window is one helper process;
popovers are transient layer windows and cannot be dragged — dragging the
dialog underneath dismisses them by focus loss, as an outside click would.

## Popovers and forms inside external dialogs

### Nested popovers get their own window

A popover anchored inside an external dialog — a `ComboBox` dropdown, a
`Menu`, a `MultiSelect` list — does not render inside the dialog window. It
opens as its own helper window, placed from the anchor widget's position
within the dialog window (the dialog window's verified origin plus the
anchor's offset in the dialog panel, clamped to the monitor). It tracks the
dialog if the dialog moves, and dismissal works as for any external popover:
clicking the anchor toggles it, clicking elsewhere in the dialog or pressing
Escape closes it, picking an option yields the choice to the parent's
selection variable. Tooltips are the exception: they stay inside the surface
they hover over.

This is automatic — declare the popover as usual (`ComboBox` already does);
no presentation argument is needed. Explicit external placement
(`externalOverlay(monitor, x, y)`) on the nested popover also still works and
wins over the automatic anchor placement.

### Yielding a submitted form's values

All widget state lives in the parent process, so a form in an external
dialog yields its values exactly like an in-app form: read the bound values
when the submit button fires or the dialog is dismissed. Text typed into the
helper window is forwarded as key/text input and lands in the parent's field
state; combo and menu picks land in the parent's selection variables.

```nim
var name = watched("")
var choice = 0
var submitted = ""
# ... in the dialog body:
let nameField = name.bound(v): TextField(widgetId("dlg/name"), ui, v,
  "Your name", width = 220)
let combo = ComboBox(widgetId("dlg/combo"), ui, "dlg/combo",
  ["Alpha", "Beta"], choice, width = 220)
let okButton = Button(widgetId("dlg/ok"), ui, "OK"):
  event Pressed: accepted = true
# ... after Modal(...) is declared this frame:
if accepted:
  submitted = name.value & "/" & ["Alpha", "Beta"][choice]  # yields to parent
  showDialog = false
```

The example app's dialog is exactly this pattern (type a name, pick from the
combo — whose dropdown is its own window — press OK, and the answer line
shows the yielded values). The gallery's external "Add team member" dialog
works the same way, validation included: Accept stays open until the parent
draft is valid. In Owl, read field values in the submit handler with
`text-value` / the combo's bound variable; `message-box-external` already
yields its answer and entered text via `message-poll` / `message-text`.

## Owl

The same API is exposed from `src/owl/ellipse.owl` (run `nimble owlInstall` to
refresh the installed modules, and `nimble owlLib` to rebuild the host
library):

| Owl | Nim equivalent |
| --- | --- |
| `(modal-external key title monitor x y { ... })` | `Modal(..., presentation = externalOverlay(monitor, x, y))` |
| `modal-external-begin` … `modal-end` | low-level form of the above |
| `message-box-external message buttons monitor x y ...` | `ui.messageBox(..., presentation = externalOverlay(monitor, x, y))` |
| `popover-external key anchor content monitor x y ...` | `ui.popover(..., presentation = externalOverlay(monitor, x, y))` |
| `overlay-monitors-json` | `overlayMonitors()` as JSON (`[]` when headless) |
| `overlay-status key` / `overlay-detail key` | `ui.overlayStatus(key).placement` / `.detail` |

See [examples/external-dialog.owl](examples/external-dialog.owl). As in Nim,
`modal-external` is declared every frame while open, while
`message-box-external` is called once and polled with `message-poll`.
`overlay-monitors-json` enumerates on every call — on Linux that is a
registry round-trip, so cache the result in a variable instead of calling it
per frame. Status values are the enum order above: `0` inactive, `1` pending,
`2` positioned, `3` layer-anchored, `4` compositor-placed, `5` failed,
`6` closed.

## Troubleshooting

| Symptom | Cause / fix |
| --- | --- |
| Status `failed`: "Ellipse overlay helper was not found at …" | Helper missing beside the executable. Ship `ellipse-overlay` next to your app, or set `ELLIPSE_OVERLAY_HELPER` to its absolute path. |
| Status `failed`: "The requested overlay monitor is unavailable" | The monitor ID does not match any current display (IDs are session-local). Re-enumerate with `overlayMonitors()` / `overlay-monitors-json`; an empty ID means "first monitor". |
| Status `failed`: "…does not fit at the requested monitor coordinates" | `x`/`y` plus the panel size exceeds the monitor. Remember the units: logical on Wayland, physical pixels on Windows. |
| Status `failed`: "…did not open in time" / "exited before closing" | The helper crashed or hung at startup (3 s budget). Run `ellipse-overlay` by hand; a protocol mismatch ("Incompatible Ellipse overlay helper") means host and helper were built from different versions — rebuild both with `nimble overlayHelper`. |
| Window appears, but not where requested, status `overlayCompositorPlaced` | The compositor does not offer exact placement (typical for xdg toplevels). Use layer-shell (Sway/river), Windows, or pass `requireExact = true` to fail instead of misplacing. |
| `overlayMonitors()` returns nothing | No windowed video context yet, or a headless host. Call it from plugin `load` or later, after the window exists. Headless Owl hosts report `[]` and external overlays stay disabled. |
| Linux: "External overlays require Wayland" | Desktop builds on Linux are Wayland-only; X11/offscreen drivers are rejected. |

## Tests

```sh
nimble overlayTest    # placement geometry, layout ownership, wire format, input routing (headless)
nimble galleryTest    # includes the Dialogs page external-window demo state
nimble owlAbiTest     # Owl ABI, including the external overlay entry points
```

For an end-to-end check, run the example (or the gallery) under a real
compositor with `ELLIPSE_EXAMPLE_OPEN_DIALOG=1` and confirm
`pgrep ellipse-overlay` shows the helper beside your app, positioned as its
status line reports.
