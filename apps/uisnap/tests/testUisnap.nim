import std/[unittest, os, strutils, tempfiles]
import ellipse/ui/widgets
import ellipse/streaming/protocol
import ellipse/uisnap/uisnap
import uisnap/model/[types, editor, editing, selection, inspector, properties, catalog, widgetDef, lookup]
import uisnap/model/[types, editor, editing, selection, inspector, properties, catalog, widgetForm]
import uisnap/model/[types, editor, editing, selection, inspector, properties, catalog, widgetDef, previewHarness]
import uisnap/views/[lengthField, widgetTree, inspectorPane]
import uisnap/model/project
import uisnap/controller/[uiState, runtime, projectSession]

const Sample = """
widget Actions(g: int) -> WidgetNode {.Region.}:
  Button(widgetId("a/save"), "Save", width = 120):
    event Pressed:
      discard
"""

suite "uisnap editor glue":
  test "open, select, apply prop and event via cells":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    check m.errors.len == 0
    check m.selectedTop.value == 0
    check m.flatCalls.len >= 1
    check m.flatCalls[0].name == "Button"
    st.propName := "width"
    st.propValue := "222"
    applyProp(m, st)
    check "222" in renderDoc(m.doc)
    st.eventBody := "echo 777"
    applyEvent(m, st)
    check "777" in renderDoc(m.doc)
    check "discard" notin renderDoc(m.doc)

  test "labels get shared map ids; preview render injects them":
    var m = initEditorModel()
    var st = initEditorUiState()
    let src = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Label("hi"), Button(widgetId("p/b"), "Go")], gap = 8'px)
"""
    openSource(m, st, src, "Sample.nim")
    check m.errors.len == 0
    ## every call is mapped under the shared elemMapId scheme:
    ## the label by path, the button by its explicit id
    var labelId, buttonId: string
    for e in canvasMapEntries(m):
      if e.path == @[0, 0]: labelId = e.widgetId
      if e.path == @[0, 1]: buttonId = e.widgetId
    check labelId == "uisnap-opt/0/0/label"
    check buttonId == "p/b"
    ## saved doc untouched: no injected ids in the real render
    check "uisnap-opt/" notin renderDoc(m.doc)
    ## preview render: label carries the shared map id, button keeps its own
    let preview = renderDocPreview(m.doc, "RootView", m.knownWidgets)
    check "widgetId(\"uisnap-opt/0/0/label\")" in preview
    check "widgetId(\"p/b\")" in preview

  test "bad prop snippet rejected, doc unchanged":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    let before = renderDoc(m.doc)
    st.propName := "width"
    st.propValue := "proc broken(:"
    applyProp(m, st)
    check renderDoc(m.doc) == before
    check "rejected" in m.status

  test "text props preserve literal text and replace positional arguments":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    require st.propRows[0].name == "label"
    check st.propRows[0].value.value == "Save"
    for label in ["Tits", "Say \"hi\" at C:\\test", "", "two\nlines"]:
      applyPropNamed(m, st, "label", label)
      check st.propRows[0].value.value == label
      let source = renderDoc(m.doc)
      check "label =" notin source
      check "width = 120" in source
      openSource(m, st, source, "Sample.nim")
      check m.errors.len == 0
      check st.propRows[0].value.value == label

  test "insert + save roundtrip":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    insertChild(m, st, "Label")
    check "Label" in renderDoc(m.doc)
    let path = "/tmp/opencode/uisnap-test-out.nim"
    m.path := path
    saveCurrent(m)
    check fileExists(path)
    let (doc2, errors) = parseDoc(readFile(path), path)
    check errors.len == 0
    check doc2.tops.len == m.doc.tops.len
    removeFile(path)

  test "emptied block Row and column render as empty brackets":
    for (src, want) in [
        ("widget RootView() -> WidgetNode {.Region.}:\n  Row:\n    Label(\"hi\")\n",
         "Row([])"),
        ("widget RootView() -> WidgetNode {.Region.}:\n  column:\n    Label(\"hi\")\n",
         "column([])")]:
      var m = initEditorModel()
      var st = initEditorUiState()
      openSource(m, st, src, "s.nim")
      require m.errors.len == 0
      selectPath(m, st, @[0, 0])
      deleteSelected(m, st)
      let text = renderDoc(m.doc)
      check want in text
      let (_, errors) = nimToNif(text, "s.nim")
      check errors.len == 0

  test "pool-backed switch bool edits via init helper, injected when missing":
    var m = initEditorModel()
    var st = initEditorUiState()
    ## old template: pools present, uisnapVarBoolInit not yet defined
    let src = viewsSource.replace(boolInitHelperSource, "")
    check "uisnapVarBoolInit" notin src
    openSource(m, st, src, "views.nim")
    require m.errors.len == 0
    insertChild(m, st, "Switch")
    var onRowFound = false
    for row in st.propRows:
      if row.name == "on":
        onRowFound = true
        check row.kind == PropKind.Bool
        check row.poolBool
        check not row.onVal.value
    require onRowFound
    applyPropNamed(m, st, "on", "true")
    var text = renderDoc(m.doc)
    check "uisnapVarBoolInit(0, true)" in text
    check "proc uisnapVarBoolInit" in text
    check "on = true" notin text
    for row in st.propRows:
      if row.name == "on":
        check row.onVal.value
    applyPropNamed(m, st, "on", "false")
    text = renderDoc(m.doc)
    check "uisnapVarBoolInit(0, false)" in text
    let (_, errors) = nimToNif(text, "views.nim")
    check errors.len == 0

const RootSample = """
widget RootView() -> WidgetNode {.Region.}:
  column(id = widgetId("uisnap/0-column"), gap = 8'px):
    Label("hi")
"""

suite "uisnap selected-parent editing":
  test "drop appends child to selected container, not absolute":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, RootSample, "views.nim")
    check m.errors.len == 0
    selectPath(m, st, @[0]) ## the base column
    insertChild(m, st, "Button")
    var found = false
    for fc in m.flatCalls:
      if fc.name == "Button" and fc.path == @[0, 1]:
        found = true
    check found
    check "id = widgetId(\"uisnap/" in renderDoc(m.doc)

  test "insert into leaf goes to its parent container":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, RootSample, "views.nim")
    selectPath(m, st, @[0, 0]) ## the Label leaf
    insertChild(m, st, "Badge")
    var found = false
    for fc in m.flatCalls:
      if fc.name == "Badge" and fc.path.len == 2 and fc.path[0] == 0:
        found = true
    check found

  test "base container cannot be deleted; move and delete work":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, RootSample, "views.nim")
    let before = renderDoc(m.doc)
    selectPath(m, st, @[0])
    deleteSelected(m, st)
    check "cannot be deleted" in m.status
    check renderDoc(m.doc) == before
    insertChild(m, st, "Button")
    insertChild(m, st, "Button") ## selection now first Button at [0,1]
    selectPath(m, st, @[0, 1])
    moveSelected(m, st, 1)
    check m.selectedPath.value == @[0, 2]
    deleteSelected(m, st)
    check m.flatCalls.len == 3 ## column, Label, remaining Button

  test "project definition editable, stdlib definition read-only":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, RootSample, "views.nim")
    check "RootView" in m.projectWidgets
    st.defName = "RootView"
    loadCallFields(m, st)
    check st.defEditable
    check "RootView" in st.defSource.value
    selectPath(m, st, @[0]) ## column call (stdlib layout, not project def)
    check not st.defEditable

suite "uisnap edited-top rendering":
  test "insert into generated BaseContainer renders compilable head":
    ## regression: dirty tops rendered alone emitted a do: head;
    ## the generated project then failed to compile and the canvas
    ## kept showing the placeholder build after drag-insert
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, viewsSource, "views.nim")
    check m.errors.len == 0
    selectPath(m, st, @[0])
    insertChild(m, st, "Button")
    let rendered = renderDoc(m.doc)
    check "Button" in rendered
    check "} do:" notin rendered
    let (doc2, errors2) = parseDoc(rendered, "views2.nim")
    check errors2.len == 0

suite "uisnap project generator":
  test "forge writes compilable-shaped project, detect finds it":
    let parent = "/tmp/opencode/uisnap-gen"
    createDir(parent)
    let (ok, error, root) = forgeUisnapProject("genapp", parent)
    check ok
    check error.len == 0
    check fileExists(root / "ellipse.nif")
    check fileExists(root / "src/genapp.nim")
    check fileExists(root / "src/genapp/state.nim")
    check fileExists(root / "src/genapp/views.nim")
    check fileExists(root / "config.nims")
    let (docOk, record, detectErr) = detectProject(root)
    check docOk
    check detectErr.len == 0
    check record.entry == "src/genapp.nim"
    let (doc0, errors) = parseDoc(readFile(root / "src/genapp/views.nim"), "views.nim")
    check errors.len == 0
    var doc = doc0
    classifyDoc(doc)
    check "RootView" in definedWidgetNames(doc)
    var rootIdx = -1
    for i, t in doc.tops:
      if t.isWidget and t.widgetName == "RootView":
        rootIdx = i
        break
    check rootIdx >= 0
    let wv = widgetView(doc, rootIdx, @[])
    check wv.body.len == 1 and wv.body[0].callNameOf == "BaseContainer"
    var m = initEditorModel()
    var st = initEditorUiState()
    var rt = HotloadRuntime()
    check openProject(m, st, rt, root)
    check m.projectName == "genapp"
    check m.selectedPath.value == @[0]
    check "RootView" in m.projectWidgets
    ## project-mode edits autosave (no explicit Save needed) and
    ## the file on disk gains the inserted widget immediately
    insertChild(m, st, "Button")
    check "Button" in readFile(root / "src/genapp/views.nim")
    check not m.dirty
    if rt.supervisor != nil:
      rt.supervisor.stop()
    removeDir(parent)

suite "stream editor protocol":
  test "editor cmd and state roundtrip":
    let cmd = SetMap(map: @[
      EditorMapEntry(path: @[0, 1], widgetId: "uisnap/3-button",
        name: "Button", isContainer: true)])
    let decoded = decodeEditorCmd(encodeEditorCmd(cmd))
    case decoded:
    of SetMap(map):
      check map.len == 1
      check map[0].path == @[0, 1]
      check map[0].widgetId == "uisnap/3-button"
      check map[0].name == "Button"
      check map[0].isContainer
    else:
      check false
    let st = EditorStateMsg(hasSelection: true, path: @[0],
      message: "selected")
    let decodedState = decodeEditorState(encodeEditorState(st))
    check decodedState.hasSelection
    check decodedState.path == @[0]
    check decodedState.message == "selected"

suite "uisnap length text":
  test "every ui length unit parses and formats":
    check parseLengthText("120").unit == 0
    check parseLengthText("120").amountText == "120"
    check parseLengthText("12 pt").unit == 1
    check parseLengthText("12pt").amountText == "12"
    check parseLengthText("0.5 vw").unit == 2
    check parseLengthText("0.5 vh").unit == 3
    check parseLengthText("0.5 cw").unit == 4
    check parseLengthText("0.5 ch").unit == 5
    let auto = parseLengthText("auto")
    check auto.ok and auto.unit == LengthUnitAuto
    let frac = parseLengthText("1/2 vh")
    check frac.ok and frac.isFrac and frac.num == 1 and frac.den == 2
    check frac.amountText == "1/2"
    check abs(frac.value - 0.5) < 1e-9
    check formatLengthText("12", 0) == "12"
    check formatLengthText("12", 1) == "12 pt"
    check formatLengthText("1/2", 3) == "1/2 vh"
    check formatLengthText("99", LengthUnitAuto) == "auto"
    check fractionHint(1, 3) == "0.333"
    check fractionHint(1, 2) == "0.5"
    check fractionHint(1, 1) == "1"

  test "incorrect length inputs never parse":
    for bad in ["-5", "abc", "1/0", "1.5/2", "12 zz", "", "inf", "nan",
                "1e", "12 px px", "/2", "1/", "1.2.3", "px", "12ptx",
                "1e9999", "--5"]:
      check not parseLengthText(bad).ok
    check propertyValue(PropKind.Length, "garbage").tag == "empty"
    check propertyValue(PropKind.Length, "-5").tag == "empty"

  test "amount prefixes the field may keep while typing":
    for good in ["", "1", "1.", ".5", ".", "1/", "1/2", "1e", "1e-", "1e3", "+5"]:
      check isLengthAmountPrefix(good)
    for bad in ["-1", "a", "1a", "1.2.3", "/2", "1//2", "1/2/3", "1.5/2", ".e3"]:
      check not isLengthAmountPrefix(bad)

  test "property values render in the matching source form":
    check nifToNim(propertyValue(PropKind.Length, "120")) == "px(120.0)"
    check nifToNim(propertyValue(PropKind.Length, "12 pt")) == "pt(12.0)"
    check nifToNim(propertyValue(PropKind.Length, "0.5 vw")) ==
      "viewportFraction(0.5)"
    check nifToNim(propertyValue(PropKind.Length, "1/2 vw")) == "fraction(1, 2)"
    check nifToNim(propertyValue(PropKind.Length, "1/3 vh")) == "fraction(1, 3)"
    check nifToNim(propertyValue(PropKind.Length, "3/4 cw")) ==
      "containerFraction(0.75)"
    check nifToNim(propertyValue(PropKind.Length, "auto")) == "autoLength()"
    check nifToNim(propertyValue(PropKind.Length, "1/2")) == "px(0.5)"

  test "source length forms load as editable field text":
    var m = initEditorModel()
    var st = initEditorUiState()
    let src = """
widget Actions(g: int) -> WidgetNode {.Region.}:
  Button(widgetId("a/save"), "Save", width = fraction(1, 3),
    height = autoLength())
"""
    openSource(m, st, src, "Sample.nim")
    check m.errors.len == 0
    for row in st.propRows:
      if row.name == "width":
        check row.kind == PropKind.Length
        check row.value.value == "1/3 vw"
      elif row.name == "height":
        check row.kind == PropKind.Length
        check row.value.value == "auto"
    ## suffix literals parse as dot(amount, 'unit) in NIF
    var m2 = initEditorModel()
    var st2 = initEditorUiState()
    let src2 = """
widget Actions(g: int) -> WidgetNode {.Region.}:
  Button(widgetId("a/save"), "Save", width = 12'pt, height = 0.5'vh)
"""
    openSource(m2, st2, src2, "sample2.nim")
    check m2.errors.len == 0
    for row in st2.propRows:
      if row.name == "width":
        check row.value.value == "12 pt"
      elif row.name == "height":
        check row.value.value == "0.5 vh"
    ## an explicit Length(...) object constr names its unit enum
    var m3 = initEditorModel()
    var st3 = initEditorUiState()
    let src3 = """
widget Actions(g: int) -> WidgetNode {.Region.}:
  Button(widgetId("a/save"), "Save", width = Length(unit: FontPoints, amount: 2.0))
"""
    openSource(m3, st3, src3, "sample3.nim")
    check m3.errors.len == 0
    for row in st3.propRows:
      if row.name == "width":
        check row.value.value == "2.0 pt"

  test "widget tree stays out of the widget finder":
    for name in ["WidgetTree", "TreePaneBody", "PropsForm"]:
      let (found, entry) = findWidget(name)
      check found
      check isEditorWidget(entry)

  test "widget tree path keys and items":
    check treePathKey(@[0, 2, 1]) == "0/2/1"
    check treePathKey(@[3]) == "3"
    check parseTreePathKey("0/2/1") == @[0, 2, 1]
    check parseTreePathKey("").len == 0
    check parseTreePathKey("a/b").len == 0
    check parseTreePathKey("1//2").len == 0
    let items = treeItems(@[Call(callName: "Column",
      children: @[Call(callName: "Row",
        children: @[Call(callName: "Label")])])], @[])
    check items.len == 1
    check items[0].id == "0"
    check items[0].label == "Column"
    check items[0].children.len == 1
    check items[0].children[0].id == "0/0"
    check items[0].children[0].children[0].id == "0/0/0"
    check items[0].children[0].children[0].label == "Label"

  test "length field stays out of the widget finder":
    let (found, entry) = findWidget("LengthField")
    check found
    check isEditorWidget(entry)

  test "unit menu picks keep or set the amount":
    check applyLengthPick("px", "120") == "120"
    check applyLengthPick("pt", "120") == "120 pt"
    check applyLengthPick("auto", "120") == "auto"
    check applyLengthPick("px", "") == "0"
    check applyLengthPick("1/2 cw", "120") == "1/2 cw"
    check applyLengthPick("3/4 vh", "") == "3/4 vh"
    check applyLengthPick("More", "120") == ""

suite "uisnap enum and padding props":
  const RowSample = """
widget RootView() -> WidgetNode {.Region.}:
  Row([Label("hi")], padding = Insets(left: 10'px, top: 4'pt),
    justify = SpaceBetween, align = AlignEnd, overflowX = OverflowMode.Clip)
"""
  test "container props load with their editor kinds":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, RowSample, "Sample.nim")
    check m.errors.len == 0
    selectPath(m, st, @[0])
    for row in st.propRows:
      case row.name
      of "padding":
        check row.kind == PropKind.Padding
        check row.value.value == "4 pt, 0, 0, 10"
      of "justify":
        check row.kind == PropKind.Justify
        check row.value.value == "SpaceBetween"
      of "align":
        check row.kind == PropKind.Align
        check row.value.value == "AlignEnd"
      of "overflow":
        check row.kind == PropKind.Overflow
        check row.value.value == "Visible"
      of "overflowX":
        check row.kind == PropKind.Overflow
        check row.value.value == "Clip"
      of "overflowY":
        check row.value.value == "Inherit"
      else: discard

  test "padding source forms load as four sides":
    for (src, expected) in [
        ("padding = (8'px, 4'pt)", "8, 4 pt, 8, 4 pt"),
        ("padding = 8'px", "8, 8, 8, 8")]:
      var m = initEditorModel()
      var st = initEditorUiState()
      openSource(m, st, "widget RootView() -> WidgetNode {.Region.}:\n" &
        "  Row([Label(\"hi\")], " & src & ")\n", "Sample.nim")
      check m.errors.len == 0
      selectPath(m, st, @[0])
      var found = false
      for row in st.propRows:
        if row.name == "padding":
          found = true
          check row.kind == PropKind.Padding
          check row.value.value == expected
      check found
    ## omitted padding shows the Insets() default as four zeros
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, "widget RootView() -> WidgetNode {.Region.}:\n" &
      "  Row([Label(\"hi\")])\n", "Sample.nim")
    selectPath(m, st, @[0])
    for row in st.propRows:
      if row.name == "padding":
        check row.value.value == "0, 0, 0, 0"

  test "enum and padding values validate strictly":
    check nifToNim(propertyValue(PropKind.Justify, "JustifyCenter")) ==
      "JustifyCenter"
    check propertyValue(PropKind.Justify, "Center").tag == "empty"
    check propertyValue(PropKind.Align, "AlignBogus").tag == "empty"
    check propertyValue(PropKind.Overflow, "Auto").atom == "Auto"
    check propertyValue(PropKind.Overflow, "auto").tag == "empty"
    check nifToNim(propertyValue(PropKind.Padding, "8, 8, 8, 8")) == "px(8.0)"
    check nifToNim(propertyValue(PropKind.Padding, "4 pt, 0, 0, 10")) ==
      "Insets(top: pt(4.0), right: px(0.0), bottom: px(0.0), left: px(10.0))"
    check propertyValue(PropKind.Padding, "8, 8, 8").tag == "empty"
    check propertyValue(PropKind.Padding, "8, x, 8, 8").tag == "empty"
    check propertyValue(PropKind.Padding, "").tag == "empty"
    let parsed = parsePaddingText("1/2 vw, 0, 3, 4 pt")
    check parsed.ok and parsed.sides[0] == "1/2 vw" and
      parsed.sides[3] == "4 pt"
    check formatPaddingText(parsed.sides) == "1/2 vw, 0, 3, 4 pt"

  test "applying enum and padding edits rewrites the call":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, RowSample, "Sample.nim")
    selectPath(m, st, @[0])
    applyPropNamed(m, st, "justify", "JustifyCenter")
    check "JustifyCenter" in renderDoc(m.doc)
    applyPropNamed(m, st, "overflowX", "Auto")
    check "overflowX = OverflowMode.Auto" in renderDoc(m.doc)
    applyPropNamed(m, st, "padding", "20, 20, 20, 20")
    check "px(20.0)" in renderDoc(m.doc)
    check "Insets(left:" notin renderDoc(m.doc)
    let before = renderDoc(m.doc)
    applyPropNamed(m, st, "justify", "JustifyBogus")
    check renderDoc(m.doc) == before
    check "rejected" in m.status

  test "glyph props load and validate as icon idents":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, """
widget RootView() -> WidgetNode {.Region.}:
  Row([IconButton(widgetId("a/i"), IconStar)])
""", "Sample.nim")
    check m.errors.len == 0
    selectPath(m, st, @[0, 0])
    var found = false
    for row in st.propRows:
      if row.name == "glyph":
        found = true
        check row.kind == PropKind.Glyph
        check row.value.value == "IconStar"
    check found
    check glyphIdentFor("circle-help") == "IconCircleHelp"
    check glyphKebabFor("IconCircleHelp") == "circle-help"
    check glyphKebabFor("iconBogus") == ""
    check propertyValue(PropKind.Glyph, "IconSave").atom == "IconSave"
    check propertyValue(PropKind.Glyph, "save").atom == "IconSave"
    check propertyValue(PropKind.Glyph, "bogus").tag == "empty"
    check propertyValue(PropKind.Glyph, "iconBogus").tag == "empty"
    applyPropNamed(m, st, "glyph", "folder-open")
    check "IconFolderOpen" in renderDoc(m.doc)
    check "IconStar" notin renderDoc(m.doc)
    let before = renderDoc(m.doc)
    applyPropNamed(m, st, "glyph", "bogus-name")
    check renderDoc(m.doc) == before
    check "rejected" in m.status
suite "uisnap tree edits":
  const NestedSample = """
widget RootView() -> WidgetNode {.Region.}:
  Column([Row([Label("hi"), Button(widgetId("a/b"), "Go", width = 120)]),
    Label("tail")], gap = 8'px)
"""
  proc pathsOf(m: EditorModel; name: string): seq[seq[int]] =
    for fc in m.flatCalls:
      if fc.name == name:
        result.add fc.path
  test "moveChildTo reorders siblings and selection follows":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, NestedSample, "Sample.nim")
    selectPath(m, st, @[0, 0, 1])
    moveChildTo(m, st, @[0], 0, 1)
    check pathsOf(m, "Label") == @[@[0, 0], @[0, 1, 0]]
    check pathsOf(m, "Row") == @[@[0, 1]]
    check pathsOf(m, "Button") == @[@[0, 1, 1]]
    check m.selectedPath.value == @[0, 1, 1]
    let doc = renderDoc(m.doc)
    check doc.find("Label(\"tail\")") < doc.find("Row:")
    check "moved" in m.status
  test "moving a container into its own subtree or into a leaf is ignored":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, """
widget RootView() -> WidgetNode {.Region.}:
  Column([Row([Column([Label("nested")])]), Label("leaf")])
""", "Sample.nim")
    let before = renderDoc(m.doc)
    moveOntoTreeRow(m, st, @[0, 0], @[0, 0, 0])
    moveOntoTreeRow(m, st, @[0, 0], @[0, 1])
    check renderDoc(m.doc) == before

  test "insertOntoTreeRow adopts into containers, siblings after leaves":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, NestedSample, "Sample.nim")
    selectPath(m, st, @[0])
    insertOntoTreeRow(m, st, "Badge", @[0, 0])
    check pathsOf(m, "Badge") == @[@[0, 0, 2]]
    check m.selectedPath.value == @[0, 0, 2]
    insertOntoTreeRow(m, st, "Badge", @[0, 1])
    check pathsOf(m, "Badge") == @[@[0, 0, 2], @[0, 2]]
    check m.selectedPath.value == @[0, 2]

suite "uisnap length text":
  test "applying a fraction or auto length rewrites the call":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    check m.errors.len == 0
    applyPropNamed(m, st, "width", "1/2 vw")
    check "fraction(1, 2)" in renderDoc(m.doc)
    applyPropNamed(m, st, "width", "auto")
    check "autoLength()" in renderDoc(m.doc)
    let before = renderDoc(m.doc)
    applyPropNamed(m, st, "width", "garbage!!")
    check renderDoc(m.doc) == before
    check "rejected" in m.status
suite "uisnap widget definition code-form":
  const DefSample = """
widget Toggle(label = "On", checked: var bool) -> WidgetNode {.category = "input", Region.}:
  emits Toggled(on: bool)
  box(WidgetId()):
    textPaint("x", 16, theme.text)
"""

  test "decompose and fragment edits rewrite the definition":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, DefSample, "Sample.nim")
    require m.errors.len == 0
    st.defName = "Toggle"
    loadCallFields(m, st)
    check st.defEditable
    require st.defParamRows.len == 2
    check st.defParamRows[0].kind == "default"
    check st.defParamRows[1].kind == "typed"
    applyInspectorEdits(m, st, [((DefParamName, "label"), "title")])
    check "title = \"On\"" in renderDoc(m.doc)
    applyInspectorEdits(m, st, [((DefParamDefault, "title"), "\"Off\"")])
    check "title = \"Off\"" in renderDoc(m.doc)
    applyInspectorEdits(m, st, [((DefParamType, "checked"), "var string")])
    check "checked: var string" in renderDoc(m.doc)
    applyInspectorEdits(m, st, [((DefReturn, ""), "bool")])
    check "bool {" in renderDoc(m.doc)
    applyInspectorEdits(m, st, [((DefCategory, ""), "controls")])
    check "category = \"controls\"" in renderDoc(m.doc)
    applyInspectorEdits(m, st,
      [((DefEmits, "0"), "emits Toggled(on: bool, by: string)")])
    check "emits Toggled(on: bool, by: string)" in renderDoc(m.doc)
    ## immediate candidate ops (buttons)
    let (foundTop, top0) = defTopNif(m, st.defName)
    require foundTop
    var cand = top0
    check addDefParam(cand, "width", "float32") == ""
    check applyDefCandidate(m, st, cand) == ""
    check "width: float32" in renderDoc(m.doc)
    let (foundTop2, top1) = defTopNif(m, st.defName)
    require foundTop2
    var cand2 = top1
    check insertDefHandler(cand2, 1, "Pressed", "echo 1") == ""
    check applyDefCandidate(m, st, cand2) == ""
    check "handleEvents" in renderDoc(m.doc)
    check "event Pressed" in renderDoc(m.doc)
    applyInspectorEdits(m, st, [((DefHandlerBody, "Pressed"), "discard")])
    check "echo 1" notin renderDoc(m.doc)
    ## feature rebuild preserves nothing stale
    let (foundTop3, top2) = defTopNif(m, st.defName)
    require foundTop3
    var cand3 = top2
    check setDefFeatures(cand3, @["Focusable", "Interactive"], "demo") == ""
    check applyDefCandidate(m, st, cand3) == ""
    let text = renderDoc(m.doc)
    check "Focusable" in text
    check "Interactive" in text
    check "category = \"demo\"" in text
    check "Region" notin text.splitLines[0]

  test "bad fragment rejected, definition unchanged":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, DefSample, "Sample.nim")
    require m.errors.len == 0
    st.defName = "Toggle"
    loadCallFields(m, st)
    let before = renderDoc(m.doc)
    applyInspectorEdits(m, st, [((DefParamType, "checked"), "var :")])
    check renderDoc(m.doc) == before
    check "invalid type" in m.status

  test "grouped params are unrecognized (raw fallback)":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, "widget G(a, b: int):\n  discard\n", "s.nim")
    require m.errors.len == 0
    let (foundTop, top0) = defTopNif(m, "G")
    require foundTop
    let v = widgetDefView(top0)
    check not v.ok
    check "grouped" in v.reason
suite "uisnap create widget":
  test "createWidgetDef appends skeleton and opens it in source tab":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    require m.errors.len == 0
    let topsBefore = m.doc.tops.len
    check createWidgetDef(m, st, "FancyCard") == ""
    check m.doc.tops.len == topsBefore + 1
    check "widget FancyCard" in renderDoc(m.doc)
    check m.doc.tops[^1].isWidget
    check m.doc.tops[^1].widgetName == "FancyCard"
    check "FancyCard" in m.projectWidgets
    check st.inspTab.value == 3
    check st.defEditable
    check st.defName == "FancyCard"
    check m.previewWidget.value == "FancyCard"
    require st.defParamRows.len == 1
    check st.defParamRows[0].name == "title"

  test "duplicate and invalid names rejected without touching doc":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    require createWidgetDef(m, st, "FancyCard") == ""
    let before = renderDoc(m.doc)
    check "already exists" in createWidgetDef(m, st, "FancyCard")
    check createWidgetDef(m, st, "bad name!").len > 0
    check createWidgetDef(m, st, "").len > 0
    check renderDoc(m.doc) == before

suite "uisnap Row/Column insert generation":
  test "inserted Row generates block form and adopts children":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, RootSample, "views.nim")
    check m.errors.len == 0
    selectPath(m, st, @[0])
    insertChild(m, st, "Row")
    let rendered1 = renderDoc(m.doc)
    check "Row(id = widgetId(\"uisnap/" in rendered1
    check "Row([" notin rendered1
    var rowFound = false
    for fc in m.flatCalls:
      if fc.name == "Row" and fc.path == @[0, 1]:
        rowFound = true
    check rowFound
    insertChild(m, st, "Label") ## selection is the Row: Label lands inside it
    var labelFound = false
    for fc in m.flatCalls:
      if fc.name == "Label" and fc.path == @[0, 1, 0]:
        labelFound = true
    check labelFound
    let rendered2 = renderDoc(m.doc)
    check "Row([" notin rendered2
    let (_, errors2) = parseDoc(rendered2, "views2.nim")
    check errors2.len == 0
    insertChild(m, st, "Column") ## inside the Label's parent Row
    let rendered3 = renderDoc(m.doc)
    check "Column(id = widgetId(\"uisnap/" in rendered3
    check "Column([" notin rendered3
    let (_, errors3) = parseDoc(rendered3, "views3.nim")
    check errors3.len == 0

suite "uisnap custom widget form":
  proc freshForm(m: var EditorModel; st: var EditorUiState) =
    openSource(m, st, viewsSource, "src/scratch/views.nim")
    check m.errors.len == 0
    openNewWidgetForm(m, st)

  proc fileBySuffix(m: EditorModel; suffix: string): ProjectFile =
    for f in m.files:
      if f.path.endsWith(suffix):
        return f
    ProjectFile(path: "missing" & suffix)

  test "create writes own nim file, consolidation and views import":
    var m = initEditorModel()
    var st = initEditorUiState()
    freshForm(m, st)
    check st.wfEditing == ""
    st.wfName := "MyCard"
    st.wfCategory := "layout"
    addWidgetFormEmit(st)
    st.wfEmits[0].name := "Saved"
    addWidgetFormEmitField(st, 0)
    st.wfEmits[0].fields[0].name := "id"
    st.wfEmits[0].fields[0].typ := "WidgetId"
    addWidgetFormHandler(st)
    st.wfHandlers[0].name := "Saved"
    st.wfHandlers[0].binding := "e"
    st.wfHandlers[0].body := "echo e.id"
    st.wfAbove := "import ellipse/ui/widgets\n\nconst cardPad* = 8'px"
    st.wfBelow := "proc cardHelper*(): int = 42"
    check createWidgetFromForm(m, st)
    let card = fileBySuffix(m, "myCard.nim")
    check card.path != "missingmyCard.nim"
    let src = renderDoc(card.doc)
    check "widget MyCard" in src
    check "category = \"layout\"" in src
    check "emits Saved(id: WidgetId)" in src
    check "event Saved(e):" in src
    check "echo e.id" in src
    check src.find("cardPad") < src.find("widget MyCard")
    check src.find("cardHelper") > src.find("widget MyCard")
    let (_, perr) = parseDoc(src, "myCard.nim")
    check perr.len == 0
    check "MyCard" in m.projectWidgets
    let cons = fileBySuffix(m, "customWidgets.nim")
    check cons.path != "missingcustomWidgets.nim"
    let consSrc = renderDoc(cons.doc)
    check "import ./myCard" in consSrc
    check "export myCard" in consSrc
    let views = fileBySuffix(m, "views.nim")
    check "import ./customWidgets" in renderDoc(views.doc)
    ## creating does not switch files: the new widget is simply
    ## defined, the editor stays on the file it was editing
    check m.files[m.activeFile].path.endsWith("views.nim")
    ## reopening the form for edit round-trips every field
    selectRoot(m, st, "MyCard")
    check openEditWidgetForm(m, st)
    check st.wfEditing == "MyCard"
    check st.wfName.value == "MyCard"
    check st.wfCategory.value == "layout"
    check st.wfRegion.value
    check st.wfParams.len == 1
    check st.wfParams[0].name.value == "label"
    check st.wfParams[0].typ.value == "string"
    check st.wfEmits.len == 1
    check st.wfEmits[0].fields.len == 1
    check st.wfEmits[0].fields[0].name.value == "id"
    check st.wfEmits[0].fields[0].typ.value == "WidgetId"
    check st.wfHandlers.len == 1
    check st.wfHandlers[0].binding.value == "e"
    check "echo e.id" in st.wfHandlers[0].body.value
    check "cardPad" in st.wfAbove.value
    check "cardHelper" in st.wfBelow.value
    check "Label(label)" in st.wfBody.value

  test "rename moves the dedicated file and updates consolidation":
    var m = initEditorModel()
    var st = initEditorUiState()
    freshForm(m, st)
    st.wfName := "MyCard"
    check createWidgetFromForm(m, st)
    selectRoot(m, st, "MyCard")
    check openEditWidgetForm(m, st)
    st.wfName := "HeroCard"
    check saveWidgetForm(m, st)
    check fileBySuffix(m, "heroCard.nim").path != "missingheroCard.nim"
    check fileBySuffix(m, "myCard.nim").path == "missingmyCard.nim"
    check "HeroCard" in m.projectWidgets
    check "MyCard" notin m.projectWidgets
    let consSrc = renderDoc(fileBySuffix(m, "customWidgets.nim").doc)
    check "import ./heroCard" in consSrc
    check "myCard" notin consSrc

  test "invalid forms are rejected without touching files":
    var m = initEditorModel()
    var st = initEditorUiState()
    freshForm(m, st)
    st.wfName := "BadCombo"
    st.wfContainer := true
    st.wfInteractive := true
    st.wfParams[0].typ := "openArray[WidgetNode]"
    st.wfParams[0].defaultText := ""
    let before = m.files.len
    check not createWidgetFromForm(m, st)
    check "Container cannot combine" in st.wfError.value
    check m.files.len == before
    ## Interactive without id or Focusable
    st.wfContainer := false
    check not createWidgetFromForm(m, st)
    check "Interactive needs an id" in st.wfError.value
    check m.files.len == before
    ## emits field without a type
    st.wfInteractive := false
    addWidgetFormEmit(st)
    st.wfEmits[0].name := "Saved"
    addWidgetFormEmitField(st, 0)
    st.wfEmits[0].fields[0].name := "ready"
    check not createWidgetFromForm(m, st)
    check "field needs a type" in st.wfError.value
    check m.files.len == before
    ## unparsable body
    st.wfEmits[0].fields[0].typ := "WidgetId"
    st.wfBody := "Column(:\n  broken("
    check not createWidgetFromForm(m, st)
    check "does not parse" in st.wfError.value
    check m.files.len == before

  test "Hot with a WidgetNode return is rejected":
    var m = initEditorModel()
    var st = initEditorUiState()
    freshForm(m, st)
    st.wfName := "HotBad"
    st.wfHot := true
    check not createWidgetFromForm(m, st)
    check "Hot widgets return" in st.wfError.value

  test "duplicate widget name is rejected on create":
    var m = initEditorModel()
    var st = initEditorUiState()
    freshForm(m, st)
    st.wfName := "MyCard"
    check createWidgetFromForm(m, st)
    let before = m.files.len
    openNewWidgetForm(m, st)
    st.wfName := "MyCard"
    check not createWidgetFromForm(m, st)
    check "already exists" in st.wfError.value
    check m.files.len == before

  test "editing a views.nim widget edits in place":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, viewsSource, "src/scratch/views.nim")
    check openEditWidgetForm(m, st)
    check st.wfEditing == "RootView"
    check "BaseContainer" in st.wfAbove.value
    check st.wfParams.len == 1
    check st.wfParams[0].name.value == "appState"
    check st.wfParams[0].isVar.value
    check st.wfParams[0].typ.value == "AppState"
    st.wfCategory := "main"
    check saveWidgetForm(m, st)
    let views = renderDoc(fileBySuffix(m, "views.nim").doc)
    check "widget RootView" in views
    check "widget BaseContainer" in views
    check "category = \"main\"" in views
    check fileBySuffix(m, "views.nim").path.endsWith("views.nim")


  test "pragma constraints auto-satisfy instead of stranding create":
    var m = initEditorModel()
    var st = initEditorUiState()
    freshForm(m, st)
    st.wfInteractive := true
    ensureWidgetFormConstraints(st)
    check st.wfFocusable.value ## Interactive implies an id source
    st.wfName := "ConstrainedCard"
    check createWidgetFromForm(m, st)
    var m2 = initEditorModel()
    var st2 = initEditorUiState()
    freshForm(m2, st2)
    st2.wfContainer := true
    st2.wfInteractive := true
    ensureWidgetFormConstraints(st2)
    check not st2.wfInteractive.value ## Container excludes Interactive
    var hasOpen = false
    for prm in st2.wfParams:
      if prm.typ.value == "openArray[WidgetNode]":
        hasOpen = true
    check hasOpen ## Container implies its block parameter
    st2.wfName := "BoxCard"
    st2.wfBody := "column(children, gap = 8'px)"
    check createWidgetFromForm(m2, st2)
    var m3 = initEditorModel()
    var st3 = initEditorUiState()
    freshForm(m3, st3)
    st3.wfHot := true
    ensureWidgetFormConstraints(st3)
    check st3.wfReturn.value == "" ## Hot clears a WidgetNode return
    st3.wfName := "HotCard"
    st3.wfBody := "discard"
    check createWidgetFromForm(m3, st3)


  test "emit field rows collect, remove, and validate":
    var m = initEditorModel()
    var st = initEditorUiState()
    freshForm(m, st)
    st.wfName := "FieldCard"
    addWidgetFormEmit(st)
    st.wfEmits[0].name := "Ready"
    addWidgetFormEmitField(st, 0)
    addWidgetFormEmitField(st, 0)
    st.wfEmits[0].fields[0].name := "on"
    st.wfEmits[0].fields[0].typ := "bool"
    st.wfEmits[0].fields[1].name := "id"
    st.wfEmits[0].fields[1].typ := "WidgetId"
    check createWidgetFromForm(m, st)
    let src = renderDoc(fileBySuffix(m, "fieldCard.nim").doc)
    check "emits Ready(on: bool, id: WidgetId)" in src
    ## reopen: rows round-trip; removing one rewrites the declaration
    selectRoot(m, st, "FieldCard")
    check openEditWidgetForm(m, st)
    check st.wfEmits[0].fields.len == 2
    removeWidgetFormEmitField(st, 0, 0)
    check st.wfEmits[0].fields.len == 1
    check st.wfEmits[0].fields[0].name.value == "id"
    check saveWidgetForm(m, st)
    let src2 = renderDoc(fileBySuffix(m, "fieldCard.nim").doc)
    check "emits Ready(id: WidgetId)" in src2
    check "on: bool" notin src2
    ## duplicate field names are rejected
    var m2 = initEditorModel()
    var st2 = initEditorUiState()
    freshForm(m2, st2)
    st2.wfName := "DupFieldCard"
    addWidgetFormEmit(st2)
    st2.wfEmits[0].name := "Dup"
    addWidgetFormEmitField(st2, 0)
    addWidgetFormEmitField(st2, 0)
    st2.wfEmits[0].fields[0].name := "x"
    st2.wfEmits[0].fields[0].typ := "int"
    st2.wfEmits[0].fields[1].name := "x"
    st2.wfEmits[0].fields[1].typ := "int"
    let before = m2.files.len
    check not createWidgetFromForm(m2, st2)
    check "duplicate field" in st2.wfError.value
    check m2.files.len == before

proc optNodeOf(src: string): NifNode =
  let (root, errors) = nimToNif(src.strip() & "\n", "t.nim")
  doAssert errors.len == 0, errors.join("; ")
  root.children[0]

suite "uisnap optimistic eval":
  test "length and insets nodes evaluate to layout values":
    check lengthFromNode(optNodeOf("px(12)")) == (true, px(12))
    check lengthFromNode(optNodeOf("pt(2.5)")) == (true, pt(2.5))
    check lengthFromNode(optNodeOf("120")) == (true, px(120))
    check lengthFromNode(optNodeOf("fraction(1, 2)")) ==
      (true, viewportFraction(0.5))
    check lengthFromNode(optNodeOf("0.5'vw")).value ==
      viewportFraction(0.5)
    check lengthFromNode(optNodeOf("autoLength()")).value.isAutomatic
    check lengthFromNode(optNodeOf("Length()")).value.isAutomatic
    check not lengthFromNode(optNodeOf("ControlHeight")).ok
    check insetsFromNode(optNodeOf("px(4)")).value.top == px(4)
    check insetsFromNode(optNodeOf("Insets(top: px(1), left: px(2))")).value ==
      Insets(left: px(2), top: px(1), right: px(0), bottom: px(0))
    check insetsFromNode(optNodeOf("(8'px, 4'px)")).value ==
      Insets(left: px(4), top: px(8), right: px(4), bottom: px(8))

  test "defsHash tracks definitions, not call-site inserts":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    let h0 = defsHash(m)
    check defsHash(m) == h0
    insertChild(m, st, "Button")
    check defsHash(m) == h0
    check createWidgetDef(m, st, "ExtraWidget") == ""
    check defsHash(m) != h0

  test "syncPreview activates optimistic only while defs are unchanged":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, Sample, "Sample.nim")
    let root = createTempDir("uisnap-opt-", "", "/tmp/opencode")
    var rt = HotloadRuntime()
    defer:
      try:
        stopRuntime(rt)
      except CatchableError:
        discard
      try:
        removeDir(root)
      except OSError:
        discard
    rt.previewRoot = root
    rt.supervisor = newHotloadSupervisor(root, "src/main.nim",
      root / "bin" / ".hotload.sock")
    rt.defsHashReal = defsHash(m)
    selectPath(m, st, @[0])
    insertChild(m, st, "Button")
    syncPreview(rt, m)
    check rt.optimistic
    check rt.pendingBuild
    check rt.optStage == Pending
    discard createWidgetDef(m, st, "OptWidget")
    syncPreview(rt, m)
    check not rt.optimistic
    check rt.pendingBuild

suite "uisnap canvas preview harness":
  const HarnessViews = """
widget RootView(appState: var AppState) -> WidgetNode {.Region.}:
  column(Label("root"))

widget Toggle(label = "On", checked: var bool) -> WidgetNode {.Region.}:
  box(WidgetId()):
    textPaint(label, 16, theme.text)

widget Card(title: string, width = 120'f32) -> WidgetNode {.Region.}:
  box(WidgetId(), width = px(width)):
    textPaint(title, 16, theme.text)
"""

  test "preview call text samples args and declares var locals":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, HarnessViews, "views.nim")
    require m.errors.len == 0
    let (toggleCall, toggleDecls, toggleErr) = previewCallText(m, "Toggle")
    check toggleErr == ""
    check "var uisnapPreviewChecked: bool" in toggleDecls
    check "Toggle(checked = uisnapPreviewChecked)" == toggleCall
    let (cardCall, _, cardErr) = previewCallText(m, "Card")
    check cardErr == ""
    check "title = \"New Card\"" in cardCall
    let (rootCall, _, rootErr) = previewCallText(m, "RootView")
    check rootErr == ""
    check rootCall == "RootView(appState = appState)"
    let (_, _, unknownErr) = previewCallText(m, "NoSuchWidget")
    check unknownErr.len > 0
    check m.previewWidget.value == "RootView"
    setPreviewWidget(m, "Toggle")
    check m.previewWidget.value == "Toggle"
    check m.previewDirty

  test "syncPreview writes harness entry and views, model untouched":
    var record = uisnapRecord("harnessapp")
    var sources = uisnapSources(record)
    for i, src in sources:
      if src.path.endsWith("views.nim"):
        sources[i].source = HarnessViews
    var m = initEditorModel()
    var st = initEditorUiState()
    for file in sources:
      let (doc, errors) = parseDoc(file.source, file.path)
      require errors.len == 0
      var d = doc
      classifyDoc(d)
      m.files.add ProjectFile(path: file.path, doc: d)
    m.projectEntry = record.entry
    m.activeFile = 2
    m.doc = m.files[2].doc
    rebuildDefs(m)
    m.previewWidget := "RootView"
    var rt = HotloadRuntime()
    rt.previewRoot = createTempDir("uisnap-harness-test-", "")
    defer: removeDir(rt.previewRoot)
    writeUisnapLayout(rt.previewRoot, record, sources, "")
    setPreviewWidget(m, "Toggle")
    syncPreview(rt, m)
    let entryText = readFile(rt.previewRoot / record.entry)
    check "PreviewWidget(appState)" in entryText
    check "RootView(appState)" notin entryText
    let viewsText = readFile(rt.previewRoot / "src/harnessapp/views.nim")
    check "widget PreviewWidget" in viewsText
    check "Toggle(checked = uisnapPreviewChecked)" in viewsText
    check "PreviewWidget" notin renderDoc(m.files[2].doc)
    ## back to RootView: plain sync restores entry and views
    setPreviewWidget(m, "RootView")
    syncPreview(rt, m)
    check "RootView(appState)" in readFile(rt.previewRoot / record.entry)
    check "widget PreviewWidget" notin
      readFile(rt.previewRoot / "src/harnessapp/views.nim")
