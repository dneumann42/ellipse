import std/[monotimes, tables, times]
import ./[context, label, button, textField, modal, popover, tooltip]

proc messageBox*(ui: var WidgetUi; message: string; buttons: openArray[string];
                 title = ""; detail = ""; default = 0; cancelIndex = -1;
                 input = false; text = ""; placeholder = "";
                 onDone: proc (index: int; text: string) {.closure.} = nil;
                 presentation = OverlayPresentation()) =
  ## Enter = button `default`; Escape/backdrop = cancelIndex (-1 if none)
  inc ui.messageSerial
  var labels = @buttons
  if labels.len == 0: labels.add "OK"
  ui.messages.add MessageRequest(serial: ui.messageSerial, title: title,
    message: message, detail: detail, buttons: labels, default: default,
    cancelIndex: cancelIndex, input: input, text: text,
    placeholder: placeholder, onDone: onDone, fresh: true, presentation: presentation)

proc alert*(ui: var WidgetUi; message: string; title = ""; detail = "";
            onDone: proc () {.closure.} = nil; presentation = OverlayPresentation()) =
  let done = onDone
  ui.messageBox(message, ["OK"], title, detail, cancelIndex = 0, presentation = presentation,
    onDone = proc (index: int; text: string) =
      if done != nil: done())

proc confirm*(ui: var WidgetUi; message: string; onAnswer: proc (yes: bool) {.closure.};
              title = ""; yes = "OK"; no = "Cancel"; detail = "";
              presentation = OverlayPresentation()) =
  ## Escape/backdrop answer no
  let answer = onAnswer
  ui.messageBox(message, [no, yes], title, detail, default = 1, cancelIndex = 0, presentation = presentation,
    onDone = proc (index: int; text: string) = answer(index == 1))

proc ask*(ui: var WidgetUi; message: string; buttons: openArray[string];
          onAnswer: proc (index: int) {.closure.}; title = ""; detail = "";
          default = 0; cancelIndex = -1; presentation = OverlayPresentation()) =
  ## dismissed without a pick -> cancelIndex (-1 by default)
  let answer = onAnswer
  ui.messageBox(message, buttons, title, detail, default, cancelIndex, presentation = presentation,
    onDone = proc (index: int; text: string) = answer(index))

proc prompt*(ui: var WidgetUi; message: string; onText: proc (text: string) {.closure.};
             title = ""; text = ""; placeholder = ""; ok = "OK";
             cancelLabel = "Cancel"; presentation = OverlayPresentation()) =
  ## onText fires only on OK/Enter
  let answer = onText
  ui.messageBox(message, [cancelLabel, ok], title, default = 1, cancelIndex = 0,
    input = true, text = text, placeholder = placeholder, presentation = presentation,
    onDone = proc (index: int; text: string) =
      if index == 1: answer(text))

proc toast*(ui: var WidgetUi; message: string; seconds = 2.5) =
  ## bottom note, no focus, gone after `seconds`
  let born = getMonoTime()
  let until = born + initDuration(milliseconds = int(seconds * 1000))
  ui.toasts.add ToastNote(message: message, until: until, born: born)
  ui.gui.wakeAt(until)

func anyPopupOpen*(ui: WidgetUi): bool = ui.messages.len > 0

proc messageDialog(ui: var WidgetUi; index: int) =
  var req = ui.messages[index]
  let key = "ellipse/message/" & $req.serial
  let fieldId = childId(key, "field")
  var body = @[Label( req.message)]
  if req.detail.len > 0:
    body.add Label( req.detail, size = 14, muted = true)
  let enter = ui.externalOverlays.keyboardSurface ==
    (if req.presentation.external: widgetId(key) else: WidgetId()) and ui.input.hasKey(Enter)
  if req.input:
    handleEvents:
      event TextCommitted:
        if enter:
          req.answered = true
          req.answer = req.default
      body.add TextField(fieldId, req.text, req.placeholder, width = 400)
  var footer: seq[WidgetNode]
  for i, caption in req.buttons:
    let choice = i
    let button = Button(childId(key, $i), caption, selected = i == req.default):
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
    discard Modal( key, req.title, body, footer, width = 460, presentation = req.presentation)
  ui.messages[index] = req

proc toastLayer(ui: var WidgetUi) =
  let now = getMonoTime()
  var live: seq[ToastNote]
  for note in ui.toasts:
    if note.until > now: live.add note
  ui.toasts = live
  if live.len == 0: return
  var next = live[0].until
  var fading = false
  let animated = ui.gui.animationsEnabled()
  let speed = ui.gui.animationSpeed()
  const FadeInSeconds = 0.18'f32
  const FadeOutSeconds = 0.3'f32
  const Entrance = tween(FadeInSeconds)
  const Exit = tween(FadeOutSeconds)
  let exitSpan = initDuration(nanoseconds = int64(FadeOutSeconds / speed * 1e9'f32))
  var notes: seq[WidgetNode]
  for i, note in live:
    next = min(next, note.until)
    let noteId = widgetId("ellipse/toast/" & $i)
    let theme = ui.theme
    var alpha = 1'f32
    if animated:
      let age = (now - note.born).inNanoseconds.float32 * speed / 1e9'f32
      let remaining = (note.until - now).inNanoseconds.float32 * speed / 1e9'f32
      let exitAt = note.until - exitSpan
      alpha = fadeEnvelope(age, remaining, Entrance, Exit)
      if age < FadeInSeconds or now >= exitAt:
        fading = true
      else:
        next = min(next, exitAt)
    let node = ui.build:
      box(noteId, id = noteId, width = px(ui.font.textWidth(note.message, 16) + 32),
          height = 42'px):
        fill(withAlpha(theme.accent, alpha), 8)
        ui.textPaint(note.message, 16, withAlpha(theme.onAccent, alpha),
                     insetArea(16, 0, 8, 0))
    notes.add node
  ui.gui.wakeAt(next)
  if fading: ui.keepAnimating()
  ui.gui.floatLayer(LayerSpec[WidgetId](key: widgetId("ellipse/toasts"),
    node: column(notes, gap = 8'px, align = AlignCenter),
    point: AttachBottom, anchorPoint: AttachBottom, offsetY: -28,
    z: ToastZ, passThrough: true))

widget PopupLayer() -> WidgetNode {.category = "overlay", Region.}:
  ## latest queued dialog on top; answered callbacks run here
  currentUi().popupRegion = currentUi().gui.runtime.currentRegion()
  tooltipLayer()
  for i in 0 ..< messages.len:
    messageDialog(currentUi(), i)
  var done, open: seq[MessageRequest]
  for req in messages:
    if req.answered: done.add req else: open.add req
  messages = open
  toastLayer(currentUi(), )
  for req in done:
    if req.onDone != nil:
      req.onDone(req.answer, req.text)
  if done.len > 0:
    invalidateAll()
  WidgetNode()

proc buildWidgetPopups*(ui: var WidgetUi) =
  if ui.messages.len > 0 or ui.toasts.len > 0 or ui.tips.len > 0:
    discard ui.build:
      PopupLayer()

# ambient forwards (toast intentionally stays ui-taking: its name
# collides with the Toast widget)
proc messageBox*(message: string; buttons: openArray[string];
                 title = ""; detail = ""; default = 0; cancelIndex = -1;
                 input = false; text = ""; placeholder = "";
                 onDone: proc (index: int; text: string) {.closure.} = nil;
                 presentation = OverlayPresentation()) =
  currentUi().messageBox(message, buttons, title, detail, default,
                         cancelIndex, input, text, placeholder, onDone,
                         presentation)

proc alert*(message: string; title = ""; detail = "";
            onDone: proc () {.closure.} = nil;
            presentation = OverlayPresentation()) =
  currentUi().alert(message, title, detail, onDone, presentation)

proc confirm*(message: string; onAnswer: proc (yes: bool) {.closure.};
              title = ""; yes = "OK"; no = "Cancel"; detail = "";
              presentation = OverlayPresentation()) =
  currentUi().confirm(message, onAnswer, title, yes, no, detail,
                      presentation)

proc ask*(message: string; buttons: openArray[string];
          onAnswer: proc (index: int) {.closure.}; title = ""; detail = "";
          default = 0; cancelIndex = -1;
          presentation = OverlayPresentation()) =
  currentUi().ask(message, buttons, onAnswer, title, detail, default,
                  cancelIndex, presentation)

proc prompt*(message: string; onText: proc (text: string) {.closure.};
             title = ""; text = ""; placeholder = ""; ok = "OK";
             cancelLabel = "Cancel"; presentation = OverlayPresentation()) =
  currentUi().prompt(message, onText, title, text, placeholder, ok,
                     cancelLabel, presentation)
