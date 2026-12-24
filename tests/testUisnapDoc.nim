import std/[unittest, strutils]
import ellipse/uisnap/uisnap

proc findCalls(e: UiElem; name: string): seq[UiElem] =
  case e:
  of Call(callName, children, _):
    if callName == name:
      result.add e
    for c in children:
      result.add findCalls(c, name)
  else:
    discard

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

  test "source buffers preserve same-line statements, CRLF and blank files":
    for source in ["let a = 1; let b = 2\r\n\r\n", " \n\n", ""]:
      let (doc, errors) = parseDoc(source)
      check errors.len == 0
      check renderDoc(doc) == source

  test "editing a widget keeps the following model section intact":
    let source = """
widget RootView() -> WidgetNode:
  Label("before")

type
  Todo* = object
    title*: string
"""
    var (doc, errors) = parseDoc(source)
    require errors.len == 0
    classifyDoc(doc)
    var root = widgetView(doc, 0, known)
    check setPropText(root.body[0], "label", "\"after\"").ok
    commitWidget(doc, root)
    let output = renderDoc(doc)
    check "type\n  Todo* = object\n    title*: string\n" in output
    check parseDoc(output).errors.len == 0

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
    check w.body[0].isCall
    check w.body[0].callNameOf == "row"
    var childNames: seq[string]
    case w.body[0]:
    of Call(_, children, _):
      for c in children:
        if c.isCall: childNames.add c.callNameOf
    else:
      discard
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
        case e:
        of Call(cn, children, _):
          if cn == "island":
            for c in children.mitems:
              if c.isCall and c.callNameOf == "Label":
                let (ok, _) = setPropText(c, "size", "99")
                return ok
        else:
          discard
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
    check w.body[0].callNameOf == "BaseContainer"
    case w.body[0]:
    of Call(_, children, _):
      children.add makeWidgetCall("Button",
        treeNode("call", identNode("widgetId"), strLitNode("uisnap/1-button")))
    else:
      discard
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
    check not w.body[0].isCall ## watches stmt stays raw
    check w.body[1].isCall and w.body[1].callNameOf == "Badge"
suite "uisnap Row/Column block generation":
  test "bracket rows and columns render as blocks when edited":
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Row([Label("hi"), Button(widgetId("a/b"), "Go")], gap = 4'px), Label("tail")], gap = 8'px)
"""
    var (doc, errors) = parseDoc(src, "views.nim")
    check errors.len == 0
    classifyDoc(doc)
    var w = widgetView(doc, 0, @["Label", "Button", "Row", "Column"])
    let (ok, _) = setPropText(w.body[0], "gap", "12'px")
    check ok
    commitWidget(doc, w)
    let rendered = renderDoc(doc)
    check "Column(gap = 12'px):" in rendered
    check "Row(gap = 4'px):" in rendered
    check "Column([" notin rendered
    check "Row([" notin rendered
    check rendered.find("Label(\"hi\")") < rendered.find("Button(")
    check rendered.find("Button(") < rendered.find("Label(\"tail\")")
    let (_, errors2) = parseDoc(rendered, "views2.nim")
    check errors2.len == 0

  test "block rows stay blocks when edited":
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column(gap = 8'px):
    Row(gap = 4'px):
      Label("hi")
"""
    var (doc, errors) = parseDoc(src, "views.nim")
    check errors.len == 0
    classifyDoc(doc)
    var w = widgetView(doc, 0, @["Label", "Row", "Column"])
    var edited = false
    case w.body[0]:
    of Call(_, children, _):
      let (ok, _) = setPropText(children[0], "gap", "9'px")
      edited = ok
    else:
      discard
    check edited
    commitWidget(doc, w)
    let rendered = renderDoc(doc)
    check "Row(gap = 9'px):" in rendered
    let (_, errors2) = parseDoc(rendered, "views2.nim")
    check errors2.len == 0

  test "deleting the last Row child leaves a plain call":
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Row([Label("only")])])
"""
    var (doc, errors) = parseDoc(src, "views.nim")
    check errors.len == 0
    classifyDoc(doc)
    var w = widgetView(doc, 0, @["Label", "Row", "Column"])
    case w.body[0]:
    of Call(_, children, _):
      case children[0]:
      of Call(_, inner, _):
        inner.delete(0)
      else:
        discard
    else:
      discard
    commitWidget(doc, w)
    let rendered = renderDoc(doc)
    check "Row()" in rendered
    check "Row:" notin rendered
    let (_, errors2) = parseDoc(rendered, "views2.nim")
    check errors2.len == 0

suite "uisnap widget form view":
  test "features may sit on the head or the return type":
    let src = """
widget Solo() -> WidgetNode {.Container, Region.}:
  Column:
    Label("x")
"""
    var (doc, errors) = parseDoc(src, "s.nim")
    check errors.len == 0
    classifyDoc(doc)
    let w = widgetFormView(doc, 0, @["Label", "Column"])
    check w.features == @["Container", "Region"]
    check w.returnType == "WidgetNode"

  test "params, emits, handlers, body, above and below extract":
    let src = """
import ellipse/ui/widgets

const HelperPad = 4

widget Counter(count: var int, label = "Count", render: proc(): void) -> WidgetNode {.category = "input", Focusable, Region.}:
  emits Changed
  emits Toggled(id: WidgetId, on: bool)
  event Changed:
    echo count
  watches count
  Column(gap = 4'px):
    Label(label)

proc belowHelper(): int = 1
"""
    var (doc, errors) = parseDoc(src, "s.nim")
    check errors.len == 0
    classifyDoc(doc)
    var counterIdx = -1
    for i, t in doc.tops:
      if t.widgetName == "Counter": counterIdx = i
    check counterIdx >= 0
    let w = widgetFormView(doc, counterIdx, @["Label", "Column"])
    check w.name == "Counter"
    check w.category == "input"
    check w.features == @["Focusable", "Region"]
    check w.params.len == 3
    check w.params[0].name == "count"
    check w.params[0].typeText == "var int"
    check w.params[1].hasDefault
    check w.params[1].defaultText == "\"Count\""
    check "proc" in w.params[2].typeText
    check w.emits.len == 2
    check w.emits[0].name == "Changed"
    check w.emits[0].fieldsText == ""
    check w.emits[1].name == "Toggled"
    check w.emits[1].fieldsText == "id: WidgetId, on: bool"
    check w.handlers.len == 1
    check w.handlers[0].name == "Changed"
    check "echo count" in w.handlers[0].bodyText
    check "watches count" in w.bodyText
    check "emits" notin w.bodyText
    check "HelperPad" in w.aboveText
    check "belowHelper" in w.belowText

