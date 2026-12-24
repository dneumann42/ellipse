## one tip at a time: the due tip whose anchor is hovered (after
## `ui.tipDelay`, 450ms from the plugin, 0 = instant) or focused (due
## at once). bodies are lazy — built only while shown, so they don't
## register hover/focus early. call `tooltipLayer` at end of draw.
##
##   save.tip(ui, "Save", shortcut = "Ctrl+S")  # chained onto node
##   save.tipCard(ui, "Save", "Saves the project", "Ctrl+S")
##   ui.tooltip(id, "text")                     # call every frame

import std/[macros, monotimes, strutils, tables, times, unicode]
import ./[context, label, button, popover]
import ../layouts

const
  DefaultTipDelay* = initDuration(milliseconds = 450)
  DefaultTipMaxWidth* = 300'f32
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
                  maxWidth = DefaultTipMaxWidth): WidgetNode =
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
                  maxWidth = DefaultTipMaxWidth): WidgetNode =
  currentUi().tooltipCard(title, body, shortcut, maxWidth)

proc tooltipRows*(ui: var WidgetUi;
                  rows: openArray[tuple[key, val: string]]): WidgetNode =
  var cells: seq[WidgetNode]
  for entry in rows:
    cells.add row([Label( entry.key, size = 13, height = 21, muted = true),
                   Label( entry.val, size = 13, height = 21)], gap = 12'px)
  column(cells, gap = 2'px)

func isEmptyTip(content: TipContent): bool =
  case content:
  of Text(text): text.strip.len == 0 and content.shortcut.strip.len == 0
  of Card(body): content.title.strip.len == 0 and body.strip.len == 0 and
      content.shortcut.strip.len == 0
  of Rows(rows): rows.len == 0 and content.title.strip.len == 0 and
      content.foot.strip.len == 0
  of Custom(node): node.isEmpty

proc appendTipFoot(node: WidgetNode; foot: string): WidgetNode =
  if foot.len == 0:
    result = node
  else:
    result = column([node,
      Label(foot, size = 13, height = 21, muted = true)], gap = 4'px)

proc renderTipContent(ui: var WidgetUi; content: TipContent): WidgetNode =
  ## built only while shown — no hover/focus registered while hidden
  case content:
  of Text(text):
    result = appendTipFoot(tooltipCard(body = text,
      shortcut = content.shortcut), content.foot)
  of Card(body):
    result = appendTipFoot(tooltipCard(title = content.title, body = body,
      shortcut = content.shortcut), content.foot)
  of Rows(rows):
    var cells: seq[WidgetNode]
    if content.title.len > 0:
      cells.add Label(content.title, size = 15, height = 24)
    cells.add tooltipRows(ui, rows)
    if content.foot.len > 0:
      cells.add Label(content.foot, size = 13, height = 21, muted = true)
    result = column(cells, gap = 3'px)
  of Custom(node):
    result = node

proc registerTip(ui: var WidgetUi; key, anchor: WidgetId;
                   content: TipContent; clipRect = Rect(); useRect = false) =
  if isEmptyTip(content) or anchor == WidgetId() or key == WidgetId():
    return
  inc ui.tipSeq
  let isNew = not ui.tips.hasKey(key)
  var entry = ui.tips.mgetOrPut(key, TooltipEntry()).addr
  entry.content = content
  entry.seq = ui.tipSeq
  entry.owner = ui.gui.runtime.currentRegion()
  entry.declaredAt = ui.gui.frameIndex()
  entry.anchor = anchor
  entry.clipRect = clipRect
  entry.useRect = useRect
  entry.helpTopic = ""
  entry.helpTitle = ""
  if ui.helpResolver != nil and not anchor.widgetIdLabel.contains("/tip"):
    let resolved = ui.helpResolver(anchor)
    entry.helpTopic = resolved.topic
    entry.helpTitle = resolved.title
  if isNew and ui.popupRegion != WidgetId() and
      ui.gui.runtime.currentRegion() != ui.popupRegion:
    ui.gui.runtime.markRegionDirty(ui.popupRegion)

proc tooltip*(ui: var WidgetUi; anchor: WidgetId; text: string;
              shortcut = "") =
  ## call every frame after building the widget. empty text+shortcut = no tip
  if text.strip.len == 0 and shortcut.strip.len == 0:
    return
  ui.registerTip(anchor, anchor,
    TipContent(Text(text: text, shortcut: shortcut)))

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
  ui.registerTip(zone, anchor,
    TipContent(Text(text: text, shortcut: shortcut)),
    clipRect = hitRect, useRect = true)

proc tooltipContent*(ui: var WidgetUi; anchor: WidgetId;
                     content: TipContent) =
  ui.registerTip(anchor, anchor, content)

proc tip*(node: WidgetNode; ui: var WidgetUi; anchor: WidgetId;
          text: string; shortcut = ""): WidgetNode =
  ui.tooltip(anchor, text, shortcut)
  node

proc tipAnchor(node: WidgetNode; shape: string): WidgetId =
  try:
    result = layouts.id(node)
  except ValueError:
    raise newException(ValueError,
      shape & ": this node is a container and has no widget id; " &
      "pass the anchor explicitly")

proc tip*(node: WidgetNode; ui: var WidgetUi; text: string;
          shortcut = ""): WidgetNode =
  ## node's own id; containers have none, use the explicit-anchor form
  ui.tooltip(node.tipAnchor("tip"), text, shortcut)
  node

proc tipCard*(node: WidgetNode; ui: var WidgetUi; anchor: WidgetId;
              title, body, shortcut = ""): WidgetNode =
  ui.tooltipContent(anchor,
    TipContent(Card(title: title, body: body, shortcut: shortcut)))
  node

proc tipCard*(node: WidgetNode; ui: var WidgetUi;
              title, body, shortcut = ""): WidgetNode =
  ui.tooltipContent(node.tipAnchor("tipCard"),
    TipContent(Card(title: title, body: body, shortcut: shortcut)))
  node

proc tooltipLayer*(ui: var WidgetUi) =
  ## floating the winner; call once per frame at end of draw. the winner
  ## is the due tip with keyboard focus, else the smallest anchor area
  ## (the most specific zone under the pointer), else the latest
  ## registration. hover tips wait out tipDelay; focus tips are due now.
  ## a winner with a help topic gets an interactive panel whose Open
  ## button sets helpRequest; hovering that panel keeps the tip alive.
  if ui.tips.len == 0:
    ui.lastTipAnchor = WidgetId()
    ui.tipWinnerKey = WidgetId()
    return
  let frameNow = ui.gui.frameIndex()
  let now = getMonoTime()
  let snap = ui.inputSnapshot()
  let menuOpen = ui.popup != WidgetId()
  let focusLive = ui.activeForced().isNone
  var winnerKey = WidgetId()
  var winnerAnchor = WidgetId()
  var winnerContent: TipContent
  var winnerSet = false
  var winnerHelpTopic = ""
  var winnerHelpTitle = ""
  var winnerFocus = false
  var winnerArea = high(float32)
  var bestSeq = -1
  var hoverAnchor = WidgetId()
  var hoverFocus = false
  var hoverArea = high(float32)
  var hoverSeq = -1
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
    if isEmptyTip(entry.content) or
        (ownerRanNow and entry.declaredAt != frameNow) or
        (entry.declaredAt != frameNow and not boundsOk and not ownerLive):
      gone.add key
      continue
    let shownHelpPanel = key == ui.tipWinnerKey and
      entry.helpTopic.len > 0
    let blocked = (ui.pointerHeld and not shownHelpPanel) or
      ui.dragging != WidgetId() or (menuOpen and
      (entry.useRect or ui.gui.layerOf(anchor) == 0))
    var foc = false
    var over = false
    ## hover/focus sampling notes this region's interests even when
    ## blocked: skipping it on blocked runs would unregister every
    ## anchor and the popup layer could never wake on hover again
    if entry.useRect:
      over = boundsOk and not snap.pointerOutside and
        entry.clipRect.contains(snap.pointer) and ui.over(anchor, snap.pointer)
    else:
      foc = focusLive and ui.focused(anchor)
      over = foc or ui.hovered(anchor)
    if not over and not foc and shownHelpPanel and
        not snap.pointerOutside:
      let panel = ui.gui.layerPanel(tipKey(key))
      if panel.isSome:
        let grown = rect(panel.get.x - 4, panel.get.y - 10,
          panel.get.w + 8, panel.get.h + 14)
        over = grown.contains(snap.pointer)
    if blocked or not over:
      entry.since = none(MonoTime)
      continue
    if entry.since.isNone:
      entry.since = some(now)
    let hoverBetter = hoverAnchor == WidgetId() or (foc and not hoverFocus) or
      (foc == hoverFocus and (area < hoverArea or
        (area == hoverArea and entry.seq > hoverSeq)))
    if hoverBetter:
      hoverAnchor = anchor
      hoverFocus = foc
      hoverArea = area
      hoverSeq = entry.seq
    let dueAt = entry.since.get + ui.tipDelay
    if not foc and now < dueAt:
      let remaining = dueAt - now
      if wake.isNone or remaining < wake.get:
        wake = some(remaining)
      continue
    let better = not winnerSet or (foc and not winnerFocus) or
      (foc == winnerFocus and (area < winnerArea or
        (area == winnerArea and entry.seq > bestSeq)))
    if better:
      winnerKey = key
      winnerAnchor = anchor
      winnerContent = entry.content
      winnerSet = true
      winnerHelpTopic = entry.helpTopic
      winnerHelpTitle = entry.helpTitle
      winnerFocus = foc
      winnerArea = area
      bestSeq = entry.seq
  for key in gone:
    ui.tips.del(key)
  ui.lastTipAnchor = hoverAnchor
  ui.tipWinnerKey = winnerKey
  if wake.isSome:
    ui.gui.wakeIn(wake.get)
  if winnerSet:
    var content = renderTipContent(ui, winnerContent)
    var passThrough = true
    if winnerHelpTopic.len > 0 and not content.isEmpty:
      passThrough = false
      let theme = ui.theme
      let helpId = childId(tipKey(winnerKey).widgetIdLabel, "help")
      let topic = winnerHelpTopic
      let openBtn = Button(helpId, "Open", flat = true, width = px(56),
                           height = px(22)):
        event Pressed:
          currentUi().helpRequest = topic
      let footer = ui.build:
        row([Label("Help: " & winnerHelpTitle, size = 13, height = 22,
                   muted = true), openBtn],
            gap = 8'px, align = AlignCenter)
      let divider = ui.build:
        box(WidgetId(), height = 1'px):
          fill(theme.border)
      content = column([content, divider, footer], gap = 6'px)
    if not content.isEmpty:
      ui.popover(tipKey(winnerKey), winnerAnchor, content,
                 point = AttachTopLeft, anchorPoint = AttachBottomLeft,
                 offsetY = 6, z = TooltipZ, padding = 8, radius = 8,
                 passThrough = passThrough)

proc takeHelpRequest*(ui: var WidgetUi): string =
  ## reads and clears a help topic requested from a tip footer button;
  ## reading notes the request field so the region reruns on the next click
  result = ui.helpRequest
  if result.len > 0:
    ui.helpRequest = ""

proc takeHelpRequest*(): string =
  currentUi().takeHelpRequest()
# ambient forwards

proc tooltip*(anchor: WidgetId; text: string; shortcut = "") =
  currentUi().tooltip(anchor, text, shortcut)

proc tooltipContent*(anchor: WidgetId; content: TipContent) =
  currentUi().tooltipContent(anchor, content)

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

proc tipCard*(node: WidgetNode; anchor: WidgetId;
              title, body, shortcut = ""): WidgetNode =
  tooltipContent(anchor,
    TipContent(Card(title: title, body: body, shortcut: shortcut)))
  node

proc tipCard*(node: WidgetNode; title, body, shortcut = ""): WidgetNode =
  tooltipContent(node.tipAnchor("tipCard"),
    TipContent(Card(title: title, body: body, shortcut: shortcut)))
  node
