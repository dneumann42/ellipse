import std/[strutils, tables, unicode]
import bumpy
import sdl3
import ./context

proc runeString(chars: openArray[Rune]): string =
  for ch in chars: result.add ch

proc replace(chars: var seq[Rune]; edit: var EditState; text: string; dirty: var bool) =
  let first = min(edit.caret, edit.anchor)
  let last = max(edit.caret, edit.anchor)
  let inserted = text.toRunes()
  chars = chars[0 ..< first] & inserted & chars[last ..< chars.len]
  edit.caret = first + inserted.len
  edit.anchor = edit.caret
  dirty = true

proc cacheSample(value: string; index: int): char =
  if value.len == 0: '\0' else: value[clamp(index, 0, value.len - 1)]

proc cacheMatches(edit: var EditState; value: string): bool =
  if not edit.cacheValid or edit.cachedText.len != value.len:
    return false
  if value.len == 0:
    return true
  if cast[pointer](unsafeAddr value[0]) ==
      cast[pointer](unsafeAddr edit.cachedText[0]):
    return edit.cacheSampleHead == value[0] and
      edit.cacheSampleMid == value[value.len div 2] and
      edit.cacheSampleTail == value[^1]
  if edit.cachedText == value:
    edit.cachedText = value
    return true
  false

proc storeCache(edit: var EditState; value: string; chars: seq[Rune]) =
  edit.cachedText = value
  edit.cachedRunes = chars
  edit.cacheValid = true
  edit.linesValid = false
  edit.cacheSampleHead = cacheSample(value, 0)
  edit.cacheSampleMid = cacheSample(value, value.len div 2)
  edit.cacheSampleTail = cacheSample(value, value.len - 1)

func lineStart(chars: seq[Rune]; at: int): int =
  result = at
  while result > 0 and chars[result - 1] != Rune(10): dec result

func lineEnd(chars: seq[Rune]; at: int): int =
  result = at
  while result < chars.len and chars[result] != Rune(10): inc result

func space(ch: Rune): bool =
  ch in [Rune(32), Rune(9), Rune(10)]

func wordEdge(chars: seq[Rune]; at, direction: int): int =
  result = at
  if direction < 0:
    while result > 0 and chars[result - 1].space(): dec result
    while result > 0 and not chars[result - 1].space(): dec result
  else:
    while result < chars.len and chars[result].space(): inc result
    while result < chars.len and not chars[result].space(): inc result

proc editField*(ui: var WidgetUi; id: WidgetId; value: var string; multiline: bool; code = false):
    tuple[changed, committed: bool] =
  let initial = value
  var edit = ui.edits.getOrDefault(id)
  defer: ui.edits[id] = edit
  if not focused(id):
    if edit.active:
      edit.active = false
      result.committed = true
    return
  let cacheHit = cacheMatches(edit, value)
  var chars = if cacheHit: edit.cachedRunes else: value.toRunes()
  var dirty = false
  if not edit.active or gainedFocus(id):
    edit.active = true
    edit.original = value
    edit.caret = chars.len
    edit.anchor = edit.caret

  edit.caret = clamp(edit.caret, 0, chars.len)
  edit.anchor = clamp(edit.anchor, 0, chars.len)
  for stroke in ui.input.keys:
    let ctrl = stroke.ctrl
    let alt = stroke.alt
    let shift = stroke.shift
    let caret = edit.caret
    var destination = caret
    var movement = true
    case stroke.kind
    of Escape:
      if not code:
        value = edit.original
      edit.active = false
      edit.cacheValid = false
      edit.linesValid = false
      blur()
      return (value != initial, false)
    of Enter:
      if multiline:
        var newline = "\n"
        if code:
          let first = chars.lineStart(caret)
          var finish = first
          while finish < caret and chars[finish] == Rune(32):
            inc finish
          newline.add repeat(' ', finish - first)
          if caret > first and chars[caret - 1] in [Rune(58), Rune(61)]:
            newline.add "  "
        chars.replace(edit, newline, dirty)
      else:
        result.committed = true
        edit.original = chars.runeString()
      movement = false
    of Left: destination = if ctrl or alt: chars.wordEdge(caret, -1) else: max(0, caret - 1)
    of Right: destination = if ctrl or alt: chars.wordEdge(caret, 1) else: min(chars.len, caret + 1)
    of Home: destination = if code and ctrl: 0 else: chars.lineStart(caret)
    of End: destination = if code and ctrl: chars.len else: chars.lineEnd(caret)
    of Up, Down:
      let first = chars.lineStart(caret)
      let last = chars.lineEnd(caret)
      if stroke.kind == Up and first > 0:
        destination = min(first - 1, chars.lineStart(first - 1) + caret - first)
      elif stroke.kind == Down and last < chars.len:
        destination = min(chars.lineEnd(last + 1), last + 1 + caret - first)
    of Backspace, Delete:
      movement = false
      if edit.anchor == caret:
        edit.anchor = if stroke.kind == Backspace: max(0, caret - 1)
                      else: min(chars.len, caret + 1)
      chars.replace(edit, "", dirty)
    of Letter:
      case stroke.ch
      of 'p', 'n':
        if ctrl:
          let first = chars.lineStart(caret)
          let last = chars.lineEnd(caret)
          if stroke.ch == 'p' and first > 0:
            destination = min(first - 1, chars.lineStart(first - 1) + caret - first)
          elif stroke.ch == 'n' and last < chars.len:
            destination = min(chars.lineEnd(last + 1), last + 1 + caret - first)
      of 'o':
        if ctrl:
          # Emacs open-line: new line above, caret on it.
          movement = false
          let ls = chars.lineStart(caret)
          edit.caret = ls
          edit.anchor = ls
          chars.replace(edit, "\n", dirty)
          edit.caret = ls
          edit.anchor = ls
      of 'a':
        if ctrl and code:
          edit.anchor = 0
          edit.caret = chars.len
          movement = false
        elif ctrl:
          destination = chars.lineStart(caret)
      of 'c', 'v', 'x':
        movement = false
        if ctrl and code:
          if stroke.ch == 'v' and sdl3.hasClipboardText():
            let raw = sdl3.getClipboardText()
            if raw != nil:
              chars.replace(edit, ($raw).replace("\r\n", "\n"), dirty)
              sdl3.sdlFree(raw)
          elif stroke.ch != 'v' and edit.anchor != caret:
            let selected = chars[min(edit.anchor, caret) ..< max(edit.anchor, caret)]
            if sdl3.setClipboardText(selected.runeString().cstring) and stroke.ch == 'x':
              chars.replace(edit, "", dirty)
      of 'e':
        if ctrl: destination = chars.lineEnd(caret)
      of 'b':
        if ctrl: destination = max(0, caret - 1)
        elif alt: destination = chars.wordEdge(caret, -1)
      of 'f':
        if ctrl: destination = min(chars.len, caret + 1)
        elif alt: destination = chars.wordEdge(caret, 1)
      of 'g':
        if ctrl:
          value = edit.original
          edit.active = false
          edit.cacheValid = false
          edit.linesValid = false
          blur()
          return (value != initial, false)
      of 'h', 'k', 'u', 'w', 'd':
        movement = false
        if ctrl or (alt and stroke.ch == 'd'):
          if edit.anchor == caret:
            case stroke.ch
            of 'h': edit.anchor = max(0, caret - 1)
            of 'k': edit.anchor = chars.lineEnd(caret)
            of 'u': edit.anchor = chars.lineStart(caret)
            of 'w': edit.anchor = chars.wordEdge(caret, -1)
            else: edit.anchor = if alt: chars.wordEdge(caret, 1) else: min(chars.len, caret + 1)
          if stroke.ch in {'k', 'u', 'w'} or (alt and stroke.ch == 'd'):
            edit.kill = chars[min(edit.anchor, caret) ..< max(edit.anchor, caret)].runeString()
          chars.replace(edit, "", dirty)
      of 'y':
        movement = false
        if ctrl: chars.replace(edit, edit.kill, dirty)
      else: movement = false
    else:
      movement = false
    if movement and destination != caret:
      edit.caret = destination
      if not shift: edit.anchor = destination

  let text = if multiline: ui.input.text else: ui.input.text.replace("\n", "").replace("\r", "")
  if text.len > 0: chars.replace(edit, text, dirty)
  if dirty:
    value = chars.runeString()
    result.changed = value != initial
    storeCache(edit, value, chars)
  else:
    result.changed = false
    if not cacheHit:
      storeCache(edit, value, chars)

proc widthOf(font: WidgetFont; chars: seq[Rune]; first, last: int;
               size: float32): float32 =
  if last <= first: return 0
  font.textWidthRunes(chars.toOpenArray(first, last - 1), size)

proc fieldNode*(ui: var WidgetUi; id: WidgetId; value, placeholder: string;
                width: float32; rows, maxLines: int; grow = 0'f32; code = false): WidgetNode =
  let vst = ui.visualState(id)
  if vst != wsDisabled and not ui.cursorSuppressed():
    ui.noteCursor(id, ckText)
  var edit = ui.edits.getOrDefault(id)
  let cacheHit = cacheMatches(edit, value)
  var characters = if cacheHit: edit.cachedRunes else: value.toRunes()
  if not cacheHit:
    storeCache(edit, value, characters)
  let caret = min(characters.len, edit.caret)
  var lines: seq[string]
  var lineRunes: seq[seq[Rune]]
  var lineStarts: seq[int]
  if value.len > 0 and edit.linesValid:
    lines = edit.cachedLines
    lineRunes = edit.cachedLineRunes
    lineStarts = edit.lineStarts
  else:
    lines = (if value.len > 0: value else: placeholder).splitLines()
    if value.len > 0:
      lineStarts = @[0]
      var start = 0
      for i, ch in characters:
        if ch == Rune(10):
          lineRunes.add characters[start ..< i]
          start = i + 1
          lineStarts.add(start)
      lineRunes.add characters[start ..< characters.len]
      if lines.len != lineRunes.len:
        lineRunes = @[]
        for line in lines:
          lineRunes.add line.toRunes()
        lineStarts = @[0]
        var acc = 0
        for lr in lineRunes:
          acc += lr.len + 1
          lineStarts.add(acc)
      edit.cachedLines = lines
      edit.cachedLineRunes = lineRunes
      edit.lineStarts = lineStarts
      edit.linesValid = true
    else:
      for line in lines:
        lineRunes.add line.toRunes()
      lineStarts = @[0]
  let caretLine = block:
    var lo = 0
    var hi = lineStarts.len
    while lo < hi:
      let mid = (lo + hi) div 2
      if lineStarts[mid] <= caret:
        lo = mid + 1
      else:
        hi = mid
    max(0, lo - 1)
  let heightRows = clamp(lines.len, rows, maxLines)
  let singleLine = maxLines == 1
  let lineHeight = if singleLine: 20'f32 else: 22'f32
  let padY = if singleLine: (controlHeight - lineHeight) / 2 else: 6'f32
  let textSize = if singleLine: controlTextSize else: 16'f32
  let area = ui.gui.widgetBounds(id)
  let shownRows = if area.isSome:
    max(heightRows, int((area.get.h - 2 * padY) / lineHeight))
  else:
    heightRows
  let isFocused = ui.focused(id)
  if isFocused:
    edit.scroll = clamp(edit.scroll, max(0, caretLine - shownRows + 1), caretLine)
  let first = clamp(edit.scroll, 0, max(0, lines.len - shownRows))
  let theme = ui.theme
  let font = if code and ui.codeFont != nil: ui.codeFont else: ui.font
  let height = max(controlHeight, lineHeight * heightRows.float32 + 2 * padY)
  let ink = if vst == wsDisabled: theme.muted
            elif value.len > 0: theme.text else: theme.muted
  let press = if isFocused and area.isSome and value.len > 0: ui.pressIn(id)
              else: none(Vec2)
  if press.isSome:
    let point = press.get
    let targetLine = clamp(first + int((point.y - area.get.y - padY) / lineHeight), 0, lines.high)
    var at = 0
    for i in 0 ..< targetLine: at += lines[i].runeLen + 1
    let target = max(0'f32, point.x - area.get.x - 10)
    var prefix = ""
    for ch in lines[targetLine].runes:
      let previous = font.textWidth(prefix, textSize)
      prefix.add ch
      if (previous + font.textWidth(prefix, textSize)) / 2 > target: break
      inc at
    edit.caret = at
    edit.anchor = at

  # compute the caret anim here, in build — paint just snapshots
  # plain values. animStep keeps the region awake while it moves.
  let liveCaret = min(characters.len, edit.caret)
  let caretAvail = max(0'f32,
    (if area.isSome: area.get.w else: width) - 20)
  var caretTargetLocal = vec2(10, padY + (caretLine - first).float32 * lineHeight)
  if caretLine >= 0 and caretLine < lineRunes.len:
    let rowRunes = lineRunes[caretLine]
    let lineOff = if caretLine < lineStarts.len: lineStarts[caretLine] else: 0
    let localCaret = clamp(liveCaret - lineOff, 0, rowRunes.len)
    var hStart = 0
    if value.len > 0:
      while hStart < localCaret and
          widthOf(font, rowRunes, hStart, localCaret, textSize) > caretAvail - 4:
        inc hStart
    caretTargetLocal.x = 10 + min(caretAvail,
      widthOf(font, rowRunes, hStart, localCaret, textSize))
  var caretDrawingPos = caretTargetLocal
  var caretGrowNow = 1'f32
  if isFocused:
    if not edit.caretAnimInit:
      edit.caretPos = initAnimated(caretTargetLocal, caretGlide)
      edit.caretGrow = initAnimated(0'f32, caretGrowIn)
      edit.caretAnimInit = true
    caretDrawingPos = ui.animStep(edit.caretPos, caretTargetLocal)
    caretGrowNow = ui.animStep(edit.caretGrow, 1'f32)
  else:
    edit.caretAnimInit = false
    edit.caretPos.snapTo(caretTargetLocal)
    edit.caretGrow.snapTo(0'f32)
  let snapCaretPos = caretDrawingPos
  let snapCaretGrow = caretGrowNow

  ui.edits[id] = edit
  let cursor = edit.caret
  let selectionStart = min(cursor, edit.anchor)
  let selectionEnd = max(cursor, edit.anchor)
  let command = CustomDraw(signature: hash((value, placeholder, isFocused, cursor,
    selectionStart, selectionEnd, first, shownRows, ink.r, ink.g, ink.b, ink.a,
    theme.border.r, theme.accent.r,
    int(snapCaretPos.x * 8), int(snapCaretPos.y * 8),
    int(snapCaretGrow * 100))), paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
    let paintRows = max(1, int((bounds.h - 2 * padY) / lineHeight))
    var offset = 0
    for row, line in lines:
      let count = line.runeLen
      if row >= first and row < first + paintRows:
        let top = bounds.y + padY + (row - first).float32 * lineHeight
        let chars = lineRunes[row]
        var start = 0
        if isFocused and value.len > 0 and cursor >= offset and cursor <= offset + count:
          let localCaret = cursor - offset
          while start < localCaret and
              widthOf(font, chars, start, localCaret, textSize) > bounds.w - 24:
            inc start
        let left = bounds.x + 10
        let avail = max(0'f32, bounds.w - 20)
        if isFocused and value.len > 0:
          let a = clamp(selectionStart - offset, start, count)
          let b = clamp(selectionEnd - offset, start, count)
          let beginX = min(avail, widthOf(font, chars, start, a, textSize))
          let endX = min(avail, widthOf(font, chars, start, b, textSize))
          if endX > beginX:
            artist.fillRect(rect(left + beginX, top, endX - beginX, lineHeight), theme.border)
        if count > start:
          font.drawWidgetRunes(artist, chars.toOpenArray(start, count - 1),
            rect(left, top, avail, lineHeight), textSize, ink)
      offset += count + 1
    if isFocused and snapCaretGrow > 0.01'f32 and
        (value.len > 0 or caretLine == 0):
      let grow = clamp(snapCaretGrow, 0'f32, 1.25'f32)
      let caretH = (lineHeight - 4) * grow
      let caretW = 2 * grow
      artist.fillRect(rect(bounds.x + snapCaretPos.x - (caretW - 1) / 2,
        bounds.y + snapCaretPos.y + 2 + ((lineHeight - 4) - caretH) / 2,
        caretW, caretH), theme.accent))
  let node = ui.build:
    box(id, id = id, width = px(width), height = px(height)):
      fill(if vst == wsDisabled: withAlpha(theme.field, 0.5'f32)
           elif vst == wsDepressed: shade(theme.field, 0.82'f32)
           else: theme.field)
      outline(ui.controlBorder(id))
      command
  if grow > 0:
    node.withSizing(grow = grow, limits = SizeLimits(min: px(if singleLine: controlHeight else: 34'f32)))
  else:
    node

# ambient forwards
proc editField*(id: WidgetId; value: var string; multiline: bool; code = false):
    tuple[changed, committed: bool] =
  currentUi().editField(id, value, multiline, code)

proc fieldNode*(id: WidgetId; value, placeholder: string;
                width: float32; rows, maxLines: int; grow = 0'f32; code = false): WidgetNode =
  currentUi().fieldNode(id, value, placeholder, width, rows, maxLines, grow, code)
