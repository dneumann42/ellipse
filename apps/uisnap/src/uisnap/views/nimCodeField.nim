import std/[algorithm, strutils, unicode]
import ellipse/ui/widgets
import ellipse/ui/widgets/editing
import ../model/types

type CompletionBinding* = tuple[name, typ: string]

proc completions(types: openArray[ProjectType]; bindings: openArray[CompletionBinding];
                 chars: seq[Rune]; caret: int):
    tuple[first, last: int, options: seq[string]] =
  result.first = caret
  result.last = caret
  while result.first > 0 and int(chars[result.first - 1]) in 0 .. 127 and
      char(chars[result.first - 1]) in IdentChars:
    dec result.first
  while result.last < chars.len and int(chars[result.last]) in 0 .. 127 and
      char(chars[result.last]) in IdentChars:
    inc result.last
  var prefix = ""
  for i in result.first ..< caret:
    prefix.add $chars[i]
  var names: seq[string]
  if result.first > 0 and chars[result.first - 1] == Rune(ord('.')):
    let dot = result.first - 1
    var start = dot
    while start > 0 and int(chars[start - 1]) in 0 .. 127 and
        char(chars[start - 1]) in IdentChars:
      dec start
    var receiver = ""
    for i in start ..< dot:
      receiver.add $chars[i]
    for binding in bindings:
      if binding.name != receiver:
        continue
      var typ = strutils.strip(binding.typ)
      typ.removePrefix("var ")
      for model in types:
        if normalizedIdent(model.name) == normalizedIdent(typ):
          for field in model.fields:
            names.add field.name
  else:
    for model in types:
      names.add model.name
    for binding in bindings:
      names.add binding.name
  for name in names:
    if name.toLowerAscii().startsWith(prefix.toLowerAscii()) and
        name notin result.options:
      result.options.add name
  result.options.sort()

widget NimCodeField(value: var string, types: openArray[ProjectType],
                    bindings: openArray[CompletionBinding], width = 560'f32,
                    rows = 10) -> WidgetNode {.Focusable, Region.}:
  let popup = widgetId(widgetIdLabel(id) & "/completions")
  var ui = currentUi()
  let open = currentPopup() == id
  let suggest = focused(id) and input.hasKey(F2)
  var picked = ""
  var suggestion: tuple[first, last: int, options: seq[string]]
  if open or suggest:
    let edit = ui.edits.getOrDefault(id)
    let chars = value.toRunes()
    suggestion = completions(types, bindings, chars, clamp(edit.caret, 0, chars.len))
    if focused(id) and suggestion.options.len > 0 and takeKey(Enter):
      picked = suggestion.options[0]
    elif takeKey(Escape) or pressedOutside(popup, id):
      setCurrentPopup(WidgetId())
    elif suggestion.options.len > 0:
      setCurrentPopup(id)
      var buttons: seq[WidgetNode]
      for i, name in suggestion.options:
        if i == 8: break
        let option = name
        let btn = Button(widgetId(widgetIdLabel(id) & "/complete/" & $i), option):
          event Pressed:
            picked = option
        buttons.add btn
      popover(popup, id, column(buttons, gap = 2'px), offsetY = 3)
    else:
      setCurrentPopup(WidgetId())
  if picked.len > 0:
    let chars = value.toRunes()
    value = $chars[0 ..< suggestion.first] & picked & $chars[suggestion.last .. ^1]
    var edit = ui.edits.getOrDefault(id)
    edit.caret = suggestion.first + picked.runeLen()
    edit.anchor = edit.caret
    ui.edits[id] = edit
    setCurrentPopup(WidgetId())
    invalidateAll()
  else:
    discard editField(id, value, true, code = true)
  fieldNode(id, value, "Nim source", width, rows, rows, code = true)
