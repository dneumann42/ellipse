import std/[unittest, os, strutils]
import ellipse/uisnap/uisnap

proc findCalls(e: UiElem; name: string): seq[UiElem] =
  if e.kind == ueCall:
    if e.callName == name:
      result.add e
    for c in e.children:
      result.add findCalls(c, name)

proc findCalls(w: UiWidget; name: string): seq[UiElem] =
  for e in w.body:
    result.add findCalls(e, name)

let known: seq[string] = @["Label", "Button", "Badge", "TextLink", "IconButton"]

suite "uisnap doc model":
  test "unmodified doc renders byte-exact":
    let src = readFile("apps/gallery/src/gallery/views.nim")
    let (doc0, errors) = parseDoc(src, "views.nim")
    check errors.len == 0
    var doc = doc0
    classifyDoc(doc)
    check renderDoc(doc) == src

  test "widget tops classified with categories":
    let src = readFile("apps/gallery/src/gallery/views.nim")
    var (doc, _) = parseDoc(src, "views.nim")
    classifyDoc(doc)
    let names = definedWidgetNames(doc)
    check names.len >= 80
    check "HeaderClock" in names
    check "Counter" in names
    for t in doc.tops:
      if t.widgetName == "HeaderClock":
        check t.category == "display"
      if t.widgetName == "ThemePicker":
        check t.category == "input"

  test "Header body classifies layout + widget calls":
    let src = readFile("apps/gallery/src/gallery/views.nim")
    var (doc, _) = parseDoc(src, "views.nim")
    classifyDoc(doc)
    var headerIdx = -1
    for i, t in doc.tops:
      if t.widgetName == "Header": headerIdx = i
    let w = widgetView(doc, headerIdx, known)
    check w.body.len >= 1
    check w.body[0].kind == ueCall
    check w.body[0].callName == "row"
    var childNames: seq[string]
    for c in w.body[0].children:
      if c.kind == ueCall: childNames.add c.callName
    check "Label" in childNames
    check "CountBadge" in childNames

  test "setPropText edits one label, other tops byte-exact":
    let src = readFile("apps/gallery/src/gallery/views.nim")
    var (doc, _) = parseDoc(src, "views.nim")
    classifyDoc(doc)
    var idx = -1
    for i, t in doc.tops:
      if t.widgetName == "HeaderClock": idx = i
    var w = widgetView(doc, idx, known)
    let labels = findCalls(w, "Label")
    check labels.len == 1
    # mutate a copy of the label elem inside the view tree
    proc setFirstLabel(w: var UiWidget): bool =
      for e in w.body.mitems:
        if e.kind == ueCall and e.callName == "island":
          for c in e.children.mitems:
            if c.kind == ueCall and c.callName == "Label":
              let (ok, _) = setPropText(c, "size", "99")
              return ok
      false
    check setFirstLabel(w)
    commitWidget(doc, w)
    let rendered = renderDoc(doc)
    check "size = 99" in rendered
    # untouched neighbor top keeps its exact source slice
    var badgeText = ""
    for t in doc.tops:
      if t.widgetName == "CountBadge": badgeText = t.srcText
    check badgeText.len > 0
    check badgeText in rendered

  test "event body edit + bad snippet rejected":
    let src = """
widget Actions(g: var Gallery) -> WidgetNode {.Region.}:
  Button(widgetId("a/save"), "Save"):
    event Pressed:
      g.note("saved")
"""
    var (doc, errors) = parseDoc(src, "actions.nim")
    check errors.len == 0
    classifyDoc(doc)
    var w = widgetView(doc, 0, known)
    let buttons = findCalls(w, "Button")
    check buttons.len == 1
    check callEvents(buttons[0]).len == 1
    check callEvents(buttons[0])[0].name == "Pressed"
    var edited = buttons[0]
    let (ok, _) = setEventBody(edited, "Pressed", "echo 424242")
    check ok
    let (badOk, badErr) = setEventBody(edited, "Pressed", "proc broken(:")
    check not badOk
    check badErr.len > 0
    check "424242" in nifToNim(edited.nif)
    check "g.note" notin nifToNim(edited.nif)

  test "edited widget top renders colon head, not do, and reparses clean":
    ## regression: rendering a dirty top alone (or a body the parser
    ## attached inside the arrow infix) used to emit a do: head,
    ## which the widget macro rejects - generated projects stopped
    ## compiling after any uisnap edit, canvas kept the old build
    let src = """
widget BaseContainer(id: WidgetId,
                     children: openArray[WidgetNode]) -> WidgetNode {.category = "project", Container, Region.}:
  currentUi().gui.build:
    column(children, gap = 8'px, padding = 20'px)

widget RootView(appState: var AppState) -> WidgetNode {.category = "project", Region.}:
  BaseContainer(widgetId("uisnap/0-base")):
    Label("New project - drag widgets onto me", size = 18, height = 28)
"""
    var (doc, errors) = parseDoc(src, "views.nim")
    check errors.len == 0
    classifyDoc(doc)
    var rootIdx = -1
    for i, t in doc.tops:
      if t.widgetName == "RootView": rootIdx = i
    check rootIdx >= 0
    var w = widgetView(doc, rootIdx, known)
    check w.body[0].callName == "BaseContainer"
    w.body[0].children.add makeWidgetCall("Button",
      treeNode("call", identNode("widgetId"), strLitNode("uisnap/1-button")))
    commitWidget(doc, w)
    let rendered = renderDoc(doc)
    check "Button" in rendered
    check "} do:" notin rendered
    check "Region.}:" in rendered
    let (doc2, errors2) = parseDoc(rendered, "views2.nim")
    check errors2.len == 0
    var doc2m = doc2
    classifyDoc(doc2m)
    check renderDoc(doc2m) == rendered

  test "sample widget category + params":
    let src = """
widget Counter(g: var Gallery, step = 2) -> WidgetNode {.category = "input", Region.}:
  watches g.count
  Badge($g.count.value)
"""
    var (doc, errors) = parseDoc(src, "s.nim")
    check errors.len == 0
    classifyDoc(doc)
    check doc.tops[0].isWidget
    check doc.tops[0].category == "input"
    let w = widgetView(doc, 0, known)
    check w.params.len == 2
    check w.params[0].name == "g"
    check w.params[1].name == "step"
    check w.params[1].hasDefault
    check w.body[0].kind == ueRaw ## watches stmt stays raw
    check w.body[1].kind == ueCall and w.body[1].callName == "Badge"