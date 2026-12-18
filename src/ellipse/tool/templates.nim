import std/strutils

const
  nimCounterMain* = """import ellipse/applications
import ellipse/ui/widgets

type CounterState = object
  count: Watched[int]

proc initCounterState(): CounterState =
  CounterState(count: watched(0))

widget CounterView(ui: var WidgetUi, state: var CounterState) -> WidgetNode:
  watches state.count
  var minus = false
  var plus = false
  let decrement = Button(widgetId("counter/minus"), ui, "-", width = 44'px):
    event Pressed:
      minus = true
  let increment = Button(widgetId("counter/plus"), ui, "+", width = 44'px):
    event Pressed:
      plus = true
  if minus:
    state.count := state.count.value - 1
  if plus:
    state.count := state.count.value + 1
  ui.gui.build:
    row(gap = 10'px, align = AlignCenter):
      Label(ui, $state.count.value, size = 40'f32, height = 54'f32)
      decrement
      increment

plugin App:
  var counter = initCounterState()

  proc load(app: var Application) =
    discard app.setWindowTitle("__NAME__")

  proc draw(ui: var WidgetUi, root: var WidgetNode, counter: var CounterState) =
    root = ui.gui.build:
      column(gap = 12'px, padding = 20'px):
        Label(ui, "__NAME__", size = 26, height = 40)
        CounterView(ui, counter)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "__NAME__",
    title: "__NAME__", size: vec2(640, 420)))
"""

  nimBlankMain* = """import ellipse/applications
import ellipse/ui/widgets

widget BlankView(ui: var WidgetUi) -> WidgetNode:
  ui.gui.build:
    column(gap = 12'px, padding = 20'px):
      Label(ui, "__NAME__", size = 26, height = 40)
      Label(ui, "A blank ellipse application. Build something beautiful.",
            size = 16, muted = true)

plugin App:
  proc load(app: var Application) =
    discard app.setWindowTitle("__NAME__")

  proc draw(ui: var WidgetUi, root: var WidgetNode) =
    root = ui.gui.build:
      BlankView(ui)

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
author        = ""
description   = "__NAME__"
license       = "LGPL-3.0-or-later"

# Dependencies

requires "nim >= 2.4.3"
requires "https://github.com/dneumann42/ellipse"

task run, "Build and run __NAME__":
  exec "nim c -r -d:release -o:bin/__NAME__ main.nim"
"""
  result = result.renderTemplate(name)

proc nimReadmeSource*(name: string): string =
  result = """# __NAME__

A pure Nim ellipse application.

## Run

```sh
nimble run
```

## Build

```sh
nim c -d:release -o:bin/__NAME__ main.nim
```
"""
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
owl -r main.owl
```
"""
  result = result.renderTemplate(name)
