## Shared Unicode editing state for the single- and multi-line fields.

import std/[strutils, tables, unicode]
import bumpy
import ./context

proc runeString(chars: openArray[Rune]): string =
  for ch in chars: result.add ch

proc replace(chars: var seq[Rune]; edit: var EditState; text: string) =
  let first = min(edit.caret, edit.anchor)
  let last = max(edit.caret, edit.anchor)
  let inserted = text.toRunes()
  chars = chars[0 ..< first] & inserted & chars[last ..< chars.len]
  edit.caret = first + inserted.len
  edit.anchor = edit.caret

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

proc editField*(ui: var WidgetUi; id: WidgetId; value: var string; multiline: bool):
    tuple[changed, committed: bool] =
  let initial = value
  var edit = ui.edits.getOrDefault(id)
  defer: ui.edits[id] = edit
  var chars = value.toRunes()
  if not focused(id):
    if edit.active:
      edit.active = false
      result.committed = true
    return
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
      value = edit.original
      edit.active = false
      blur()
      return (value != initial, false)
    of Enter:
      if multiline: chars.replace(edit, "\n")
      else:
        result.committed = true
        edit.original = chars.runeString()
      movement = false
    of Left: destination = if ctrl or alt: chars.wordEdge(caret, -1) else: max(0, caret - 1)
    of Right: destination = if ctrl or alt: chars.wordEdge(caret, 1) else: min(chars.len, caret + 1)
    of Home: destination = chars.lineStart(caret)
    of End: destination = chars.lineEnd(caret)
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
      chars.replace(edit, "")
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
      of 'a':
        if ctrl: destination = chars.lineStart(caret)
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
          chars.replace(edit, "")
      of 'y':
        movement = false
        if ctrl: chars.replace(edit, edit.kill)
      else: movement = false
    else:
      movement = false
    if movement and destination != caret:
      edit.caret = destination
      if not shift: edit.anchor = destination

  let text = if multiline: ui.input.text else: ui.input.text.replace("\n", "").replace("\r", "")
  if text.len > 0: chars.replace(edit, text)
  value = chars.runeString()
  result.changed = value != initial

proc widthOf(font: WidgetFont; chars: seq[Rune]; first, last: int;
               size: float32): float32 =
  if last <= first: return 0
  font.textWidthRunes(chars.toOpenArray(first, last - 1), size)

proc fieldNode*(ui: var WidgetUi; id: WidgetId; value, placeholder: string;
                width: float32; rows, maxLines: int; grow = 0'f32): WidgetNode =
  var edit = ui.edits.getOrDefault(id)
  let characters = value.toRunes()
  let caret = min(characters.len, edit.caret)
  let caretLine = characters[0 ..< caret].runeString().count('\n')
  let lines = (if value.len > 0: value else: placeholder).splitLines()
  var lineRunes: seq[seq[Rune]]
  for line in lines:
    lineRunes.add line.toRunes()
  let heightRows = clamp(lines.len, rows, maxLines)
  let lineHeight = 22'f32
  let area = ui.gui.widgetBounds(id)
  let shownRows = if area.isSome:
    max(heightRows, int((area.get.h - 12) / lineHeight))
  else:
    heightRows
  let isFocused = focused(id)
  if isFocused:
    edit.scroll = clamp(edit.scroll, max(0, caretLine - shownRows + 1), caretLine)
  let first = clamp(edit.scroll, 0, max(0, lines.len - shownRows))
  let theme = ui.theme
  let font = ui.font
  let height = max(36'f32, lineHeight * heightRows.float32 + 12)
  let ink = if value.len > 0: theme.text else: theme.muted
  if isFocused and area.isSome and ui.input.pressed.isSome and
      ui.over(id, ui.input.pressed.get) and value.len > 0:
    let point = ui.input.pressed.get
    let targetLine = clamp(first + int((point.y - area.get.y - 6) / lineHeight), 0, lines.high)
    var at = 0
    for i in 0 ..< targetLine: at += lines[i].runeLen + 1
    let target = max(0'f32, point.x - area.get.x - 10)
    var prefix = ""
    for ch in lines[targetLine].runes:
      let previous = font.textWidth(prefix, 16)
      prefix.add ch
      if (previous + font.textWidth(prefix, 16)) / 2 > target: break
      inc at
    edit.caret = at
    edit.anchor = at

  ui.edits[id] = edit
  let cursor = edit.caret
  let selectionStart = min(cursor, edit.anchor)
  let selectionEnd = max(cursor, edit.anchor)
  let command = CustomDraw(signature: hash((value, placeholder, isFocused, cursor,
    selectionStart, selectionEnd, first, shownRows, ink.r, ink.g, ink.b, ink.a,
    theme.border.r, theme.accent.r)), paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
    let paintRows = max(1, int((bounds.h - 12'f32) / lineHeight))
    var offset = 0
    for row, line in lines:
      let count = line.runeLen
      if row >= first and row < first + paintRows:
        let top = bounds.y + 6 + (row - first).float32 * lineHeight
        let chars = lineRunes[row]
        var start = 0
        if isFocused and value.len > 0 and cursor >= offset and cursor <= offset + count:
          let localCaret = cursor - offset
          while start < localCaret and
              widthOf(font, chars, start, localCaret, 16) > bounds.w - 24:
            inc start
        let left = bounds.x + 10
        let avail = max(0'f32, bounds.w - 20)
        if isFocused and value.len > 0:
          let a = clamp(selectionStart - offset, start, count)
          let b = clamp(selectionEnd - offset, start, count)
          let beginX = min(avail, widthOf(font, chars, start, a, 16))
          let endX = min(avail, widthOf(font, chars, start, b, 16))
          if endX > beginX:
            artist.fillRect(rect(left + beginX, top, endX - beginX, lineHeight), theme.border)
        if count > start:
          font.drawWidgetRunes(artist, chars.toOpenArray(start, count - 1),
            rect(left, top, avail, lineHeight), 16, ink)
        if isFocused and cursor >= offset + start and cursor <= offset + count and
            (value.len > 0 or row == 0):
          let caretX = min(avail, widthOf(font, chars, start, cursor - offset, 16))
          artist.fillRect(rect(left + caretX, top + 2, 1, lineHeight - 4), theme.accent)
      offset += count + 1)
  let node = ui.gui.build:
    box(id, id = id, width = px(width), height = px(height)):
      fill(theme.field)
      outline(ui.controlBorder(id))
      command
  if grow > 0:
    node.withSizing(grow = grow, limits = SizeLimits(min: 34'px))
  else:
    node
