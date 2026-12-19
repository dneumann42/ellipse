import std/[unittest, os, strutils]
import ellipse/ui/widgets
import ellipse/streaming/protocol
import ellipse/uisnap/uisnap
import uisnap/model/[types, editor, editing, selection, inspector]
import uisnap/model/project
import uisnap/controller/[uiState, runtime, projectSession]

const sample = """
widget Actions(g: int) -> WidgetNode {.Region.}:
  Button(widgetId("a/save"), "Save", width = 120):
    event Pressed:
      discard
"""

suite "uisnap editor glue":
  test "open, select, apply prop and event via cells":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, sample, "sample.nim")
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

  test "bad prop snippet rejected, doc unchanged":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, sample, "sample.nim")
    let before = renderDoc(m.doc)
    st.propName := "width"
    st.propValue := "proc broken(:"
    applyProp(m, st)
    check renderDoc(m.doc) == before
    check "rejected" in m.status

  test "text props preserve literal text and replace positional arguments":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, sample, "sample.nim")
    require st.propRows[0].name == "label"
    check st.propRows[0].value.value == "Save"
    for label in ["Tits", "Say \"hi\" at C:\\test", "", "two\nlines"]:
      applyPropNamed(m, st, "label", label)
      check st.propRows[0].value.value == label
      let source = renderDoc(m.doc)
      check "label =" notin source
      check "width = 120" in source
      openSource(m, st, source, "sample.nim")
      check m.errors.len == 0
      check st.propRows[0].value.value == label

  test "palette insert + save roundtrip":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, sample, "sample.nim")
    insertFromPalette(m, st, "Label")
    check "Label" in renderDoc(m.doc)
    let path = "/tmp/opencode/uisnap-test-out.nim"
    m.path := path
    saveCurrent(m)
    check fileExists(path)
    let (doc2, errors) = parseDoc(readFile(path), path)
    check errors.len == 0
    check doc2.tops.len == m.doc.tops.len
    removeFile(path)

const rootSample = """
widget RootView() -> WidgetNode {.Region.}:
  column(id = widgetId("uisnap/0-column"), gap = 8'px):
    Label("hi")
"""

suite "uisnap selected-parent editing":
  test "drop appends child to selected container, not absolute":
    var m = initEditorModel()
    var st = initEditorUiState()
    openSource(m, st, rootSample, "views.nim")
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
    openSource(m, st, rootSample, "views.nim")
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
    openSource(m, st, rootSample, "views.nim")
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
    openSource(m, st, rootSample, "views.nim")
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
    let genViews = """
widget BaseContainer(id: WidgetId,
                     children: openArray[WidgetNode]) -> WidgetNode {.category = "project", Container, Region.}:
  currentUi().gui.build:
    column(children, gap = 8'px, padding = 20'px)

widget RootView(appState: var AppState) -> WidgetNode {.category = "project", Region.}:
  BaseContainer(widgetId("uisnap/0-base")):
    Label("New project - drag widgets onto me", size = 18, height = 28)
"""
    openSource(m, st, genViews, "views.nim")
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
    check wv.body.len == 1 and wv.body[0].callName == "BaseContainer"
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
    let cmd = EditorCmdMsg(kind: ecSetMap, map: @[
      EditorMapEntry(path: @[0, 1], widgetId: "uisnap/3-button",
        name: "Button", isContainer: true)])
    let decoded = decodeEditorCmd(encodeEditorCmd(cmd))
    check decoded.kind == ecSetMap
    check decoded.map.len == 1
    check decoded.map[0].path == @[0, 1]
    check decoded.map[0].widgetId == "uisnap/3-button"
    check decoded.map[0].name == "Button"
    check decoded.map[0].isContainer
    let st = EditorStateMsg(hasSelection: true, path: @[0],
      message: "selected")
    let decodedState = decodeEditorState(encodeEditorState(st))
    check decodedState.hasSelection
    check decodedState.path == @[0]
    check decodedState.message == "selected"
