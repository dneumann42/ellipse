## Playground views: modern widget-macro style throughout -
## bare layout expressions (the macro wraps them in gui.build),
## block-form Row/Column, bound() fields, emits/event handlers
## at call sites, Section panels.

import ellipse/ui/widgets
import ./state

export state

widget CountBadge(p: Playground) -> WidgetNode {.category = "display", Region.}:
  watches p.count
  Badge("count " & $p.count.value)

widget StepRow(p: var Playground) -> WidgetNode {.category = "input", Region.}:
  watches p.stepSize
  let stepSlider = p.stepSize.bound(v):
    Slider(widgetId("pg/step"), "pg/step", v, 1.0, 10.0, 1.0,
      width = 280'px)
  Labeled("Step", stepSlider)

widget CounterPane(p: var Playground) -> WidgetNode {.category = "pages", Region.}:
  watches p.count, p.stepSize, p.enabled
  var minus, plus, reset = false
  let decButton = Button(widgetId("pg/dec"), "- Decrease",
      enabled = p.enabled.value):
    event Pressed:
      minus = true
  let incButton = Button(widgetId("pg/inc"), "+ Increase",
      enabled = p.enabled.value):
    event Pressed:
      plus = true
  let resetButton = Button(widgetId("pg/reset"), "Reset",
      enabled = p.enabled.value):
    event Pressed:
      reset = true
  if plus:
    p.incByStep()
  if minus:
    p.decByStep()
  if reset:
    p.resetCount()
  let buttons = currentUi().gui.build:
    Row(gap = 12'px, align = AlignCenter):
      insert decButton
      insert incButton
      insert resetButton
      insert CountBadge(p)
  Section("Counter"):
    StatCard("Count", $p.count.value,
      hint = "step " & $p.stepSize.value)
    buttons
    StepRow(p)

widget TypographyPane(p: var Playground) -> WidgetNode {.category = "pages", Region.}:
  watches p.word, p.headlineSize, p.showScale
  let wordField = p.word.bound(v):
    TextField(widgetId("pg/word"), v, "Type something...", width = 360)
  let sizeSlider = p.headlineSize.bound(v):
    Slider(widgetId("pg/size"), "pg/size", v, 36.0, 140.0, 2.0,
      width = 280'px)
  let showCheckbox = p.showScale.bound(v):
    Checkbox(widgetId("pg/show-scale"), "Show type scale", v)
  var scaleNode = WidgetNode()
  if p.showScale.value:
    scaleNode = currentUi().gui.build:
      Column(gap = 4'px, align = AlignStart):
        Label(p.word.value, size = 12, muted = true, height = 18)
        Label(p.word.value, size = 18, height = 26)
        Label(p.word.value, size = 28, height = 38)
        Label(p.word.value, size = 44, height = 56)
        Label(p.word.value, size = 68, height = 84)
  Section("Typography"):
    Labeled("Word", wordField)
    Labeled("Headline size", sizeSlider)
    showCheckbox
    Label(p.word.value, size = float32(p.headlineSize.value),
      height = float32(p.headlineSize.value) + 16)
    scaleNode

widget WidgetsPane(p: var Playground) -> WidgetNode {.category = "pages", Region.}:
  watches p.enabled, p.starred, p.accent, p.pickColor, p.palette
  var starHit = false
  var starBtn = IconButton(widgetId("pg/star"), iconStar):
    event Pressed:
      starHit = true
  starBtn = starBtn.tip("Star this playground")
  if starHit:
    p.toggleStar()
  let enabledSwitch = p.enabled.bound(v):
    Switch(widgetId("pg/enabled"), "Counter enabled", v)
  let accentCombo = p.accent.bound(index):
    ComboBox(widgetId("pg/accent"), "pg/accent", accentNames, index,
      width = 220)
  let swatch = currentUi().gui.build:
    box(WidgetId(), width = px(160), height = px(36)):
      fill(accentColor(p))
  let starRow = currentUi().gui.build:
    Row(gap = 4'px, align = AlignCenter):
      insert starBtn
      insert Label(if p.starred.value: "Starred" else: "Not starred",
        muted = true)
  let picker = p.pickColor.bound(ink):
    p.palette.bound(pal):
      ColorPicker("pg/picker", ink, pal, pickerWidth = 300)
  Section("Widgets"):
    enabledSwitch
    Labeled("Accent", accentCombo)
    swatch
    starRow
    picker

widget PlaygroundApp(p: var Playground) -> WidgetNode {.category = "pages", Region.}:
  watches p.tab
  if theme != darkWidgets():
    theme = darkWidgets()
  let tabs = p.tab.bound(v):
    TabStrip("pg/tabs", tabNames, v)
  var pane: WidgetNode
  case p.tab.value
  of 0:
    pane = CounterPane(p)
  of 1:
    pane = TypographyPane(p)
  else:
    pane = WidgetsPane(p)
  Column(gap = 18'px, padding = 36'px):
    Row(gap = 12'px, align = AlignCenter):
      Label("ELLIPSE PLAYGROUND", size = 26, height = 40)
      Badge("hotload")
      CountBadge(p)
    tabs
    pane
