import std/[options, os, strutils]
import ../ui/widgets
import ../applications
import ./state
import ./projects
import ./forge

export state

proc action(ui: var WidgetUi; id: WidgetId; label: string; fired: var bool;
            selected = false; width = Length()): WidgetNode =
  var hit = false
  result = Button(id, ui, label, selected = selected, width = width):
    event Pressed:
      hit = true
  if hit: fired = true

proc hint(ui: var WidgetUi; text: string): WidgetNode =
  Label(ui, text, size = 14, muted = true, height = 22)

proc dangerLine(ui: var WidgetUi; text: string): WidgetNode =
  ui.gui.build:
    box(WidgetId(), height = 22'px):
      ui.textPaint(text, 14, ui.theme.danger)

proc pollFolderDialogs*(ui: var WidgetUi; tool: var Tool;
                        data: ApplicationDataManager) =
  while true:
    let result = takeFileDialogResult()
    if result.isNone: break
    let intent = tool.intent
    tool.intent = IntentNone
    if result.get.outcome != fdPicked or result.get.paths.len == 0:
      continue
    let picked = result.get.paths[0]
    case intent
    of IntentAddExisting:
      let detected = detectProject(picked)
      if detected.ok:
        tool.projects.change(projects):
          upsertProject(projects, detected.record)
        tool.persist(data)
        let message = "Added " & detected.record.name
        tool.note(message)
        ui.toast(message)
      else:
        tool.note(detected.error)
        ui.toast(detected.error)
    of IntentWizardParent:
      tool.form.change(form):
        form.parent = picked
    of IntentNone:
      discard

widget Header(ui: var WidgetUi, tool: var Tool) -> WidgetNode:
  var newProject = false
  var addExisting = false
  let newButton = ui.action(widgetId("tool/new"), "New project", newProject,
                            selected = true)
  let addButton = ui.action(widgetId("tool/add"), "Add existing...",
                            addExisting)
  if newProject:
    tool.openWizard()
  if addExisting:
    let (ok, error) = tool.requestFolder(IntentAddExisting)
    if ok:
      tool.note("Choose a project folder to add.")
    else:
      tool.note(error)
      ui.toast(error)
  ui.gui.build:
    row(gap = 12'px, align = AlignCenter):
      Label(ui, "Ellipse Tool", size = 26, height = 40)
      newButton
      addButton

widget StatusBar(ui: var WidgetUi, tool: var Tool) -> WidgetNode:
  watches tool.status
  ui.hint(tool.status.value)

widget ProjectCard(ui: var WidgetUi, tool: var Tool,
                   data: ApplicationDataManager, index: int,
                   record: ProjectRecord) -> WidgetNode:
  var openEditor = false
  var showFolder = false
  var remove = false
  let key = "tool/project/" & $index
  let openButton = ui.action(widgetId(key & "/open"), "Open in editor",
                             openEditor, selected = true)
  let folderButton = ui.action(widgetId(key & "/folder"), "Folder",
                               showFolder)
  let removeButton = ui.action(widgetId(key & "/remove"), "Remove", remove)
  if openEditor:
    tool.projects.change(projects):
      discard touchProject(projects, index)
    tool.persist(data)
    let (ok, error) = openInEditor(record.path / record.entry)
    let message = if ok: "Opening " & record.name & " in your editor"
                  else: error
    tool.note(message)
    ui.toast(message)
  if showFolder:
    let (ok, error) = openFolder(record.path)
    let message = if ok: "Opening " & record.path & " in your file explorer"
                  else: error
    tool.note(message)
    if not ok: ui.toast(message)
  if remove:
    tool.removeIndex = index
    tool.dialog := RemoveDialog
  let missing = not dirExists(record.path)
  let kindLabel = if record.kind == "owl": "Owl" else: "Nim"
  let body = ui.gui.build:
    column(gap = 4'px):
      Label(ui, record.path, size = 14, muted = true, height = 22)
      Label(ui, kindLabel & " · opened " & agoText(record.lastOpened) &
        (if missing: " · folder missing" else: ""), size = 14, muted = true,
        height = 22)
      row(gap = 8'px, align = AlignCenter):
        openButton
        folderButton
        removeButton
  Card(ui, record.name, body)

widget ProjectList(ui: var WidgetUi, tool: var Tool,
                   data: ApplicationDataManager) -> WidgetNode:
  watches tool.projects
  if tool.projects.value.len == 0:
    let emptyBody = ui.gui.build:
      column(gap = 6'px):
        ui.hint("Create a new ellipse project, or add an existing folder.")
        ui.hint("Projects you open appear here, most recent first.")
    return Card(ui, "No projects yet", emptyBody)
  var cards: seq[WidgetNode]
  for index, record in tool.projects.value:
    cards.add ProjectCard(ui, tool, data, index, record)
  ui.scrollArea("tool/list", tool.scroll, 1040, 520):
    column(cards, gap = 10'px, padding = 4'px)

widget WizardFields(ui: var WidgetUi, form: var WizardForm) -> WidgetNode:
  let nameField = TextField(widgetId("wizard/name"), ui, form.name,
                            "my-app", width = 380)
  let parentField = TextField(widgetId("wizard/parent"), ui, form.parent,
                              "/home/you/projects", width = 380)
  column([Labeled(ui, "Project name", nameField),
          Labeled(ui, "Parent folder", parentField)], gap = 8'px)

widget Wizard(ui: var WidgetUi, tool: var Tool,
              data: ApplicationDataManager) -> WidgetNode:
  watches tool.dialog, tool.step, tool.form
  if tool.dialog.value != WizardDialog: return WidgetNode()
  var body, footer: seq[WidgetNode]
  var back, cancel, next, create, browse = false
  var pickNim, pickOwl, pickCounter, pickBlank = false
  var dismissed = false
  let step = tool.step.value
  let form = tool.form.value
  let stepTitles = ["Step 1 of 3 · Kind", "Step 2 of 3 · Template",
                    "Step 3 of 3 · Details"]
  body.add Label(ui, stepTitles[step], size = 18, height = 28)
  case step
  of 0:
    body.add ui.hint("What kind of ellipse project do you want to create?")
    let nimButton = Button(widgetId("wizard/kind-nim"), ui, "Pure Nim",
      selected = form.kind == "nim", width = 240'px, height = 84'px):
      event Pressed:
        pickNim = true
    let owlButton = Button(widgetId("wizard/kind-owl"), ui, "Owl script",
      selected = form.kind == "owl", width = 240'px, height = 84'px):
      event Pressed:
        pickOwl = true
    body.add row([nimButton, owlButton], gap = 12'px, align = AlignCenter)
    body.add ui.hint(if form.kind == "owl":
      "A GUI app in the Owl scripting language, run by the owl binary."
      else: "A compiled Nim application built on the ellipse framework.")
  of 1:
    body.add ui.hint("Start from a working example, or from a blank page.")
    let counterButton = Button(widgetId("wizard/tpl-counter"), ui,
      "Counter app", selected = form.templateName == "counter",
      width = 240'px, height = 84'px):
      event Pressed:
        pickCounter = true
    let blankButton = Button(widgetId("wizard/tpl-blank"), ui, "Blank app",
      selected = form.templateName == "blank", width = 240'px, height = 84'px):
      event Pressed:
        pickBlank = true
    body.add row([counterButton, blankButton], gap = 12'px,
                 align = AlignCenter)
    body.add ui.hint(if form.templateName == "blank":
      "Just a window with the project name. Nothing else."
      elif form.kind == "owl":
        "A working counter with text fields, a checkbox and a slider."
      else:
        "A working counter with plus and minus buttons.")
  else:
    let fields = tool.form.bound(draft):
      WizardFields(ui, draft)
    body.add fields
    var browseHit = false
    let browseButton = ui.action(widgetId("wizard/browse"), "Browse...",
                                 browseHit)
    if browseHit: browse = true
    body.add browseButton
    if form.name.strip.len > 0 and form.parent.strip.len > 0:
      body.add ui.hint("Will create: " &
        canonicalDir(form.parent) / form.name.strip)
    if form.tried:
      for problem in wizardProblems(form):
        body.add dangerLine(ui, problem)
  if pickNim:
    tool.form.change(draft): draft.kind = "nim"
  if pickOwl:
    tool.form.change(draft): draft.kind = "owl"
  if pickCounter:
    tool.form.change(draft): draft.templateName = "counter"
  if pickBlank:
    tool.form.change(draft): draft.templateName = "blank"
  if step > 0:
    footer.add ui.action(widgetId("wizard/back"), "Back", back)
  footer.add ui.action(widgetId("wizard/cancel"), "Cancel", cancel)
  if step < 2:
    footer.add ui.action(widgetId("wizard/next"), "Next", next,
                         selected = true)
  else:
    footer.add ui.action(widgetId("wizard/create"), "Create project",
                         create, selected = true)
  handleEvents:
    event DialogDismissed:
      dismissed = true
    discard Modal(ui, "tool/wizard", "New project", body, footer,
                  width = 560'f32)
  if browse:
    let (ok, error) = tool.requestFolder(IntentWizardParent)
    if not ok:
      tool.note(error)
      ui.toast(error)
  if back:
    tool.step := max(0, step - 1)
  if next:
    tool.step := min(2, step + 1)
  if create:
    let forged = forgeProject(form.kind, form.templateName, form.name,
                              form.parent)
    if forged.ok:
      tool.projects.change(projects):
        upsertProject(projects, forged.record)
      tool.persist(data)
      tool.closeDialog()
      tool.resetForm()
      let message = "Created " & forged.record.name & " at " &
        forged.record.path
      tool.note(message)
      ui.toast(message)
    else:
      tool.form.change(draft): draft.tried = true
      tool.note(forged.error)
      ui.toast(forged.error)
  if cancel or dismissed:
    tool.closeDialog()
    tool.note("Ready")
  WidgetNode()

widget RemoveConfirm(ui: var WidgetUi, tool: var Tool,
                     data: ApplicationDataManager) -> WidgetNode:
  watches tool.dialog, tool.projects
  if tool.dialog.value != RemoveDialog: return WidgetNode()
  var body, footer: seq[WidgetNode]
  var accept, cancel, dismissed = false
  let index = tool.removeIndex
  if index in 0 ..< tool.projects.value.len:
    let record = tool.projects.value[index]
    body.add Label(ui, "Remove " & record.name &
      " from your recent projects?")
    body.add ui.hint(record.path)
    body.add ui.hint("Only the list entry is removed. " &
      "The project files on disk are kept.")
  else:
    body.add Label(ui, "This project is no longer in the list.")
  footer.add ui.action(widgetId("remove/cancel"), "Cancel", cancel)
  footer.add ui.action(widgetId("remove/accept"), "Remove", accept,
                       selected = true)
  handleEvents:
    event DialogDismissed:
      dismissed = true
    discard Modal(ui, "tool/remove", "Remove project", body, footer,
                  width = 460'f32)
  if accept and index in 0 ..< tool.projects.value.len:
    let name = tool.projects.value[index].name
    tool.projects.change(projects):
      discard removeProjectAt(projects, index)
    tool.persist(data)
    tool.closeDialog()
    tool.note("Removed " & name & " from the list")
    ui.toast("Removed " & name)
  elif cancel or dismissed:
    tool.closeDialog()
  WidgetNode()

widget ToolApp(ui: var WidgetUi, tool: var Tool,
               data: ApplicationDataManager) -> WidgetNode:
  watches tool.projects, tool.status
  discard Wizard(ui, tool, data)
  discard RemoveConfirm(ui, tool, data)
  ui.gui.build:
    column(gap = 14'px, padding = 20'px):
      Header(ui, tool)
      ProjectList(ui, tool, data)
      StatusBar(ui, tool)
