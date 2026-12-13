## The quick popups of the old ellipse -- alert, confirm, ask, prompt --
## and toasts. Queue them from anywhere with a `WidgetUi`; `PopupLayer`
## (drawn by the GUI plugin every frame) shows them and runs the callback
## once answered.

import std/[monotimes, times]
import ./[context, label, button, textField, modal, popover, tooltip]

proc messageBox*(ui: var WidgetUi; message: string; buttons: openArray[string];
                 title = ""; detail = ""; default = 0; cancelIndex = -1;
                 input = false; text = ""; placeholder = "";
                 onDone: proc (index: int; text: string) {.closure.} = nil) =
  ## The general popup behind alert/confirm/ask/prompt. Enter presses
  ## button `default`; Escape and the backdrop answer `cancelIndex` (-1 when
  ## there is none). `onDone` gets the button index and the field's text.
  inc ui.messageSerial
  var labels = @buttons
  if labels.len == 0: labels.add "OK"
  ui.messages.add MessageRequest(serial: ui.messageSerial, title: title,
    message: message, detail: detail, buttons: labels, default: default,
    cancelIndex: cancelIndex, input: input, text: text,
    placeholder: placeholder, onDone: onDone, fresh: true)

proc alert*(ui: var WidgetUi; message: string; title = ""; detail = "";
            onDone: proc () {.closure.} = nil) =
  let done = onDone
  ui.messageBox(message, ["OK"], title, detail, cancelIndex = 0,
    onDone = proc (index: int; text: string) =
      if done != nil: done())

proc confirm*(ui: var WidgetUi; message: string; onAnswer: proc (yes: bool) {.closure.};
              title = ""; yes = "OK"; no = "Cancel"; detail = "") =
  ## A yes/no question; Escape or the backdrop answer no.
  let answer = onAnswer
  ui.messageBox(message, [no, yes], title, detail, default = 1, cancelIndex = 0,
    onDone = proc (index: int; text: string) = answer(index == 1))

proc ask*(ui: var WidgetUi; message: string; buttons: openArray[string];
          onAnswer: proc (index: int) {.closure.}; title = ""; detail = "";
          default = 0; cancelIndex = -1) =
  ## A choice between `buttons`; `onAnswer` gets the chosen index, or -1
  ## when the dialog was dismissed without one.
  let answer = onAnswer
  ui.messageBox(message, buttons, title, detail, default, cancelIndex,
    onDone = proc (index: int; text: string) = answer(index))

proc prompt*(ui: var WidgetUi; message: string; onText: proc (text: string) {.closure.};
             title = ""; text = ""; placeholder = ""; ok = "OK";
             cancelLabel = "Cancel") =
  ## A one-line text question; `onText` runs only on OK (or Enter).
  let answer = onText
  ui.messageBox(message, [cancelLabel, ok], title, default = 1, cancelIndex = 0,
    input = true, text = text, placeholder = placeholder,
    onDone = proc (index: int; text: string) =
      if index == 1: answer(text))

proc toast*(ui: var WidgetUi; message: string; seconds = 2.5) =
  ## A transient note at the bottom of the window: no buttons, no focus,
  ## gone after `seconds`.
  let born = getMonoTime()
  let until = born + initDuration(milliseconds = int(seconds * 1000))
  ui.toasts.add ToastNote(message: message, until: until, born: born)
  ui.gui.wakeAt(until)

func anyPopupOpen*(ui: WidgetUi): bool = ui.messages.len > 0

proc messageDialog(ui: var WidgetUi; index: int) =
  var req = ui.messages[index]
  let key = "ellipse/message/" & $req.serial
  let fieldId = childId(key, "field")
  var body = @[Label(ui, req.message)]
  if req.detail.len > 0:
    body.add Label(ui, req.detail, size = 14, muted = true)
  let enter = ui.input.hasKey(Enter)
  if req.input:
    handleEvents:
      event TextCommitted:
        if enter:
          req.answered = true
          req.answer = req.default
      body.add TextField(fieldId, ui, req.text, req.placeholder, width = 400)
  var footer: seq[WidgetNode]
  for i, caption in req.buttons:
    let choice = i
    let button = Button(childId(key, $i), ui, caption, selected = i == req.default):
      event Pressed:
        req.answered = true
        req.answer = choice
    footer.add button
  if req.fresh:
    req.fresh = false
    setFocus(if req.input: fieldId
             elif req.default in 0 ..< req.buttons.len: childId(key, $req.default)
             else: childId(key, "0"))
  handleEvents:
    event DialogDismissed:
      req.answered = true
      req.answer = req.cancelIndex
    discard Modal(ui, key, req.title, body, footer, width = 460)
  ui.messages[index] = req

proc toastLayer(ui: var WidgetUi) =
  let now = getMonoTime()
  var live: seq[ToastNote]
  for note in ui.toasts:
    if note.until > now: live.add note
  ui.toasts = live
  if live.len == 0: return
  var soonest = live[0].until
  for note in live: soonest = min(soonest, note.until)
  ui.gui.wakeAt(soonest)
  let animated = ui.gui.animationsEnabled()
  var notes: seq[WidgetNode]
  for i, note in live:
    let noteId = widgetId("ellipse/toast/" & $i)
    let theme = ui.theme
    var alpha = 1'f32
    if animated:
      let age = (now.ticks - note.born.ticks).float32 / 1e9'f32
      let remain = (note.until.ticks - now.ticks).float32 / 1e9'f32
      alpha = min(applyCurve(EaseOutCubic, clamp(age / 0.18'f32, 0'f32, 1'f32)),
                  applyCurve(EaseOutCubic, clamp(remain / 0.3'f32, 0'f32, 1'f32)))
      if alpha < 1: ui.gui.wakeNextFrame()
    let node = ui.gui.build:
      box(noteId, id = noteId, width = px(ui.font.textWidth(note.message, 16) + 32),
          height = 42'px):
        fill(withAlpha(theme.accent, alpha), 8)
        ui.textPaint(note.message, 16, withAlpha(theme.onAccent, alpha),
                     insetArea(16, 0, 8, 0))
    notes.add node
  ui.gui.floatLayer(LayerSpec[WidgetId](key: widgetId("ellipse/toasts"),
    node: column(notes, gap = 8'px, align = AlignCenter),
    point: AttachBottom, anchorPoint: AttachBottom, offsetY: -28,
    z: ToastZ, passThrough: true))

widget PopupLayer(ui: var WidgetUi) -> WidgetNode:
  ## Shows the queued message boxes (latest on top) and toasts, and hands
  ## answered ones to their callbacks. Returns an empty node.
  ui.tooltipLayer()
  for i in 0 ..< ui.messages.len:
    ui.messageDialog(i)
  var done, open: seq[MessageRequest]
  for req in ui.messages:
    if req.answered: done.add req else: open.add req
  ui.messages = open
  ui.toastLayer()
  for req in done:
    if req.onDone != nil:
      req.onDone(req.answer, req.text)
  if done.len > 0:
    ui.gui.invalidateAll()
  WidgetNode()
