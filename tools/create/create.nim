## ellipse-create -- create a new ellipse project from a template.
##
## Without arguments it opens a window (ellipse_ui): pick a template, name
## the project, name the directory, Create. With arguments it creates a
## project and leaves:
##
##   ellipse-create                       the window
##   ellipse-create --tui                 the same app in the terminal
##   ellipse-create --list                the templates, one per line
##   ellipse-create --template ui \
##                 --name my-game \
##                 ~/code/my-game         headless: files and out
##
## The project's files point at the ellipse checkout this tool was built
## from (or `$ELLIPSE_DIR`); edit `config.nims` in the project to change it.
##
## Run:   make run_create

import std/[os, strutils, sequtils]

import ellipse_ui

import generate


# --- state -------------------------------------------------------------------

var templates {.threadvar.}: seq[TemplateDef]
var templateNames {.threadvar.}: seq[string]
var picked = 0
var projectName {.threadvar.}: string
var targetDir {.threadvar.}: string
var message {.threadvar.}: string
var created = false

proc fillTemplates() =
  templates = allTemplates()
  templateNames = @[]
  for t in templates:
    templateNames.add t.name


# --- creating ----------------------------------------------------------------

proc createNow() =
  created = false
  try:
    let dir = generateProject(templates[picked], projectName, targetDir)
    created = true
    message = "Created " & dir & " -- " & templates[picked].runHint
  except CatchableError as e:
    message = "Could not create the project: " & e.msg


# --- the window --------------------------------------------------------------

proc view() =
  clay "create", col(width = grow(), height = grow(), alignX = centerX,
      padding = padAll(28)).bg(bgColor):
    clay "page", col(width = grow(max = 660), height = fit(), gap = 12,
        alignX = centerX):
      heading("Create an ellipse project", 1)
      caption("A template, a name, a directory: the files are written, the " &
              "project's config.nims points at this ellipse checkout.")

      Labeled(label = "Template"):
        let selection = comboBox(hashId("create.template"), templateNames, picked)
        if selection != picked:
          picked = selection
          created = false
          message = ""
      caption(templates[picked].description)

      Labeled(label = "Project name"):
        projectName = textField(hashId("create.name"), projectName,
                                "letters, digits, - and _")
      Labeled(label = "Directory"):
        targetDir = textField(hashId("create.dir"), targetDir,
                              "defaults to the project name")
      caption("Every generated file gets the project name and the path to " &
              "this ellipse checkout filled in.")

      clay "actions", row(width = grow(), height = fit(), gap = 12,
          alignY = centerY):
        if button(hashId("create.go"), "Create", height = fixedPx(44)):
          createNow()

      if message.len > 0:
        bodyText(message)


# --- the command line --------------------------------------------------------

proc usage() =
  echo "usage: ellipse-create                     open the creator window"
  echo "       ellipse-create --tui               the same app in the terminal"
  echo "       ellipse-create --list              list the templates"
  echo "       ellipse-create [--template T] [--name N] [dir]"
  echo "                                          create a project, no window"
  echo ""
  echo "templates:"

proc headless(): int =
  var
    list = false
    templateName = "empty"
    name = ""
    dir = ""
    unknown = ""

  let params = commandLineParams()
  var i = 0
  while i < params.len:
    let p = params[i]
    case p
    of "--list":
      list = true
    of "-h", "--help":
      usage()
      echo "  " & templates.mapIt(it.name & " -- " & it.description).join("\n  ")
      return 0
    of "--template":
      inc i
      if i >= params.len:
        stderr.writeLine "ellipse-create: --template needs a name"
        return 1
      templateName = params[i]
    of "--name":
      inc i
      if i >= params.len:
        stderr.writeLine "ellipse-create: --name needs a value"
        return 1
      name = params[i]
    else:
      if p.startsWith("-"):
        unknown = p
      else:
        dir = p
    inc i

  if unknown.len > 0:
    stderr.writeLine "ellipse-create: unknown option " & unknown & " (see --help)"
    return 1

  if list:
    for t in templates:
      echo t.name & "\t" & t.description
    return 0

  if dir.len == 0:
    usage()
    echo "  " & templates.mapIt(it.name & " -- " & it.description).join("\n  ")
    stderr.writeLine "\nellipse-create: no directory given"
    return 1

  if name.len == 0:
    name = lastPathPart(dir.strip(leading = false, trailing = true, chars = {'/', '\\'}))
    if name.len == 0:
      name = "project"

  try:
    let tmpl = findTemplate(templateName)
    let made = generateProject(tmpl, name, dir)
    echo "created " & made
    echo "run it: " & tmpl.runHint.replace("<dir>", made)
    return 0
  except CatchableError as e:
    stderr.writeLine "ellipse-create: " & e.msg
    return 1


when isMainModule:
  fillTemplates()
  let params = commandLineParams()
  # Only the app's own display flags mean a window (the terminal with
  # --tui); anything else -- --list, --template, a directory -- is headless.
  const windowFlags = ["--tui", "--gui", "--debug", "--display-attach",
                       "--display-serve"]
  var windowed = true
  for p in params:
    if p notin windowFlags:
      windowed = false
      break
  if windowed:
    run App(window: WindowConfig(title: "Create ellipse project"), view: view)
  else:
    quit headless()
