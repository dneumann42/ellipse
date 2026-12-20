# playground

A pure Nim ellipse application: a small hotload-ready demo built
from modern widget macros (block-form Row/Column, Section panels,
bound fields, emits/event handlers).

Tabs showcase the counter, typography controls and a spread of input
widgets (Switch, ComboBox, ColorPicker, IconButton) wired to shared
Watched state in src/playground/state.nim.

## Run

```sh
nimble run
```

## Build

```sh
nim c -d:release -o:bin/playground src/playground.nim
./bin/playground
```

## Hotload

Watch the sources and open the app in the streaming dumb client; saving a
file rebuilds it and reloads it in place (needs the sibling ../ellipse
checkout for the dumb client sources):

```sh
nimble hotload
```
