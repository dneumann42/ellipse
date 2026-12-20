# Included by testUisnapRender to use its real EditorApp input harness.
suite "uisnap todo authoring":
  test "build, run and reopen a todo app using editor controls":
    var h = startHarness()
    let parent = createTempDir("uisnap-todo-ui-", "")
    let destination = parent / "todo"
    defer:
      stopRuntime(h.rt)
      h.artist.close()
      sdl3.quit()
      removeDir(parent)

    proc replaceLine(h: var Harness; key, value: string) =
      h.click(key)
      h.frame(WidgetInput(pointer: h.pointer, keys: @[
        KeyEvent(kind: Home), KeyEvent(kind: End, shift: true),
        KeyEvent(kind: Text, text: value)]))
      h.settle()

    proc replaceCode(h: var Harness; key, value: string) =
      h.click(key)
      h.frame(WidgetInput(pointer: h.pointer, keys: @[
        KeyEvent(kind: Letter, ctrl: true, ch: 'a'),
        KeyEvent(kind: Text, text: value)]))
      h.settle()

    proc pick(h: var Harness; key: string; option: int) =
      h.click(key)
      h.settle()
      h.click(key & "/" & $option)
      h.settle()

    proc fileIndex(h: Harness; filename: string): int =
      for i, file in h.m.files:
        if file.path.extractFilename == filename:
          return i
      raise newException(ValueError, "Missing project module " & filename)

    proc openSourceFile(h: var Harness; filename: string): string =
      let file = h.fileIndex(filename)
      h.pick("uisnap/source-select", file + 1)
      check h.st.sourceFile == file
      "uisnap/source-code/" & $file

    h.idleFrame()
    h.settle()
    h.pickToolbarMenuItem("uisnap/menu/file", "0")
    h.replaceLine("uisnap/newname", "todo")
    h.click("uisnap/createproj")
    h.settle()
    require h.m.isScratch
    doAssert h.waitForPreview(), h.rt.supervisor.output
    nowNs = getMonoTime().ticks
    h.ui.gui.runtime.clock.source = proc(): int64 = nowNs

    # Define both persisted state and the reusable todo model in the form.
    h.click("uisnap/models")
    h.settle()
    h.pick("uisnap/model-select", 0)
    h.replaceLine("uisnap/model-name", "TodoItem")
    h.replaceLine("uisnap/model-field/0", "title")
    h.pick("uisnap/model-type/0combo", 1) # AppState, string, ...
    h.click("uisnap/model-add-field")
    h.settle()
    h.replaceLine("uisnap/model-field/1", "completed")
    h.replaceLine("uisnap/model-type/1", "bool")
    h.click("uisnap/model-save")
    h.settle()
    require h.st.modelError.value == ""
    require h.m.projectTypes.anyIt(it.name == "TodoItem" and it.fields.len == 2)
    h.pick("uisnap/model-select", 2) # TodoItem precedes AppState in state.nim
    h.click("uisnap/model-add-field")
    h.settle()
    h.replaceLine("uisnap/model-field/0", "draft")
    h.replaceLine("uisnap/model-type/0", "string")
    h.click("uisnap/model-add-field")
    h.settle()
    h.replaceLine("uisnap/model-field/1", "items")
    h.replaceLine("uisnap/model-type/1", "seq[TodoItem]")
    h.click("uisnap/model-save")
    h.settle()
    require h.st.modelError.value == ""
    require h.m.projectTypes.anyIt(it.name == "AppState" and it.fields.len == 2)
    h.click("uisnap/model-close")
    h.settle()

    # Write the domain logic in a new module, through the in-app code field.
    h.click("uisnap/project-source")
    h.settle()
    h.pick("uisnap/source-select", 0)
    h.replaceLine("uisnap/source-name", "todoLogic")
    h.replaceCode("uisnap/source-code/-1", "proc broken(")
    h.click("uisnap/source-save")
    h.settle()
    require h.st.sourceError.value.len > 0
    require not h.m.files.anyIt(it.path.endsWith("todoLogic.nim"))
    h.replaceCode("uisnap/source-code/-1", """import std/strutils
import ./state

proc addTodo*(state: var AppState) =
  let title = state.draft.strip()
  if title.len > 0:
    state.items.add TodoItem(title: title)
    state.draft = ""

proc toggleTodo*(state: var AppState; index: int) =
  state.items[index].completed = not state.items[index].completed

proc deleteTodo*(state: var AppState; index: int) =
  state.items.delete(index)
""")
    h.click("uisnap/source-save")
    h.settle()
    require h.st.sourceError.value == ""
    discard h.fileIndex("todoLogic.nim")
    h.click("uisnap/source-close")
    h.settle()

    h.pickToolbarMenuItem("uisnap/menu/file", "2")
    h.replaceLine("uisnap/wf-name", "TodoList")
    h.click("uisnap/wf-tab/1")
    h.settle()
    h.replaceLine("uisnap/wf-param-name/0", "state")
    h.pick("uisnap/wf-param-typecombo/0", 0) # AppState is a project type
    require h.st.wfParams[0].typ.value == "AppState"
    h.click("uisnap/wf-param-var/0")
    h.click("uisnap/wf-tab/3")
    h.settle()
    h.replaceLine("uisnap/wf-above", "import ellipse/ui/widgets\nimport ./todoLogic")
    h.replaceCode("uisnap/wf-body", """let model = addr state
let draft = TextField(widgetId("todo/draft"), model[].draft, "New todo", width = 200)
let addButton = Button(widgetId("todo/add"), "Add"):
  event Pressed:
    addTodo(model[])
    invalidateAll()
var rows = @[row([draft, addButton], gap = 6'px)]
var deleteIndex = -1
for i, item in state.it""")
    h.frame(WidgetInput(pointer: h.pointer, keys: @[KeyEvent(kind: F2)]))
    h.settle()
    require h.ui.gui.widgetBounds(widgetId("uisnap/wf-body/complete/0")).isSome
    h.frame(WidgetInput(pointer: h.pointer, keys: @[KeyEvent(kind: Enter)]))
    h.settle()
    require h.st.wfBody.value.endsWith("in state.items")
    h.frame(WidgetInput(pointer: h.pointer, keys: @[KeyEvent(kind: Text, text: """:
  let index = i
  let key = "todo/" & $i
  let status = currentUi().gui.build:
    box(widgetId(key & "/status"), width = 20'px, height = 20'px):
      fill(if item.completed: color(20 / 255, 200 / 255, 40 / 255)
           else: color(210 / 255, 30 / 255, 40 / 255))
  let title = currentUi().gui.build:
    box(widgetId(key & "/title"), width = 130'px, height = 28'px):
      textPaint(item.title, 15, theme.text)
  let toggle = Button(widgetId(key & "/toggle"), "Toggle", width = 70'px):
    event Pressed:
      toggleTodo(model[], index)
      invalidateAll()
  let delete = Button(widgetId(key & "/delete"), "Delete", width = 70'px):
    event Pressed:
      deleteIndex = index
  rows.add row([status, title, toggle, delete], gap = 6'px, align = AlignCenter)
if deleteIndex >= 0:
  deleteTodo(model[], deleteIndex)
  invalidateAll()
column(rows, gap = 8'px)
""")]))
    h.settle()
    h.click("uisnap/wf-confirm")
    h.settle()
    require h.st.wfError.value == ""
    require "TodoList" in h.m.projectWidgets

    # Wire the view into RootView through Project Source. The forms and
    # source editor share one set of files.
    h.click("uisnap/project-source")
    h.settle()
    let viewsKey = h.openSourceFile("views.nim")
    h.replaceCode(viewsKey, """import ellipse/ui/widgets
import ./state
import ./customWidgets

widget RootView(appState: var AppState) -> WidgetNode {.Region.}:
  currentUi().gui.build:
    Column(padding = 20'px):
      TodoList(appState)
""")
    h.click("uisnap/source-save")
    h.settle()
    require h.st.sourceError.value == ""
    h.click("uisnap/source-close")
    h.settle()
    h.click("uisnap/save")
    h.settle()
    h.replaceLine("uisnap/savepath", destination)
    h.click("uisnap/saveproj")
    h.settle()
    require not h.m.isScratch
    require fileExists(destination / "src/todo/todoLogic.nim")

    doAssert h.waitForPreview(), h.rt.supervisor.output
    h.click("uisnap/play-preview")
    h.settle()
    require h.st.playPreview.value

    proc pump(h: var Harness; matches: proc(): bool): bool =
      let deadline = getMonoTime().ticks + 4_000_000_000'i64
      while getMonoTime().ticks < deadline:
        runReadyFds()
        h.frame(WidgetInput(pointer: h.pointer), pollDrag = true)
        if matches():
          return true
        sleep(10)

    proc previewClick(h: var Harness; x, y: float32) =
      let bounds = h.ui.gui.widgetBounds(widgetId(canvasKey & "/content")).get
      let at = bounds.xy + vec2(x, y)
      h.pointer = at
      h.frame(WidgetInput(pointer: at, pressed: some(at), held: true))
      h.frame(WidgetInput(pointer: at, pointerReleased: some(at)))

    proc colorAt(session: RemoteSession; x, y: int; r, g, b: byte): bool =
      let pixels = session.canvasPixels()
      let i = (y * session.canvasW + x) * 4
      i + 2 < pixels.len and pixels[i] == r and pixels[i + 1] == g and pixels[i + 2] == b

    let session = h.rt.session
    h.previewClick(75, 33)
    h.frame(WidgetInput(pointer: h.pointer, keys: @[KeyEvent(kind: Text, text: "Ship UISnap")]))
    h.previewClick(245, 33)
    require h.pump(proc(): bool = session.colorAt(29, 69, 210, 30, 40))
    h.previewClick(75, 33)
    h.frame(WidgetInput(pointer: h.pointer, keys: @[KeyEvent(kind: Text, text: "Publish release")]))
    h.previewClick(245, 33)
    require h.pump(proc(): bool = session.colorAt(29, 105, 210, 30, 40))
    h.previewClick(205, 68)
    require h.pump(proc(): bool = session.colorAt(29, 69, 20, 200, 40))
    h.previewClick(280, 68)
    require h.pump(proc(): bool = session.colorAt(29, 69, 210, 30, 40) and
      not session.colorAt(29, 105, 210, 30, 40))

    # Reopen from disk through the editor and edit a model field again.
    nowNs = getMonoTime().ticks
    h.ui.gui.runtime.clock.source = proc(): int64 = nowNs
    h.pickToolbarMenuItem("uisnap/menu/file", "1")
    h.replaceLine("uisnap/openpath", destination)
    h.click("uisnap/openproj")
    h.settle()
    h.click("uisnap/models")
    h.settle()
    require h.st.modelName.value == "AppState"
    require h.st.modelRows[1].typ.value == "seq[TodoItem]"
    h.click("uisnap/model-add-field")
    h.settle()
    h.replaceLine("uisnap/model-field/2", "revision")
    h.replaceLine("uisnap/model-type/2", "int")
    h.click("uisnap/model-save")
    h.settle()
    require h.st.modelError.value == ""
    check "revision*: int" in readFile(destination / "src/todo/state.nim")
    h.click("uisnap/model-close")
    h.settle()
    h.click("uisnap/project-source")
    h.settle()
    let logicKey = h.openSourceFile("todoLogic.nim")
    let updatedLogic = h.st.sourceText.value.replace(
      "state.items.delete(index)", "state.items.del(index)")
    h.replaceCode(logicKey, updatedLogic)
    h.click("uisnap/source-save")
    h.settle()
    require h.st.sourceError.value == ""
    check readFile(destination / "src/todo/todoLogic.nim") == updatedLogic
    h.click("uisnap/source-close")
    h.settle()
    doAssert h.waitForPreview(), h.rt.supervisor.output
