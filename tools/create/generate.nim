## Project generation for `ellipse-create`: the built-in templates, and the
## logic that turns one of them plus a name and a directory into a ready
## ellipse project on disk.
##
## Template sources live in `templates/` and are read at compile time
## (`staticRead`), so the binary is self-contained. `{{NAME}}` in a file's
## text or its target path becomes the project name, `{{TITLE}}` a
## human-readable title, and `{{ELLIPSE_DIR}}` the ellipse checkout the
## tool was built from (or `$ELLIPSE_DIR` when that is set).

import std/[os, strutils, sequtils, macros]


type
  TemplateFile* = object
    target*: string    ## path inside the new project; may hold {{NAME}}
    content*: string   ## file text; may hold {{NAME}}, {{TITLE}}, {{ELLIPSE_DIR}}
  TemplateDef* = object
    name*: string        ## picker id ("empty", "ui", "3d")
    description*: string ## one line, shown under the picker
    runHint*: string     ## how to run what was created, shown after success
    files*: seq[TemplateFile]


macro templateFiles(dir: static string, targets: static openArray[string]): untyped =
  ## Reads `dir/<target>` at compile time for every target path, so the
  ## binary carries the templates and nothing is read from disk at runtime.
  ## The nimble file on disk is `project.nimble`; it is written as
  ## `{{NAME}}.nimble` so the project's package file has the package's name.
  var rows = nnkBracket.newTree()
  for t in targets:
    let target = if t == "project.nimble": "{{NAME}}.nimble" else: t
    rows.add newLit TemplateFile(target: target, content: staticRead(dir / t))
  result = nnkCall.newTree(ident"@", rows)


proc emptyTemplate(): TemplateDef =
  TemplateDef(
    name: "empty",
    description: "A minimal window: one heading, one line of text.",
    runHint: "cd <dir> && nim c -r src/main.nim",
    files: templateFiles("templates/empty", [
      "config.nims", "README.md", "project.nimble", "src/main.nim"]))

proc uiTemplate(): TemplateDef =
  TemplateDef(
    name: "ui",
    description: "A small ellipse_ui app: a counter with a button.",
    runHint: "cd <dir> && nim c -r src/main.nim",
    files: templateFiles("templates/ui", [
      "config.nims", "README.md", "project.nimble", "src/main.nim"]))

proc world3dTemplate(): TemplateDef =
  TemplateDef(
    name: "3d",
    description: "A 3D scene on the engine: a spinning cube over a floor.",
    runHint: "cd <dir> && nim c -r src/main.nim",
    files: templateFiles("templates/3d", [
      "config.nims", "README.md", "project.nimble", "src/main.nim"]))

proc allTemplates*(): seq[TemplateDef] =
  @[emptyTemplate(), uiTemplate(), world3dTemplate()]


proc findTemplate*(name: string): TemplateDef =
  ## The template called `name`, or raises ValueError listing the choices.
  for t in allTemplates():
    if t.name == name:
      return t
  raise newException(ValueError,
    "no template \"" & name & "\" -- templates: " &
    allTemplates().mapIt(it.name).join(", "))


const compileCheckout = block:
  ## The absolute checkout path, captured while the tool compiles.
  ## currentSourcePath may be relative; the compiler runs in the checkout.
  ## generate.nim lives at <checkout>/tools/create/generate.nim.
  var p = currentSourcePath()
  if not p.startsWith("/"):
    p = getCurrentDir() / p
  p.parentDir.parentDir.parentDir

proc ellipseCheckout*(): string =
  ## The ellipse source tree to point generated projects at: `$ELLIPSE_DIR`
  ## when set, else the checkout this tool was built from (generate.nim
  ## lives in <checkout>/tools/create).
  result = getEnv("ELLIPSE_DIR")
  if result.len == 0:
    result = compileCheckout


proc validProjectName*(name: string): bool =
  ## A nimble-ish package name: a letter first, then letters, digits, - and _.
  if name.len == 0 or not name[0].isAlphaAscii:
    return false
  for c in name:
    if not (c.isAlphaAscii or c.isDigit or c == '_' or c == '-'):
      return false
  true


proc substitute(text, name, title, ellipseDir: string): string =
  text.replace("{{NAME}}", name)
      .replace("{{TITLE}}", title)
      .replace("{{ELLIPSE_DIR}}", ellipseDir)


proc generateProject*(tmpl: TemplateDef, name, targetDir: string): string =
  ## Writes the template's files into a new directory and returns its
  ## absolute path. Refuses a name that is not a package name, and a
  ## target that exists with anything in it. An empty `targetDir` means
  ## a directory named after the project in the current directory.
  if not validProjectName(name):
    raise newException(ValueError,
      "\"" & name & "\" is not a project name: a letter first, then " &
      "letters, digits, - and _")

  var dir = targetDir
  if dir.strip.len == 0:
    dir = name
  dir = expandTilde(dir).strip(leading = false, trailing = true, chars = {'/'})

  if fileExists(dir):
    raise newException(ValueError, dir & " is a file")
  if dirExists(dir) and toSeq(walkDir(dir)).len > 0:
    raise newException(ValueError, dir & " is not empty")

  let ellipseDir = ellipseCheckout()
  let title = name.replace("-", " ").replace("_", " ")
  createDir(dir)
  for f in tmpl.files:
    let target = substitute(f.target, name, title, ellipseDir)
    createDir(parentDir(dir / target))
    writeFile(dir / target, substitute(f.content, name, title, ellipseDir))
  absolutePath(dir)
