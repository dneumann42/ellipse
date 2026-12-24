## Playground state: one Watched-backed object, like the gallery.
## Views watch the cells they display; pure ops live here so the
## headless test drives the same code paths as the buttons.

import ellipse/ui/widgets

type
  Playground* = object
    tab*: Watched[int]
    count*: Watched[int]
    word*: Watched[string]
    headlineSize*: Watched[float]
    stepSize*: Watched[float]
    showScale*: Watched[bool]
    enabled*: Watched[bool]
    starred*: Watched[bool]
    accent*: Watched[int]
    pickColor*: Watched[Color]
    palette*: Watched[Palette]

const
  TabNames* = ["Counter", "Typography", "Widgets"]
  AccentNames* = ["PICO-8 cyan", "PICO-8 blue", "PICO-8 green",
                  "PICO-8 yellow"]

proc initPlayground*(): Playground =
  Playground(tab: watched(0), count: watched(0),
    word: watched("hotload me"), headlineSize: watched(84.0),
    stepSize: watched(1.0), showScale: watched(true),
    enabled: watched(true), starred: watched(false),
    accent: watched(0), pickColor: watched(pico8Colors()[11]),
    palette: watched(pico8Palette()))

proc incByStep*(p: var Playground) =
  p.count := p.count.value + int(p.stepSize.value)

proc decByStep*(p: var Playground) =
  p.count := p.count.value - int(p.stepSize.value)

proc resetCount*(p: var Playground) =
  p.count := 0

proc toggleStar*(p: var Playground) =
  p.starred := not p.starred.value

proc accentColor*(p: Playground): Color =
  ## swatch color for the accent combo (PICO-8 indices)
  const Picks = [11, 9, 10, 4]
  let colors = pico8Colors()
  let idx = if p.accent.value in 0 ..< Picks.len: Picks[p.accent.value]
            else: 11
  colors[idx]
