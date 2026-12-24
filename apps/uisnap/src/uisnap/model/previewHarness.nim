## Canvas preview harness: generates a PreviewWidget wrapper in the
## preview copy's views file so the canvas can render any single
## project (or library) widget with Sample arguments, instead of
## only the project's RootView. Real project files are never
## touched: generation happens on the preview copy only (see
## controller/runtime.syncPreview), and edits autosave to the real
## files and mirror into the copy on every sync.

import std/strutils
import ellipse/ui/widgets
import ./[types, lookup, project, catalog]

proc setPreviewWidget*(m: var EditorModel; name: string) =
  ## point the canvas at `name`; the next preview sync regenerates
  ## the harness and the hotload watcher rebuilds the preview app
  if m.previewWidget.value == name:
    return
  m.previewWidget := name
  m.previewDirty = true
  if name.len > 0:
    m.status = "canvas widget: " & name

type HarnessParam = object
  name, typ: string
  hasDefault, injected, isSlot: bool

proc harnessParams(m: EditorModel; name: string):
    tuple[params: seq[HarnessParam], found: bool] =
  if name in m.projectWidgets:
    for p in projectWidgetParams(m, name):
      result.params.add HarnessParam(name: p.name, typ: p.typeText,
        hasDefault: p.hasDefault or p.defaultText.len > 0,
        injected: false, isSlot: p.typeText.startsWith("proc"))
    return (result.params, true)
  let (found, entry) = findWidget(name)
  if found:
    for p in entry.params:
      if p.injected and p.name != "id":
        continue
      result.params.add HarnessParam(name: p.name, typ: p.typ,
        hasDefault: p.hasDefault, injected: p.injected, isSlot: p.isSlot)
    return (result.params, true)
  (result.params, false)

proc sampleFor(widgetName, paramName, typ: string): string =
  ## Sample literal for one harness argument (mirrors the insert
  ## defaults in editing.makeInsertElem)
  let t = typ.strip()
  case t
  of "string":
    let p = paramName.toLowerAscii()
    result = "\"" & (if p in ["label", "text", "title", "caption",
      "placeholder"]: "New " & widgetName else: "new " & widgetName) & "\""
  of "int", "int32", "int64", "uint", "uint32":
    result = "0"
  of "float", "float32", "float64":
    result = "0.0"
  of "bool":
    result = "false"
  of "Length":
    result = "px(120)"
  of "WidgetId":
    result = "widgetId(\"uisnap/preview\")"
  else:
    if t.startsWith("openArray[") and t.endsWith("]"):
      result = "default(seq[" & t["openArray[".len ..< t.high] & "])"
    elif t.startsWith("seq["):
      result = "@[]"
    elif t.len > 0:
      result = "default(" & t & ")"
    else:
      result = "\"new " & widgetName & "\""

proc previewCallText*(m: EditorModel; name: string):
    tuple[callText, decls, err: string] =
  ## Sample call + var declarations for the harness widget body;
  ## defaulted params are omitted (named binding skips them)
  if name.len == 0:
    return ("", "", "no canvas widget selected")
  let (params, found) = harnessParams(m, name)
  if not found:
    return ("", "", "unknown widget '" & name & "'")
  var args: seq[string]
  var decls: seq[string]
  for p in params:
    if p.isSlot:
      continue
    if p.injected and p.name != "id":
      continue
    if p.name == "id" and p.typ.contains("WidgetId"):
      args.add "id = widgetId(\"uisnap/preview\")"
      continue
    if p.hasDefault:
      continue
    let t = p.typ.strip()
    if t in ["AppState", "var AppState"]:
      args.add p.name & " = appState"
      continue
    if t.startsWith("var "):
      let inner = t[4 ..^ 1].strip()
      let vn = "uisnapPreview" & p.name.capitalizeAscii()
      decls.add "var " & vn & ": " & inner
      args.add p.name & " = " & vn
      continue
    args.add p.name & " = " & sampleFor(name, p.name, t)
  (name & "(" & args.join(", ") & ")", decls.join("\n  "), "")

proc harnessWidgetSource*(m: EditorModel; name: string):
    tuple[path, text, err: string] =
  ## PreviewWidget wrapper appended to (the preview copy of) the
  ## file defining RootView, else the file defining `name`; empty
  ## path means no harness needed (RootView is the canvas widget)
  if name == "RootView" or name.len == 0:
    return ("", "", "")
  let (callText, decls, err) = previewCallText(m, name)
  if err.len > 0:
    return ("", "", err)
  var fileIdx = m.defFileOf.getOrDefault("RootView", -1)
  if fileIdx < 0:
    fileIdx = m.defFileOf.getOrDefault(name, -1)
  if fileIdx < 0 or fileIdx >= m.files.len:
    return ("", "", "canvas widget '" & name &
      "' has no project file to host the harness")
  let f = m.files[fileIdx]
  var expressions: seq[string]
  for p in harnessParams(m, name).params:
    expressions.add p.typ
  var text = renderDocPreview(f.doc, name, m.knownWidgets)
  text = modelImports(m, f.path, text, expressions) & text
  if not text.endsWith("\n"):
    text.add "\n"
  text.add "\nwidget PreviewWidget(appState: var AppState) -> WidgetNode {.Region.}:\n"
  if decls.len > 0:
    text.add "  " & decls & "\n"
  text.add "  " & callText & "\n"
  (f.path, text, "")

proc harnessEntrySource*(entryText: string; target: string):
    tuple[text, err: string] =
  ## point the generated entry's buildUi at the harness widget
  if target == "RootView" or target.len == 0:
    return (entryText, "")
  if "RootView(appState)" notin entryText:
    return ("", "entry does not call RootView(appState); canvas " &
      "widget switch needs a uisnap-generated entry")
  (entryText.replace("RootView(appState)", "PreviewWidget(appState)"), "")
