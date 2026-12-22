import std/strutils
import ./projects

const
  nimCounterMain* = """import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

type CounterState = object
  count: Watched[int]

proc initCounterState(): CounterState =
  CounterState(count: watched(0))

widget CounterView(state: var CounterState) -> WidgetNode {.Region.}:
  watches state.count
  var minus = false
  var plus = false
  let decrement = Button(widgetId("counter/minus"), "-", width = 44'px):
    event Pressed:
      minus = true
  let increment = Button(widgetId("counter/plus"), "+", width = 44'px):
    event Pressed:
      plus = true
  if minus:
    state.count := state.count.value - 1
  if plus:
    state.count := state.count.value + 1
  currentUi().gui.build:
    row(gap = 10'px, align = AlignCenter):
      Label( $state.count.value, size = 40'f32, height = 54'f32)
      decrement
      increment

plugin App:
  var counter = initCounterState()

  proc load(app: var Application) =
    discard app.setWindowTitle("__NAME__")

  proc buildUi(ui: var WidgetUi, root: var WidgetNode, counter: var CounterState) =
    root = ui.build:
      column(gap = 12'px, padding = 20'px):
        Label( "__NAME__", size = 26, height = 40)
        CounterView( counter)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "__NAME__",
    title: "__NAME__", size: vec2(640, 420)))
"""

  nimBlankMain* = """import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

type
  Position = object
    x, y: float
  Health = object
    hp: int

widget BlankView(count: int) -> WidgetNode {.Region.}:
  currentUi().gui.build:
    column(gap = 12'px, padding = 20'px):
      Label( "__NAME__", size = 26, height = 40)
      Label( "A blank ellipse application. Build something beautiful.",
            size = 16, muted = true)
      Label( "ecs entities: " & $count, size = 16, muted = true)

plugin App:
  ## world/catalog/spawner states and the ECS itself come from
  ## ellipse/applications with no extra imports or registration:
  ## define archetypes and spawn in load, query in buildUi/update.
  proc load(app: var Application, catalog: var ArchetypeCatalog,
            spawner: var Spawner) =
    discard app.setWindowTitle("__NAME__")
    catalog.define("enemy") do (b):
      b.add(Position(x: 0, y: 0))
      b.add(Health(hp: 30))
      b.tag("hostile")
    discard spawner.spawn("enemy")
    discard spawner.spawn("enemy") do (b):
      b.set(Health(hp: 99))

  proc buildUi(ui: var WidgetUi, root: var WidgetNode, world: World) =
    root = ui.build:
      BlankView(world.view(Health).len)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "__NAME__",
    title: "__NAME__", size: vec2(640, 420)))
"""

  owlCounterMain* = """require ellipse
use ellipse.Ellipse import [
    ellipse-run activated button checkbox column label px row slider
    text-field
]

count  := &+ 0
name   := &+ ""
agree  := &+ false
volume := &+ 0.5

fun screen {
    (column {
        gap     : px 8
        padding : px 12
        label "__NAME__" (size : 24)
        (row {
            gap : px 8, button "dec" "-"
            label "count: \(@ count)"
            button "inc" "+"
        })
        when (activated "inc") { count = + (@ count) 1 }
        when (activated "dec") { count = - (@ count) 1 }
        text-field "name" name (placeholder : "Your name")
        checkbox "agree" "I agree" agree
        slider "volume" volume
        label "name=\(@ name) agree=\(@ agree) volume=\(@ volume)"
    })
}

ellipse-run "__NAME__" 640 420 screen (app-id : "__NAME__")
"""

  owlBlankMain* = """require ellipse
use ellipse.Ellipse import [
    ellipse-run column label px
]

fun screen {
    (column {
        gap     : px 8
        padding : px 12
        label "__NAME__" (size : 24)
        label "A blank ellipse owl application. Build something beautiful."
    })
}

ellipse-run "__NAME__" 640 420 screen (app-id : "__NAME__")
"""

proc renderTemplate*(source: string; name: string): string =
  source.replace("__NAME__", name)

proc nimbleSource*(name: string): string =
  result = """# Package

version       = "0.1.0"
author        = "Your Name"
description   = "__NAME__"
license       = "LGPL-3.0-or-later"
srcDir        = "src"
binDir        = "bin"
bin           = @["__MODULE__"]

# Dependencies

requires "nim >= 2.4.4"
# ellipse is wired in by config.nims from the sibling ../ellipse
# checkout; there is no published ellipse release to require yet.

task run, "Build and run __NAME__":
  exec "nim c -r -d:release -o:bin/__NAME__ src/__MODULE__.nim"

task hotload, "Watch sources, rebuild the headless __NAME__ on save, keep the dumb client open":
  exec "mkdir -p bin && nim c --incremental:on -d:release -o:bin/streamClient ../ellipse/src/ellipse/streaming/dumbClient.nim && bin/streamClient --hotload . --main src/__MODULE__.nim --socket bin/.hotload.sock --size 640x420@1"
"""
  result = result.replace("__MODULE__", moduleNameFor(name))
  result = result.renderTemplate(name)

proc nimConfigSource*(ellipseFallback = ""): string =
  ## Generated config.nims: prefer the sibling ../ellipse checkout (the
  ## Workspace2 layout) via its nimble.paths + src, with local nifkit /
  ## niftree checkouts like ellipse's own config.nims. Falls back to
  ## nimble-installed paths when no sibling checkout is present.
  result = """# begin Nimble config (version 2)
when withDir(thisDir(), system.fileExists("nimble.paths")):
  include "nimble.paths"
# end Nimble config

let siblingEllipse = thisDir() & "/../ellipse"
"""
  if ellipseFallback.len == 0:
    result.add "let ellipseRoot = siblingEllipse\n"
  else:
    result.add "let ellipseRoot = if dirExists(siblingEllipse & \"/src\"): siblingEllipse\n" &
      "                  else: " & ellipseFallback.escape & "\n"
  result.add """
let ellipseSource = ellipseRoot & "/src"
if dirExists(ellipseSource):
  when withDir(thisDir(), system.fileExists("../ellipse/nimble.paths")):
    include "../ellipse/nimble.paths"
"""
  if ellipseFallback.len > 0:
    let paths = (ellipseFallback & "/nimble.paths").escape
    result.add "  if ellipseRoot != siblingEllipse:\n" &
      "    when system.fileExists(" & paths & "):\n" &
      "      include " & paths & "\n"
  result.add """
  let localNifkit = ellipseRoot & "/../nifkit/src"
  if dirExists(localNifkit):
    switch("path", localNifkit)
  let localNiftree = ellipseRoot & "/../niftree/src"
  if dirExists(localNiftree):
    switch("path", localNiftree)
  else:
    switch("path", ellipseRoot & "/third_party/niftree/src")
  let localPlugnim = ellipseRoot & "/../plugnim/src"
  if dirExists(localPlugnim):
    switch("path", localPlugnim)
  # Add this last so Nim searches it ahead of dependency paths.
  switch("path", ellipseSource)
"""

proc nimReadmeSource*(name: string): string =
  result = """# __NAME__

A pure Nim ellipse application.

## Run

```sh
nimble run
```

## Build

```sh
nim c -d:release -o:bin/__NAME__ src/__MODULE__.nim
./bin/__NAME__
```

## Hotload

Watch the sources and open the app in the streaming dumb client; saving a
file rebuilds it and reloads it in place (needs the sibling ../ellipse
checkout for the dumb client sources):

```sh
nimble hotload
```
"""
  result = result.replace("__MODULE__", moduleNameFor(name))
  result = result.renderTemplate(name)

proc owlReadmeSource*(name: string): string =
  result = """# __NAME__

An ellipse application written in Owl.

## Run

The ellipse Owl modules and the Owl C ABI library must be built once,
from the ellipse checkout:

```sh
nimble owlLib
nimble owlInstall
```

Then run the project with the owl binary:

```sh
owl -r src/__MODULE__.owl
```
"""
  result = result.replace("__MODULE__", moduleNameFor(name))
  result = result.renderTemplate(name)
