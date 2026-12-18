import std/os
import sdl3
import ../ui/widgets
import ../applications
import ./projects

type
  ToolDialog* = enum
    NoDialog, WizardDialog, RemoveDialog

  FolderIntent* = enum
    IntentNone, IntentAddExisting, IntentWizardParent

  WizardForm* = object
    kind*: string
    templateName*: string
    name*: string
    parent*: string
    tried*: bool

  Tool* = object
    projects*: Watched[seq[ProjectRecord]]
    dialog*: Watched[ToolDialog]
    form*: Watched[WizardForm]
    step*: Watched[int]
    status*: Watched[string]
    removeIndex*: int
    intent*: FolderIntent
    window*: Window
    scroll*: ScrollPosition

proc defaultForm(): WizardForm =
  WizardForm(kind: "nim", templateName: "counter", name: "",
             parent: getHomeDir(), tried: false)

proc initTool*(): Tool =
  Tool(projects: watched(newSeq[ProjectRecord]()),
       dialog: watched(NoDialog), form: watched(defaultForm()),
       step: watched(0), status: watched("Ready"), removeIndex: -1,
       intent: IntentNone, window: nil)

proc resetForm*(tool: var Tool) =
  tool.form := defaultForm()
  tool.step := 0

proc note*(tool: var Tool; message: string) =
  tool.status := message

proc persist*(tool: Tool; data: ApplicationDataManager) =
  discard saveProjects(data, tool.projects.value)

proc openWizard*(tool: var Tool) =
  tool.resetForm()
  tool.dialog := WizardDialog

proc closeDialog*(tool: var Tool) =
  tool.dialog := NoDialog
  tool.removeIndex = -1

proc requestFolder*(tool: var Tool; intent: FolderIntent): tuple[ok: bool, error: string] =
  if tool.window == nil:
    return (false, "No window available for the folder dialog.")
  tool.intent = intent
  try:
    let location = if intent == IntentWizardParent:
                     tool.form.value.parent
                   else:
                     getHomeDir()
    discard openFolderDialog(tool.window, location)
    (true, "")
  except SDLError as error:
    tool.intent = IntentNone
    (false, error.msg)

proc wizardProblems*(form: WizardForm): seq[string] =
  forgeProblems(form.parent, form.name)
