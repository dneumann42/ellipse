import std/[options, os, sets, strutils, unittest]
import bumpy
import ellipse/appdata/applicationData
import ellipse/serialization/serialization
import ellipse/tool/projects
import ellipse/tool/forge
import ellipse/ui/widgets
import ellipse/tool/views

var counter: int
var createdDirs: seq[string]
var tempRoot: string

proc uniqueAppId(): string =
  inc counter
  "ellipse-tool-tests-" & $getCurrentProcessId() & "-" & $counter

proc newManager(): ApplicationDataManager =
  result = ApplicationDataManager.init(uniqueAppId())
  createdDirs.add(applicationDirectory(result.applicationId()))
  discard registerProjectSchema(result)

proc cleanupAll() =
  for dir in createdDirs:
    if dirExists(dir):
      removeDir(dir)
  createdDirs = @[]
  if tempRoot.len > 0 and dirExists(tempRoot):
    removeDir(tempRoot)
  tempRoot = ""

proc sample(path: string; name: string; kind: string): ProjectRecord =
  ProjectRecord(path: path, name: name, kind: kind, entry: "main.nim",
                lastOpened: 1000, binDir: "bin")

const view = rect(0, 0, 1100, 720)

type Harness = object
  ui: WidgetUi
  tool: Tool
  data: ApplicationDataManager
  pointer: Vec2

proc frame(h: var Harness; input: WidgetInput) =
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(view, view, input)
  let tree = h.ui.gui.build:
    ToolApp(h.ui, h.tool, h.data)
  h.ui.gui.resolveOnly(tree)

proc idle(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc center(h: Harness; key: string): Vec2 =
  let bounds = h.ui.gui.widgetBounds(widgetId(key))
  doAssert bounds.isSome, "no bounds for " & key
  bounds.get.xy + bounds.get.wh * 0.5'f32

proc click(h: var Harness; key: string) =
  let point = h.center(key)
  h.pointer = point
  h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
  h.frame(WidgetInput(pointer: point))

proc typeText(h: var Harness; text: string) =
  h.frame(WidgetInput(pointer: h.pointer, keys: @[KeyEvent(kind: Text, text: text)]))

proc settle(h: var Harness) =
  for i in 0 ..< 4:
    if not h.ui.gui.frameWanted(): break
    h.idle()

proc startHarness(): Harness =
  result.tool = initTool()
  result.data = newManager()
  result.ui = WidgetUi()
  result.ui.gui.debug = true
  result.pointer = vec2(-1, -1)

suite "ellipse tool projects":
  setup:
    createdDirs = @[]
    tempRoot = getTempDir() / ("ellipse-tool-tests-" & $getCurrentProcessId())
    if dirExists(tempRoot):
      removeDir(tempRoot)
    createDir(tempRoot)

  teardown:
    cleanupAll()

  test "store upserts, dedupes by canonical path and touches to front":
    var projects: seq[ProjectRecord]
    upsertProject(projects, sample(tempRoot / "a/", "a", "nim"))
    upsertProject(projects, sample(tempRoot / "b", "b", "owl"))
    check projects.len == 2
    check projects[0].name == "b"
    upsertProject(projects, sample(tempRoot / "a", "a2", "nim"))
    check projects.len == 2
    check projects[0].name == "a2"
    check projects[0].path == canonicalDir(tempRoot / "a")
    check touchProject(projects, 1)
    check projects[0].name == "b"
    check projects[0].lastOpened >= 1000
    check removeProjectAt(projects, 0)
    check projects.len == 1 and projects[0].name == "a2"
    check not removeProjectAt(projects, 5)

  test "projects persist across manager instances":
    var data = newManager()
    var projects: seq[ProjectRecord]
    upsertProject(projects, sample(tempRoot / "keep", "keep", "owl"))
    check saveProjects(data, projects)
    var again = ApplicationDataManager.init(data.applicationId())
    discard registerProjectSchema(again)
    let loaded = loadProjects(again)
    check loaded.len == 1
    check loaded[0].name == "keep"
    check loaded[0].kind == "owl"
    check loaded[0].binDir == "bin"
    var fresh = newManager()
    check loadProjects(fresh).len == 0

  test "project names are validated":
    check validProjectName("my-app").ok
    check validProjectName("app2_x").ok
    check not validProjectName("").ok
    check not validProjectName("   ").ok
    check not validProjectName(".hidden").ok
    check not validProjectName("a/b").ok
    check not validProjectName("a\\b").ok
    check not validProjectName("a..b").ok
    check not validProjectName("my app").ok

  test "forge problems cover parent, name and existing target":
    check forgeProblems("", "my-app").len >= 1
    check forgeProblems(tempRoot / "nope", "my-app").len >= 1
    check forgeProblems(tempRoot, "bad/name").len >= 1
    check forgeProblems(tempRoot, "fresh-app").len == 0
    createDir(tempRoot / "taken")
    check forgeProblems(tempRoot, "taken").len >= 1

  test "forge writes all four kind and template combinations":
    for kind in ["nim", "owl"]:
      for templateName in ["counter", "blank"]:
        let name = kind & "-" & templateName & "-app"
        let forged = forgeProject(kind, templateName, name, tempRoot)
        check forged.ok
        check forged.record.kind == kind
        check forged.record.name == name
        check dirExists(forged.record.path)
        check manifestFileName == "ellipse.nif"
        check forged.record.entry == "src/" & moduleNameFor(name) &
          (if kind == "owl": ".owl" else: ".nim")
        check forged.record.binDir == "bin"
        check dirExists(forged.record.path / "src")
        check dirExists(forged.record.path / defaultBinDir)
        check fileExists(forged.record.path / defaultBinDir / ".gitkeep")
        check not fileExists(forged.record.path / "ellipse.toml")
        check fileExists(forged.record.path / manifestFileName)
        check fileExists(forged.record.path / forged.record.entry)
        let entryText = readFile(forged.record.path / forged.record.entry)
        check name in entryText
        check "__NAME__" notin entryText
        check fileExists(forged.record.path / "README.md")
        if kind == "nim":
          check fileExists(forged.record.path / (name & ".nimble"))
          let nimbleText = readFile(forged.record.path / (name & ".nimble"))
          check "nim >= 2.4.3" in nimbleText
          check "srcDir" in nimbleText and "\"src\"" in nimbleText
          check "binDir" in nimbleText and "\"bin\"" in nimbleText
          check "src/" & moduleNameFor(name) & ".nim" in nimbleText
          check "-o:bin/" & name in nimbleText
          check "Your Name" in nimbleText
          check "task hotload" in nimbleText
          check "--incremental:on" in nimbleText
          check "dumbClient" in nimbleText
          check "--main src/" & moduleNameFor(name) & ".nim" in nimbleText
          check "ellipse/streaming/serverPlugin" in entryText
          check fileExists(forged.record.path / "config.nims")
          let configText = readFile(forged.record.path / "config.nims")
          check "../ellipse" in configText
          check "third_party/niftree" in configText
        let detected = detectProject(forged.record.path)
        check detected.ok
        check detected.record.name == name
        check detected.record.kind == kind
        check detected.record.entry == forged.record.entry
        let again = forgeProject(kind, templateName, name, tempRoot)
        check not again.ok

  test "counter templates carry the counter and blank ones do not":
    let nimCounter = forgeProject("nim", "counter", "cnt-nim", tempRoot)
    check nimCounter.ok
    check "counter/plus" in readFile(nimCounter.record.path / nimCounter.record.entry)
    let nimBlank = forgeProject("nim", "blank", "blk-nim", tempRoot)
    check nimBlank.ok
    check "counter/plus" notin readFile(nimBlank.record.path / nimBlank.record.entry)
    let owlCounter = forgeProject("owl", "counter", "cnt-owl", tempRoot)
    check owlCounter.ok
    check "ellipse-run" in readFile(owlCounter.record.path / owlCounter.record.entry)
    check "text-field" in readFile(owlCounter.record.path / owlCounter.record.entry)
    let owlBlank = forgeProject("owl", "blank", "blk-owl", tempRoot)
    check owlBlank.ok
    check "text-field" notin readFile(owlBlank.record.path / owlBlank.record.entry)

  test "detectProject falls back to nimble and owl heuristics":
    let nimDir = tempRoot / "legacy-nim"
    createDir(nimDir / "src")
    writeFile(nimDir / "legacy.nimble", "requires \"nim >= 2.4.3\"\n")
    writeFile(nimDir / "src" / "main.nim", "echo 1\n")
    let nimDetected = detectProject(nimDir)
    check nimDetected.ok
    check nimDetected.record.kind == "nim"
    check nimDetected.record.entry == "src/main.nim"
    let owlDir = tempRoot / "legacy-owl"
    createDir(owlDir)
    writeFile(owlDir / "main.owl", "echo 1\n")
    let owlDetected = detectProject(owlDir)
    check owlDetected.ok
    check owlDetected.record.kind == "owl"
    check owlDetected.record.entry == "main.owl"
    let srcOwlDir = tempRoot / "src-owl"
    createDir(srcOwlDir / "src")
    writeFile(srcOwlDir / "src" / "widget.owl", "echo 1\n")
    let srcOwlDetected = detectProject(srcOwlDir)
    check srcOwlDetected.ok
    check srcOwlDetected.record.kind == "owl"
    check srcOwlDetected.record.entry == "src/widget.owl"
    let namedDir = tempRoot / "named-nim"
    createDir(namedDir / "src")
    writeFile(namedDir / "widget.nimble", "requires \"nim >= 2.4.3\"\n")
    writeFile(namedDir / "src" / "widget.nim", "echo 1\n")
    let namedDetected = detectProject(namedDir)
    check namedDetected.ok
    check namedDetected.record.entry == "src/widget.nim"
    check namedDetected.record.binDir == "bin"
    let emptyDir = tempRoot / "empty"
    createDir(emptyDir)
    check not detectProject(emptyDir).ok
    check not detectProject(tempRoot / "missing").ok

  test "manifest is nifkit NIF, not TOML, and round-trips":
    let record = ProjectRecord(path: tempRoot / "mf", name: "mf", kind: "nim",
      entry: "src/mf.nim", lastOpened: 1, binDir: "bin")
    let text = manifestText(record)
    check text.startsWith("(nifkit\\2Ddata 2")
    check "ellipse.toml" notin text
    check "name =" notin text
    check "\"bin\"" in text
    check text.startsWith("(nifkit\\2Ddata 2\n  (object \"ProjectManifest\"")
    check "\n    (field \"kind\" \"nim\")\n    (field \"entry\" \"src/mf.nim\")" in text
    createDir(tempRoot / "mf" / "src")
    writeFile(tempRoot / "mf" / manifestFileName, text)
    writeFile(tempRoot / "mf" / "src" / "mf.nim", "echo 1\n")
    let detected = detectProject(tempRoot / "mf")
    check detected.ok
    check detected.record.name == "mf"
    check detected.record.kind == "nim"
    check detected.record.entry == "src/mf.nim"
    check detected.record.binDir == "bin"
    let handDir = tempRoot / "hand"
    createDir(handDir / "src")
    writeFile(handDir / manifestFileName,
      "(nifkit\\2Ddata 2 (object \"ProjectManifest\" (field \"name\" \"hand\") (field \"kind\" \"owl\") (field \"entry\" \"src/hand.owl\") (field \"binDir\" \"bin\")))\n")
    writeFile(handDir / "src" / "hand.owl", "echo 1\n")
    let hand = detectProject(handDir)
    check hand.ok
    check hand.record.name == "hand"
    check hand.record.kind == "owl"
    check hand.record.entry == "src/hand.owl"

  test "v1 recent-projects payload migrates binDir to bin":
    var data = newManager()
    var projects: seq[ProjectRecord]
    upsertProject(projects, sample(tempRoot / "migr", "migr", "nim"))
    check saveProjects(data, projects)
    var bundle = data.loadAll()
    let envelope = decodeDataNodeNif(bundle.sectionPayload(projectsSection))
    for entry in envelope.children[2 .. ^1]:
      if entry.children[1].text == "version":
        entry.children[2].text = "1"
      elif entry.children[1].text == "payload":
        let payload = entry.children[2]
        for i in countdown(payload.children.len - 1, 1):
          let rec = payload.children[i]
          if rec.kind != dkCompound: continue
          for j in countdown(rec.children.len - 1, 2):
            if rec.children[j].children[1].text == "binDir":
              rec.children.delete(j)
    bundle.storeSectionPayload(projectsSection, encodeDataNodeNif(envelope))
    var again = ApplicationDataManager.init(data.applicationId())
    discard registerProjectSchema(again)
    again.saveAll(bundle)
    let loaded = loadProjects(again)
    check loaded.len == 1
    check loaded[0].name == "migr"
    check loaded[0].binDir == "bin"

  test "canonicalDir normalizes slashes and dots":
    check canonicalDir(tempRoot & "/a/") == canonicalDir(tempRoot & "/a")
    check canonicalDir(tempRoot & "/a/./b/../c") ==
      canonicalDir(tempRoot & "/a/c")
    check canonicalDir("").len == 0

  test "wizard creates a project and remove keeps the files":
    var h = startHarness()
    h.idle()
    h.settle()
    check existsEnv("HOME")
    h.click("tool/new")
    h.settle()
    check h.tool.dialog.value == WizardDialog
    check h.tool.step.value == 0
    h.click("wizard/kind-owl")
    h.settle()
    check h.tool.form.value.kind == "owl"
    h.click("wizard/next")
    h.settle()
    check h.tool.step.value == 1
    h.click("wizard/tpl-blank")
    h.settle()
    check h.tool.form.value.templateName == "blank"
    h.click("wizard/next")
    h.settle()
    check h.tool.step.value == 2
    h.tool.form.change(form): form.parent = tempRoot
    h.click("wizard/name")
    h.typeText("wizard-app")
    h.settle()
    h.click("wizard/create")
    h.settle()
    check h.tool.dialog.value == NoDialog
    check h.tool.projects.value.len == 1
    check h.tool.projects.value[0].name == "wizard-app"
    check dirExists(tempRoot / "wizard-app")
    check fileExists(tempRoot / "wizard-app" / "src" / "wizard_app.owl")
    h.click("tool/project/0/remove")
    h.settle()
    check h.tool.dialog.value == RemoveDialog
    h.click("remove/accept")
    h.settle()
    check h.tool.dialog.value == NoDialog
    check h.tool.projects.value.len == 0
    check dirExists(tempRoot / "wizard-app")
    check loadProjects(h.data).len == 0

  test "wizard cancel closes without creating":
    var h = startHarness()
    h.idle()
    h.settle()
    h.click("tool/new")
    h.settle()
    check h.tool.dialog.value == WizardDialog
    h.click("wizard/cancel")
    h.settle()
    check h.tool.dialog.value == NoDialog
    check h.tool.projects.value.len == 0
