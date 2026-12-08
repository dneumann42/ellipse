# Creating projects with ellipse-create

`ellipse-create` makes a new ellipse project from a template. It installs
with the rest of ellipse (`make install`) and runs as `ellipse-create` on
your PATH.

## The window

Run it with no arguments:

    ellipse-create

A window asks for three things: a template, a project name, and a
directory (empty means a directory named after the project in the current
one). Create writes the files and tells you how to run the project. Run it
in a terminal instead with `--tui`.

## Templates

    ellipse-create --list

| name  | what you get |
|-------|--------------|
| empty | a minimal window: one heading, one line of text |
| ui    | a small ellipse_ui app: a counter with a button |
| 3d    | a 3D scene on the engine: a spinning cube over a floor |

## Headless

For scripts and one-liners, the same creation without a window:

    ellipse-create --template ui --name my-game ~/code/my-game

`--name` defaults to the directory's last path part, `--template` to
`empty`. It refuses a name that is not a package name (a letter first,
then letters, digits, `-` and `_`) and a target directory that exists with
anything in it.

## What a project looks like

    my-game/
      my-game.nimble    package file (name filled in)
      config.nims       --path to the ellipse checkout
      README.md         how to run it, where to go next
      src/main.nim      the app

`config.nims` names the ellipse checkout the tool was built from, or the
one `$ELLIPSE_DIR` named when the project was created. Edit it if you keep
ellipse elsewhere. The 3D template needs the engine's shaders built once
(`make shaders` in the checkout).

Run the new project:

    cd my-game && nim c -r src/main.nim

## Adding a template

Templates live in `tools/create/templates/<name>/` and are read into the
binary at compile time (`staticRead`), so nothing is needed on disk at
runtime. Add a directory with a `config.nims`, a `README.md`, a
`project.nimble` (written as `<name>.nimble`) and a `src/main.nim`; put
`{{NAME}}` where the project name goes, `{{TITLE}}` where a human-readable
title goes, and `{{ELLIPSE_DIR}}` where the checkout path goes. Then list
the files in a new `TemplateDef` in `tools/create/generate.nim`.
