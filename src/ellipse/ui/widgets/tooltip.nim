## one tip at a time: the due tip whose anchor is hovered (after
## `ui.tipDelay`, 450ms from the plugin, 0 = instant) or focused (due
## at once). bodies are lazy — built only while shown, so they don't
## register hover/focus early. call `tooltipLayer` at end of draw.
##
##   save.tip(ui, "Save", shortcut = "Ctrl+S")  # chained onto node
##   ui.withTip(id): column([...])             # lazy rich body
##   ui.tooltip(id, "text")                     # call every frame

import std/[macros, monotimes, strutils, tables, times, unicode]
import ./[context, label, popover]

const
  defaultTipDelay* = initDuration(milliseconds = 450)
  defaultTipMaxWidth* = 300'f32
    ## long tip text wraps at 300px

proc tipKey*(anchor: WidgetId): WidgetId =
  widgetId(anchor.widgetIdLabel & "/tip")

func hasTooltips*(ui: WidgetUi): bool =
  for entry in ui.tips.values:
    if entry.since.isSome: return true

proc wrapTipText*(font: WidgetFont; text: string; size: float32;
                  maxWidth: float32): seq[string] =
  ## explicit newlines honoured; over-wide words hard-broken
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
        # one word wider than the panel, break it by runes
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
  ## all-empty still returns a blank line — skip those tips instead of showing one
  var rows: seq[WidgetNode]
  let hasTitle = title.strip.len > 0
  if hasTitle:
    rows.add Label( title, size = 15, height = 24)
  for line in wrapTipText(ui.font, body, 13, maxWidth):
    if line.len == 0:
      let gap = ui.build:
        box(WidgetId(), height = 6'px)
      rows.add gap
    else:
      rows.add Label( line, size = 13, height = 21, muted = hasTitle)
  if shortcut.strip.len > 0:
    let theme = ui.theme
    let chip = ui.build:
      box(WidgetId(), width = px(ui.font.textWidth(shortcut, 12) + 16),
          height = 20'px):
        fill(theme.field, 4)
        outline(theme.border)
        ui.textPaint(shortcut, 12, theme.accent, insetArea(8, 0, 8, 0))
    let spacer = ui.build:
      box(WidgetId(), height = 1'px)
    rows.add row([spacer.withSizing(grow = 1), chip], gap = 0'px, align = AlignCenter)
  if rows.len == 0:
    rows.add Label( "", size = 13, height = 21)
  column(rows, gap = 3'px)

proc tooltipCard*(title = ""; body = ""; shortcut = "";
                  maxWidth = defaultTipMaxWidth): WidgetNode =
  currentUi().tooltipCard(title, body, shortcut, maxWidth)

proc tooltipRows*(ui: var WidgetUi;
                  rows: openArray[tuple[key, val: string]]): WidgetNode =
  var cells: seq[WidgetNode]
  for entry in rows:
    cells.add row([Label( entry.key, size = 13, height = 21, muted = true),
                   Label( entry.val, size = 13, height = 21)], gap = 12'px)
  column(cells, gap = 2'px)

proc registerTip(ui: var WidgetUi; key, anchor: WidgetId;
                   body: TooltipBody; clipRect = Rect(); useRect = false) =
  if body == nil or anchor == WidgetId() or key == WidgetId():
    return
  inc ui.tipSeq
  var entry = ui.tips.mgetOrPut(key, TooltipEntry()).addr
  entry.body = body
  entry.seq = ui.tipSeq
  entry.owner = ui.gui.runtime.currentRegion()
  entry.declaredAt = ui.gui.frameIndex()
  entry.anchor = anchor
  entry.clipRect = clipRect
  entry.useRect = useRect

proc tooltip*(ui: var WidgetUi; anchor: WidgetId; text: string;
              shortcut = "") =
  ## call every frame after building the widget. empty text+shortcut = no tip
  if text.strip.len == 0 and shortcut.strip.len == 0:
    return
  let tipText = text
  let tipShortcut = shortcut
  ui.registerTip(anchor, anchor, proc(): WidgetNode {.closure.} =
    tooltipCard(body = tipText, shortcut = tipShortcut))

proc tooltipRect*(ui: var WidgetUi; anchor, zone: WidgetId; hitRect: Rect;
                  text: string; shortcut = "") =
  ## tip for a hit zone inside a custom-painted host widget: anchor is the
  ## host (bounds, occlusion, surface), zone a stable unique id for the
  ## zone, hitRect the zone in window coordinates this frame. call every
  ## frame the zone exists. empty text+shortcut = no tip
  if text.strip.len == 0 and shortcut.strip.len == 0:
    return
  if hitRect.w <= 0 or hitRect.h <= 0:
    return
  let tipText = text
  let tipShortcut = shortcut
  ui.registerTip(zone, anchor, proc(): WidgetNode {.closure.} =
    tooltipCard(body = tipText, shortcut = tipShortcut),
    clipRect = hitRect, useRect = true)

proc tooltipBody*(ui: var WidgetUi; anchor: WidgetId; body: TooltipBody) =
  ui.registerTip(anchor, anchor, body)

macro withTip*(ui: untyped; anchor: untyped; body: untyped): untyped =
  ## block form. `ui` inside is the closure's param, not a capture —
  ## rename your ui var freely
  let param = if ui.kind == nnkIdent: ui else: ident("ui")
  result = quote do:
    tooltipBody(`ui`, `anchor`,
                proc(`param`: var WidgetUi): WidgetNode {.closure.} = `body`)

proc tip*(node: WidgetNode; ui: var WidgetUi; anchor: WidgetId;
          text: string; shortcut = ""): WidgetNode =
  ui.tooltip(anchor, text, shortcut)
  node

proc tipBody*(node: WidgetNode; ui: var WidgetUi; anchor: WidgetId;
          body: TooltipBody): WidgetNode =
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
  ## node's own id; containers have none, use the explicit-anchor form
  ui.tooltip(node.tipAnchor("tip"), text, shortcut)
  node

proc tipBody*(node: WidgetNode; ui: var WidgetUi; body: TooltipBody): WidgetNode =
  ui.tooltipBody(node.tipAnchor("tipBody"), body)
  node

macro withTip*(node: untyped; ui: untyped; anchor: untyped;
             body: untyped): untyped =
  let param = if ui.kind == nnkIdent: ui else: ident("ui")
  result = quote do:
    block:
      let tipNode = `node`
      tipNode.tooltipBody(`ui`, `anchor`,
        proc(`param`: var WidgetUi): WidgetNode {.closure.} = `body`)
      tipNode

proc tooltipLayer*(ui: var WidgetUi) =
  ## floating the winner; call once per frame at end of draw. the winner
  ## is the due tip with keyboard focus, else the smallest anchor area
  ## (the most specific zone under the pointer), else the latest
  ## registration. hover tips wait out tipDelay; focus tips are due now.
  if ui.tips.len == 0:
    return
  let frameNow = ui.gui.frameIndex()
  let now = getMonoTime()
  let menuOpen = ui.popup != WidgetId()
  let heldOrDragging = ui.pointerHeld or ui.dragging != WidgetId()
  let focusLive = ui.activeForced().isNone
  var winnerKey = WidgetId()
  var winnerAnchor = WidgetId()
  var winnerBody: TooltipBody
  var winnerFocus = false
  var winnerArea = high(float32)
  var bestSeq = -1
  var gone: seq[WidgetId]
  var wake = none(Duration)
  for key, entry in ui.tips.mpairs:
    let anchor = if entry.anchor != WidgetId(): entry.anchor else: key
    let bounds = ui.gui.widgetBounds(anchor)
    let boundsOk = bounds.isSome
    let area = if entry.useRect:
        max(0'f32, entry.clipRect.w) * max(0'f32, entry.clipRect.h)
      elif boundsOk:
        max(0'f32, bounds.get.w) * max(0'f32, bounds.get.h)
      else:
        high(float32)
    let ownerLive = entry.owner != WidgetId() and
      ui.gui.runtime.isLive(entry.owner)
    let ownerRanNow = ownerLive and
      ui.gui.runtime.regionCompletedFrame(entry.owner) == frameNow
    if entry.body == nil or
        (ownerRanNow and entry.declaredAt != frameNow) or
        (entry.declaredAt != frameNow and not boundsOk and not ownerLive):
      gone.add key
      continue
    let blocked = heldOrDragging or (menuOpen and
      (entry.useRect or ui.gui.layerOf(anchor) == 0))
    var foc = false
    var over = false
    if not blocked:
      if entry.useRect:
        let snap = ui.inputSnapshot()
        over = boundsOk and not snap.pointerOutside and
          entry.clipRect.contains(snap.pointer) and ui.over(anchor, snap.pointer)
      else:
        foc = focusLive and ui.focused(anchor)
        over = foc or ui.hovered(anchor)
    if blocked or not over:
      entry.since = none(MonoTime)
      continue
    if entry.since.isNone:
      entry.since = some(now)
    let dueAt = entry.since.get + ui.tipDelay
    if not foc and now < dueAt:
      let remaining = dueAt - now
      if wake.isNone or remaining < wake.get:
        wake = some(remaining)
      continue
    let better = winnerBody == nil or (foc and not winnerFocus) or
      (foc == winnerFocus and (area < winnerArea or
        (area == winnerArea and entry.seq > bestSeq)))
    if better:
      winnerKey = key
      winnerAnchor = anchor
      winnerBody = entry.body
      winnerFocus = foc
      winnerArea = area
      bestSeq = entry.seq
  for key in gone:
    ui.tips.del(key)
  if wake.isSome:
    ui.gui.wakeIn(wake.get)
  if winnerBody != nil:
    let content = winnerBody()
    if not content.isEmpty:
      ui.popover(tipKey(winnerKey), winnerAnchor, content,
                 point = AttachTopLeft, anchorPoint = AttachBottomLeft,
                 offsetY = 6, z = TooltipZ, padding = 8, radius = 8,
                 passThrough = true)

# ambient forwards

proc tooltip*(anchor: WidgetId; text: string; shortcut = "") =
  currentUi().tooltip(anchor, text, shortcut)

proc tooltipBody*(anchor: WidgetId; body: TooltipBody) =
  currentUi().tooltipBody(anchor, body)

proc tooltipRect*(anchor, zone: WidgetId; hitRect: Rect; text: string;
                shortcut = "") =
  currentUi().tooltipRect(anchor, zone, hitRect, text, shortcut)

proc tooltipLayer*() =
  currentUi().tooltipLayer()

proc tip*(node: WidgetNode; anchor: WidgetId;
          text: string; shortcut = ""): WidgetNode =
  tooltip(anchor, text, shortcut)
  node

proc tip*(node: WidgetNode; text: string; shortcut = ""): WidgetNode =
  tooltip(node.tipAnchor("tip"), text, shortcut)
  node

proc tipBody*(node: WidgetNode; anchor: WidgetId;
              body: TooltipBody): WidgetNode =
  tooltipBody(anchor, body)
  node

proc tipBody*(node: WidgetNode; body: TooltipBody): WidgetNode =
  tooltipBody(node.tipAnchor("tipBody"), body)
  node

macro withTip*(anchor: untyped; body: untyped): untyped =
  result = quote do:
    tooltipBody(`anchor`, proc(): WidgetNode {.closure.} = `body`)

macro withTip*(node: untyped; anchor: untyped; body: untyped): untyped =
  result = quote do:
    block:
      let tipNode = `node`
      tipNode.tipBody(`anchor`, proc(): WidgetNode {.closure.} = `body`)
      tipNode
