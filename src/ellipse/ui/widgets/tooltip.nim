## Hover tooltips: stupid-simple to attach, arbitrary widgets inside.
##
## Attach a text tip to any widget id, either as a statement after
## building the widget or chained onto the node it returns:
##
##   let save = Button(widgetId("save"), ui, "Save")
##   save.tip(ui, "Save the world", shortcut = "Ctrl+S")
##   nodes.add save
##
##   ui.tooltip(widgetId("save"), "Save the world", shortcut = "Ctrl+S")
##
## For anything richer, register a lazy body — a widget tree that is
## built only while the tip is shown, so nothing inside it registers
## focus or hover before then:
##
##   ui.withTip(swatchId):
##     column([SwatchPreview(ui, ink), Label(ui, formatHex(ink))], gap = 4'px)
##
##   nodes.add Button(...).withTip(ui, btnId):
##     ui.tooltipCard(title = "Snap", body = "Round to the 8px grid.")
##
## One tip shows at a time: the last registered tip whose anchor is
## still hovered once `ui.tipDelay` has elapsed (the GUI plugin sets
## 450ms; a zero delay is instant). Tips hide while a menu is open or
## the pointer is held; a modal hides tips under it by occlusion,
## while tips inside the modal still show. The panel floats
## pass-through below the anchor, flipping/shifting to stay in the window.
##
## `tooltipLayer` draws the winner; the GUI plugin calls it (via
## PopupLayer) whenever a tip is registered, and apps driving Gui
## directly call it at the end of their draw, like PopupLayer.

import std/[macros, monotimes, strutils, tables, times, unicode]
import ./[context, label, popover]

const
  defaultTipDelay* = initDuration(milliseconds = 450)
    ## The hover delay the GUI plugin installs on `ui.tipDelay`.
  defaultTipMaxWidth* = 300'f32
    ## Long tip text wraps at this width.

func tipKey*(anchor: WidgetId): WidgetId =
  ## The floated layer a tip for `anchor` lives in.
  widgetId(anchor.widgetIdLabel & "/tip")

func hasTooltips*(ui: WidgetUi): bool =
  ## Whether any tip is registered (pending or shown) right now.
  ui.tips.len > 0

proc wrapTipText*(font: WidgetFont; text: string; size: float32;
                  maxWidth: float32): seq[string] =
  ## Word-wrap `text` to `maxWidth` px at `size`: explicit newlines
  ## are honoured, words longer than the width are hard-broken.
  if maxWidth <= 0:
    return text.splitLines()
  for paragraph in text.splitLines():
    if paragraph.strip.len == 0:
      result.add ""
      continue
    var line = ""
    for word in unicode.splitWhitespace(paragraph):
      let candidate = if line.len == 0: word else: line & " " & word
      if font.textWidth(candidate, size) <= maxWidth:
        line = candidate
        continue
      if line.len > 0:
        result.add line
        line = ""
      if font.textWidth(word, size) <= maxWidth:
        line = word
      else:
        # A single word wider than the panel: break it by runes.
        var chunk = ""
        for ch in word.runes:
          let next = chunk & $ch
          if chunk.len > 0 and font.textWidth(next, size) > maxWidth:
            result.add chunk
            chunk = $ch
          else:
            chunk = next
        line = chunk
    if line.len > 0:
      result.add line

proc tooltipCard*(ui: var WidgetUi; title = ""; body = ""; shortcut = "";
                  maxWidth = defaultTipMaxWidth): WidgetNode =
  ## The standard rich tip: a title line, wrapped body text and a
  ## shortcut chip. One element may be empty; an all-empty card is a
  ## single blank line (callers guarding on that should skip the tip).
  var rows: seq[WidgetNode]
  let hasTitle = title.strip.len > 0
  if hasTitle:
    rows.add Label(ui, title, size = 15, height = 24)
  for line in wrapTipText(ui.font, body, 13, maxWidth):
    if line.len == 0:
      let gap = ui.gui.build:
        box(WidgetId(), height = 6'px)
      rows.add gap
    else:
      rows.add Label(ui, line, size = 13, height = 21, muted = hasTitle)
  if shortcut.strip.len > 0:
    let theme = ui.theme
    let chip = ui.gui.build:
      box(WidgetId(), width = px(ui.font.textWidth(shortcut, 12) + 16),
          height = 20'px):
        fill(theme.field, 4)
        outline(theme.border)
        ui.textPaint(shortcut, 12, theme.accent, insetArea(8, 0, 8, 0))
    let spacer = ui.gui.build:
      box(WidgetId(), height = 1'px)
    rows.add row([spacer.withSizing(grow = 1), chip], gap = 0'px, align = AlignCenter)
  if rows.len == 0:
    rows.add Label(ui, "", size = 13, height = 21)
  column(rows, gap = 3'px)

proc tooltipRows*(ui: var WidgetUi;
                  rows: openArray[tuple[key, val: string]]): WidgetNode =
  ## Key/value rows for data tips (a swatch's hex + name, a door's
  ## destination): muted keys, plain values.
  var cells: seq[WidgetNode]
  for entry in rows:
    cells.add row([Label(ui, entry.key, size = 13, height = 21, muted = true),
                   Label(ui, entry.val, size = 13, height = 21)], gap = 12'px)
  column(cells, gap = 2'px)

proc registerTip(ui: var WidgetUi; anchor: WidgetId; body: TooltipBody) =
  if body == nil or anchor == WidgetId():
    return
  # A menu/dropdown being open, or the pointer being held, hides
  # tips outright (and forgets the hover, so the delay restarts
  # cleanly). Modals need no check: `hovered` already reports false
  # for anything occluded by the modal layer, while tips on widgets
  # inside the modal still show.
  if ui.pointerHeld or ui.popup != WidgetId():
    ui.tips.del(anchor)
    return
  if not ui.hovered(anchor):
    ui.tips.del(anchor)
    return
  inc ui.tipSeq
  var entry = ui.tips.getOrDefault(anchor)
  if entry.body == nil:
    entry.since = getMonoTime()
    if ui.tipDelay > initDuration(milliseconds = 0):
      # Wake this region when the delay elapses, even if the pointer
      # never moves again; hover interests alone would sleep forever.
      ui.gui.wakeIn(ui.tipDelay)
  entry.body = body
  entry.seq = ui.tipSeq
  ui.tips[anchor] = entry

proc tooltip*(ui: var WidgetUi; anchor: WidgetId; text: string;
              shortcut = "") =
  ## Attach a text tip to `anchor`: `text` (newlines honoured,
  ## wrapped at 300px) plus an optional shortcut chip. Call it every
  ## frame after building the anchored widget, like any other
  ## immediate-mode widget state.
  if text.strip.len == 0 and shortcut.strip.len == 0:
    return
  let tipText = text
  let tipShortcut = shortcut
  ui.registerTip(anchor, proc(u: var WidgetUi): WidgetNode {.closure.} =
    u.tooltipCard(body = tipText, shortcut = tipShortcut))

proc tooltipBody*(ui: var WidgetUi; anchor: WidgetId; body: TooltipBody) =
  ## Attach an arbitrary widget tree to `anchor`. The body runs only
  ## while the tip is shown. For a trailing-block form use `ui.tooltip`.
  ui.registerTip(anchor, body)

macro withTip*(ui: untyped; anchor: untyped; body: untyped): untyped =
  ## Block form: the block is one widget expression (or a statement
  ## list ending in one), built lazily while the tip is shown. The
  ## block's `ui` is the closure's own parameter (whatever the
  ## caller's ui variable is called), so nothing is captured:
  ##
  ##   ui.withTip(swatchId):
  ##     column([Preview(ui, ink), Label(ui, formatHex(ink))], gap = 4'px)
  let param = if ui.kind == nnkIdent: ui else: ident("ui")
  result = quote do:
    tooltipBody(`ui`, `anchor`,
                proc(`param`: var WidgetUi): WidgetNode {.closure.} = `body`)

proc tip*(node: WidgetNode; ui: var WidgetUi; anchor: WidgetId;
          text: string; shortcut = ""): WidgetNode =
  ## Chain a text tip onto a built node and return it unchanged, so
  ## tips stay on the line that builds the widget:
  ## `nodes.add Button(...).tip(ui, btnId, "Save", shortcut = "Ctrl+S")`.
  ui.tooltip(anchor, text, shortcut)
  node

proc tipBody*(node: WidgetNode; ui: var WidgetUi; anchor: WidgetId;
          body: TooltipBody): WidgetNode =
  ## Chain an arbitrary-widget tip (explicit closure) onto a node.
  ui.tooltipBody(anchor, body)
  node

proc tipAnchor(node: WidgetNode; shape: string): WidgetId =
  try:
    node.id
  except ValueError:
    raise newException(ValueError,
      shape & ": this node is a container and has no widget id; " &
      "pass the anchor explicitly")

proc tip*(node: WidgetNode; ui: var WidgetUi; text: string;
          shortcut = ""): WidgetNode =
  ## Chain a text tip onto a leaf node's own id (Button, Checkbox,
  ## Label, ...). Containers have no id: use the explicit-anchor form.
  ui.tooltip(node.tipAnchor("tip"), text, shortcut)
  node

proc tipBody*(node: WidgetNode; ui: var WidgetUi; body: TooltipBody): WidgetNode =
  ## Chain an arbitrary-widget tip onto a leaf node's own id.
  ui.tooltipBody(node.tipAnchor("tipBody"), body)
  node

macro withTip*(node: untyped; ui: untyped; anchor: untyped;
             body: untyped): untyped =
  ## Block form of the chained tip:
  ##
  ##   nodes.add Button(...).withTip(ui, btnId):
  ##     column([Label(ui, "Fill colour"), Swatch(ui, ink)], gap = 4'px)
  let param = if ui.kind == nnkIdent: ui else: ident("ui")
  result = quote do:
    block:
      let tipNode = `node`
      tipNode.tooltipBody(`ui`, `anchor`,
        proc(`param`: var WidgetUi): WidgetNode {.closure.} = `body`)
      tipNode

proc tooltipLayer*(ui: var WidgetUi) =
  ## Floats the winning tip (last registered, still hovered, delay
  ## elapsed) below its anchor. Call once per frame after the scene
  ## is built — PopupLayer does, when any tip is registered.
  if ui.tips.len == 0:
    return
  let suppressed = ui.pointerHeld or ui.dragging != WidgetId() or
    ui.popup != WidgetId()
  let now = getMonoTime()
  var winner = WidgetId()
  var winnerBody: TooltipBody
  var bestSeq = -1
  var gone: seq[WidgetId]
  for anchor, entry in ui.tips:
    if entry.body == nil or suppressed or not ui.hovered(anchor):
      gone.add anchor
    elif entry.seq > bestSeq and now >= entry.since + ui.tipDelay:
      winner = anchor
      winnerBody = entry.body
      bestSeq = entry.seq
  for anchor in gone:
    ui.tips.del(anchor)
  if winnerBody != nil:
    let content = winnerBody(ui)
    ui.popover(tipKey(winner), winner, content,
               point = AttachTopLeft, anchorPoint = AttachBottomLeft,
               offsetY = 6, z = TooltipZ, padding = 8, radius = 8,
               passThrough = true)
