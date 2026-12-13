import std/[math, strformat, strutils, times]
import ../ui/widgets
import ../applications
import ./state

export state

proc action(ui: var WidgetUi; id: WidgetId; label: string; fired: var bool;
            selected = false; width = Length()): WidgetNode =
  var hit = false
  result = Button(id, ui, label, selected = selected, width = width):
    event Pressed:
      hit = true
  if hit: fired = true

proc link(ui: var WidgetUi; id: WidgetId; label: string; fired: var bool): WidgetNode =
  var hit = false
  result = TextLink(id, ui, label):
    event Pressed:
      hit = true
  if hit: fired = true

proc iconAction(ui: var WidgetUi; g: var Gallery; id: WidgetId;
                glyph: IconGlyph; label: string; shortcut = ""): WidgetNode =
  var hit = false
  result = IconButton(id, ui, glyph):
    event Pressed:
      hit = true
  result = result.tip(ui, label, shortcut = shortcut)
  if hit: g.note(label & " icon pressed")

proc hint(ui: var WidgetUi; text: string): WidgetNode =
  Label(ui, text, size = 14, muted = true, height = 22)

widget CountBadge(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.count
  Badge(ui, "count " & $g.count.value)

widget OrderBadge(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.order
  let units = orderUnits(g.order.value)
  Badge(ui, $units & (if units == 1: " unit" else: " units") & " ordered")

widget TeamBadge(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.members
  let count = g.members.value.len
  Badge(ui, $count & (if count == 1: " team member" else: " team members"))

widget HeaderClock(ui: var WidgetUi) -> WidgetNode:
  ui.island(widgetId("gallery/clock"), every(initDuration(seconds = 1), wall = true)):
    Label(ui, now().format("HH:mm:ss"), size = 18, muted = true)

widget ThemePicker(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.themeIndex
  let before = g.themeIndex.value
  result = g.themeIndex.bound(index):
    ComboBox(widgetId("gallery/theme"), ui, "gallery/theme", themeNames, index, width = 190)
  if g.themeIndex.value != before:
    g.note("Theme set to " & themeNames[g.themeIndex.value])

widget Header(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ui.gui.build:
    row(gap = 12'px, align = AlignCenter):
      Label(ui, "Widget Gallery", size = 26, height = 40)
      CountBadge(ui, g)
      OrderBadge(ui, g)
      TeamBadge(ui, g)
      HeaderClock(ui)
      ThemePicker(ui, g)

widget Sidebar(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.page
  var items: seq[WidgetNode]
  var picked = -1
  for page in Page:
    var fired = false
    items.add ui.action(childId("gallery/nav", $ord(page)), pageNames[ord(page)], fired,
      selected = g.page.value == page, width = 170'px)
    if fired: picked = ord(page)
  if picked >= 0 and Page(picked) != g.page.value:
    g.page := Page(picked)
  items.add ui.hint("F12 shows what runs.")
  column(items, gap = 6'px, width = 180'px)

widget CountStat(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.count
  StatCard(ui, "Count", $g.count.value, "Controls page, Ctrl+= and Ctrl+-")

widget OrderStat(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.order
  StatCard(ui, "Ordered", $orderUnits(g.order.value), $g.order.value.len & (if g.order.value.len == 1: " line" else: " lines") & " on the Data page")

widget TeamStat(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.members
  var cost = 0.0
  for member in g.members.value: cost += member.rate * float(member.hours)
  StatCard(ui, "Team", $g.members.value.len, "$" & $int(round(cost)) & " per week")

widget RendererStat(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.backend, g.modules
  var count = 0
  for module in g.modules.value: inc count
  StatCard(ui, "Renderer", backendNames[g.backend.value], $count & " modules enabled")

widget ActivityLog(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.activity
  var lines: seq[WidgetNode]
  for entry in g.activity.value:
    lines.add Label(ui, entry, size = 14, height = 22)
  Section(ui, "Activity", lines)

widget OverviewPage(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ui.gui.build:
    column(gap = 12'px):
      ui.hint("Every value on this page lives on another page. Each card watches only")
      ui.hint("its own fields, so a change re-runs exactly the cards that show it.")
      row(gap = 12'px):
        CountStat(ui, g)
        OrderStat(ui, g)
        TeamStat(ui, g)
        RendererStat(ui, g)
      ActivityLog(ui, g)

widget VsyncToggle(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.vsync
  let before = g.vsync.value
  result = g.vsync.bound(on):
    Checkbox(widgetId("controls/vsync"), ui, "VSync", on)
  if g.vsync.value != before: g.note("VSync " & (if g.vsync.value: "on" else: "off"))

widget WifiSwitch(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.wifi
  let before = g.wifi.value
  result = g.wifi.bound(on):
    Switch(widgetId("controls/wifi"), ui, "Wi-Fi", on)
  if g.wifi.value != before: g.note("Wi-Fi " & (if g.wifi.value: "on" else: "off"))

widget ConnectionBadge(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.vsync, g.wifi
  Badge(ui, (if g.vsync.value: "vsync" else: "no vsync") & " · " &
    (if g.wifi.value: "online" else: "offline"))

widget Counter(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.count, g.largeCount
  var minus, plus, reset = false
  let large = g.largeCount.value
  let shown = Label(ui, $g.count.value, size = if large: 56'f32 else: 32'f32,
                    height = if large: 70'f32 else: 46'f32)
  let decrement = ui.action(widgetId("counter/minus"), "−", minus, width = 44'px)
  let increment = ui.action(widgetId("counter/plus"), "+", plus, selected = true, width = 44'px)
  let clear = ui.link(widgetId("counter/reset"), "Reset", reset)
  if minus or plus:
    g.count := g.count.value + (if plus: 1 else: -1)
    g.note("Count changed to " & $g.count.value)
  if reset and g.count.value != 0:
    g.count := 0
    g.note("Count reset")
  ui.gui.build:
    row(gap = 10'px, align = AlignCenter):
      shown
      decrement
      increment
      clear

widget LargeCountToggle(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.largeCount
  g.largeCount.bound(on):
    Checkbox(widgetId("counter/large"), ui, "Large digits", on)

widget BackendPicker(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.backend
  let before = g.backend.value
  let picker = g.backend.bound(index):
    ComboBox(widgetId("controls/backend"), ui, "controls/backend", backendNames, index)
  result = Labeled(ui, "Renderer backend", picker)
  if g.backend.value != before: g.note("Backend set to " & backendNames[g.backend.value])

widget ModulePicker(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.modules
  let picker = g.modules.bound(selection):
    MultiSelect(widgetId("controls/modules"), ui, "controls/modules", moduleNames, selection)
  Labeled(ui, "Engine modules", picker)

widget RendererSummary(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.backend, g.modules
  var names: seq[string]
  for module in g.modules.value: names.add moduleNames[module]
  ui.hint(backendNames[g.backend.value] & " with " &
    (if names.len == 0: "no modules" else: names.join(", ")))

widget QuantityField(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.quantity
  let field = g.quantity.bound(value):
    IntNumberField(ui, "controls/quantity", value, 1, 0, 99)
  Labeled(ui, "Quantity", field)

widget VolumeField(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.volume
  let field = g.volume.bound(value):
    row([Slider(widgetId("controls/volume/slider"), ui, "controls/volume/slider",
                value, 0.0, 1.0, 0.05).withSizing(grow = 1),
         NumberField(widgetId("controls/volume"), ui, "controls/volume",
                     value, 0.05, 0.0, 1.0)], gap = 8'px)
  Labeled(ui, "Volume", field)

widget AnimSpeedField(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.animSpeed
  let before = g.animSpeed.value
  let field = g.animSpeed.bound(speed):
    NumberField(widgetId("controls/animspeed"), ui, "controls/animspeed",
                speed, 0.25, 0.25, 4.0)
  if g.animSpeed.value != before:
    ui.gui.setAnimationSpeed(g.animSpeed.value.float32)
    g.note("Animation speed " & $g.animSpeed.value & "x")
  Labeled(ui, "Animation speed", field)

widget AnimDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.animOn, g.animSpeed
  ui.gui.setAnimationSpeed(g.animSpeed.value.float32)
  var on = g.animOn.value
  let boxId = widgetId("controls/anim/box")
  let x = ui.animFloat(widgetId("controls/anim/x"),
    if on: 250'f32 else: 6'f32, stiffness = 240, damping = 31, parent = boxId)
  let ink = ui.animColor(widgetId("controls/anim/ink"),
    if on: ui.theme.accent else: ui.theme.muted, parent = boxId)
  var fired = false
  let toggle = ui.action(widgetId("controls/anim/toggle"),
    if on: "Bounce back" else: "Bounce there", fired)
  if fired:
    on = not on
    g.animOn := on
  ui.gui.build:
    column(gap = 8'px):
      box(boxId, width = 300'px, height = 44'px, id = boxId):
        PaintCircle(fill: ink, area: localArea(rect(x, 8, 28, 28)))
      toggle

widget MixSummary(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.quantity, g.volume
  ui.hint(&"{g.quantity.value} × {g.volume.value:.2f} = {float(g.quantity.value) * g.volume.value:.2f}")

widget ControlsPage(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  let toggles = ui.gui.build:
    row(gap = 16'px, align = AlignCenter):
      VsyncToggle(ui, g)
      WifiSwitch(ui, g)
      ConnectionBadge(ui, g)
  let counter = ui.gui.build:
    row(gap = 24'px, align = AlignCenter):
      Counter(ui, g)
      LargeCountToggle(ui, g)
  let dropdowns = ui.gui.build:
    row(gap = 16'px, align = AlignStart):
      BackendPicker(ui, g)
      ModulePicker(ui, g)
  let numbers = ui.gui.build:
    row(gap = 16'px, align = AlignStart):
      QuantityField(ui, g)
      VolumeField(ui, g)
  let animation = ui.gui.build:
    row(gap = 16'px, align = AlignStart):
      AnimDemo(ui, g)
      AnimSpeedField(ui, g)
  let iconButtons = ui.gui.build:
    row(gap = 8'px, align = AlignCenter):
      iconAction(ui, g, widgetId("gallery/icons/save"), iconSave, "Save", "Ctrl+S")
      iconAction(ui, g, widgetId("gallery/icons/undo"), iconUndo, "Undo", "Ctrl+Z")
      iconAction(ui, g, widgetId("gallery/icons/redo"), iconRedo, "Redo", "Ctrl+Y")
      iconAction(ui, g, widgetId("gallery/icons/star"), iconStar, "Starred")
  let iconInline = Button(widgetId("gallery/icons/inline-save"), ui,
                          "Save " & iconSave)
  let iconSizes = ui.gui.build:
    row(gap = 16'px, align = AlignCenter):
      Icon(ui, iconHeart, size = 16)
      Icon(ui, iconHeart, size = 24)
      Icon(ui, iconHeart, size = 36)
  let tipButton = Button(widgetId("gallery/tip/save"), ui, "Save").tip(
    ui, "Save the world\nYour palette travels with the file.",
    shortcut = "Ctrl+S")
  let tipSwatch = ui.gui.build:
    box(widgetId("gallery/tip/swatch"), id = widgetId("gallery/tip/swatch"),
        width = 36'px, height = 28'px, shrink = 0):
      fill(ui.theme.danger, 4)
  ui.withTip(widgetId("gallery/tip/swatch")):
    column([Label(ui, "A swatch tip", size = 13, height = 21),
            Label(ui, "Any widget tree can be a tip.", size = 13,
                  height = 21, muted = true)], gap = 4'px)
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "Toggles"):
        toggles
      Section(ui, "Animation"):
        animation
        ui.hint("The dot springs and its colour lerps while the speed scales every animation (cursors included).")
      Section(ui, "Shared counter"):
        counter
        ui.hint("The header badge and the Overview card watch the same value.")
      Section(ui, "Dropdowns"):
        dropdowns
        RendererSummary(ui, g)
      Section(ui, "Numbers"):
        numbers
        MixSummary(ui, g)
      Section(ui, "Icons"):
        row([iconButtons, iconInline, iconSizes], gap = 24'px,
            align = AlignCenter)
        ui.hint("Lucide icons, vendored under ISC: inline in labels via & iconName, fitted into boxes by Icon and IconButton.")
      Section(ui, "Tooltips"):
        row([tipButton, tipSwatch], gap = 16'px, align = AlignCenter)
        ui.hint("Hover a control: text tips, shortcut chips and lazy widget trees.")

widget NameField(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.artistName
  let field = g.artistName.bound(text):
    TextField(widgetId("text/name"), ui, text, "Your name", width = 360)
  Labeled(ui, "Your name", field)

widget Greeting(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.artistName
  let name = g.artistName.value.strip
  Label(ui, if name.len == 0: "Who's there?" else: "Hello, " & name & "!", size = 24,
        height = 38)

widget NotesField(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.notes
  let field = g.notes.bound(text):
    MultilineField(widgetId("text/notes"), ui, text, "Leave a note...", width = 640,
                   rows = 4, maxLines = 8)
  Labeled(ui, "Notes", field)

widget NotesStats(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.notes
  let text = g.notes.value
  proc plural(count: int; word: string): string =
    $count & " " & word & (if count == 1: "" else: "s")
  ui.hint(plural(text.splitWhitespace.len, "word") & " · " & plural(text.countLines, "line") &
    " · " & plural(text.len, "byte"))

widget TreeDemoView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.treeInfo
  var nodes: seq[WidgetNode] = @[]
  if not g.tree.isNil:
    nodes.add TreeEditor(widgetId("text/tree"), ui, g.tree, width = 640,
                         height = 260)
    var info = cursorSummary(g.tree)
    if g.tree.message.len > 0:
      info &= "  ·  " & g.tree.message
    if info != g.treeInfo.value:
      g.treeInfo := info
  nodes.add ui.hint("Type anywhere: arrows and Ctrl-F/B/P/N move the caret " &
    "through the text; Ctrl+O opens a line above (pending until it parses), " &
    "Ctrl+Alt+U/D/N/P move over the nesting, Ctrl+K kills a subtree.")
  nodes.add ui.hint("Cursor: " & g.treeInfo.value)
  column(nodes, gap = 6'px)

widget TextPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "A field and the label that watches it"):
        NameField(ui, g)
        Greeting(ui, g)
      Section(ui, "Derived counts"):
        NotesField(ui, g)
        NotesStats(ui, g)
        ui.hint("Emacs keys work: Ctrl+A/E, Alt+B/F, Ctrl+K/U/W, Ctrl+Y.")
      Section(ui, "Tree editor (Markdown)"):
        TreeDemoView(ui, g)

widget FilterBar(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.filter, g.category
  let field = g.filter.bound(text):
    TextField(widgetId("data/filter"), ui, text, "Filter items", width = 260)
  let picker = g.category.bound(index):
    ComboBox(widgetId("data/category"), ui, "data/category", categoryNames, index, width = 200)
  ui.gui.build:
    row(gap = 10'px, align = AlignCenter):
      field
      picker

widget MatchCount(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.filter, g.category
  let shown = g.visibleItems(g.filter.value, g.category.value).len
  ui.hint(&"Showing {shown} of {g.inventory.len} items")

widget InventoryTable(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.filter, g.category, g.selected
  let visible = g.visibleItems(g.filter.value, g.category.value)
  var rows: seq[seq[string]]
  var position = -1
  for i, index in visible:
    let item = g.inventory[index]
    rows.add @[item.name, item.category, $item.units]
    if index == g.selected.value: position = i
  let picked = position
  var columns = @[TableColumn(title: "Item", width: 230, sortable: true),
                  TableColumn(title: "Category", width: 170, sortable: true),
                  TableColumn(title: "Units", width: 110, sortable: true)]
  result = g.sort.bound(sort):
    DataTable(ui, "data/inventory", columns, rows, sort, position, g.inventoryScroll,
              visibleRows = 7)
  if position != picked and position in 0 ..< visible.len:
    g.selected := visible[position]
    g.note("Selected " & g.inventory[visible[position]].name)

widget SelectionCard(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.selected
  if g.selected.value < 0:
    return Card(ui, "Selection", ui.hint("Pick a row to see it here."))
  let item = g.inventory[g.selected.value]
  var add = false
  let button = ui.action(widgetId("data/add"), "Add one to the order", add, selected = true)
  if add:
    g.order.change(lines):
      var found = false
      for line in lines.mitems:
        if line.item == g.selected.value:
          inc line.units
          found = true
      if not found: lines.add OrderLine(item: g.selected.value, units: 1)
    g.note("Ordered " & item.name)
  let details = ui.gui.build:
    column(gap = 8'px):
      ui.hint(item.category & " · " & $item.units & " in stock")
      button
  Card(ui, item.name, details)

widget OrderSummary(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.order
  var lines: seq[WidgetNode]
  for line in g.order.value:
    lines.add Label(ui, &"{line.units} × {g.inventory[line.item].name}", size = 14, height = 22)
  if lines.len == 0: lines.add ui.hint("Nothing ordered yet.")
  var clear = false
  if g.order.value.len > 0:
    lines.add ui.link(widgetId("data/clear"), "Clear the order", clear)
  if clear:
    g.order := newSeq[OrderLine]()
    g.note("Order cleared")
  Card(ui, &"Order · {orderUnits(g.order.value)} units", column(lines, gap = 2'px))

widget DataPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ui.gui.build:
    column(gap = 8'px):
      FilterBar(ui, g)
      MatchCount(ui, g)
      row(gap = 16'px, align = AlignStart):
        InventoryTable(ui, g)
        column(gap = 10'px, width = 300'px):
          SelectionCard(ui, g)
          OrderSummary(ui, g)

func signal(t: float): float32 =
  float32(0.5 + 0.28 * sin(t * 1.3) + 0.14 * sin(t * 3.7 + 1.0) + 0.06 * sin(t * 9.1))

widget Sparkline(ui: var WidgetUi) -> WidgetNode:
  ui.island(widgetId("live/sparkline"), every(initDuration(milliseconds = 250))):
    let t = epochTime()
    var points: seq[Vec2]
    for i in 0 ..< 48:
      let x = float32(i) / 47
      points.add vec2(x, 1 - signal(t - float(47 - i) * 0.25))
    let theme = ui.theme
    let latest = signal(t)
    let node = ui.gui.build:
      box(widgetId("live/sparkline/plot"), width = 420'px, height = 120'px,
          id = widgetId("live/sparkline/plot")):
        fill(theme.field)
        PaintPolyline(points: points, pathColor: theme.accent, pathThickness: 2,
                      area: insetArea(8, 8, 8, 8))
    ui.gui.build:
      column(gap = 4'px):
        Label(ui, "Load " & $int(round(latest * 100)) & "%", size = 20, height = 32)
        node

widget FrameTicker(ui: var WidgetUi) -> WidgetNode:
  ui.island(widgetId("live/ticker"), everyFrames(30)):
    Label(ui, &"Every 30 display ticks · frame {ui.frameIndex}", size = 16)

widget BigClock(ui: var WidgetUi) -> WidgetNode:
  ui.island(widgetId("live/clock"), every(initDuration(seconds = 1), wall = true)):
    Label(ui, now().format("HH:mm:ss"), size = 44, height = 60)

widget HoverCard(ui: var WidgetUi, key: string, title: string) -> WidgetNode:
  let id = widgetId(key)
  let hovered = ui.hovered(id)
  let theme = ui.theme
  ui.gui.build:
    box(id, id = id, width = 150'px, height = 90'px):
      fill(if hovered: theme.accent else: theme.field, 10)
      ui.textPaint(title, 18, if hovered: theme.onAccent else: theme.text)

widget LivePageView(ui: var WidgetUi) -> WidgetNode:
  let timers = ui.gui.build:
    row(gap = 24'px, align = AlignCenter):
      BigClock(ui)
      FrameTicker(ui)
  let cards = ui.gui.build:
    row(gap = 12'px):
      HoverCard(ui, "live/a", "Alpha")
      HoverCard(ui, "live/b", "Beta")
      HoverCard(ui, "live/c", "Gamma")
      HoverCard(ui, "live/d", "Delta")
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "Islands run alone"):
        timers
        ui.hint("The clock and ticker re-run on their own timers; nothing around them runs.")
      Section(ui, "Live data, four times a second"):
        Sparkline(ui)
      Section(ui, "Hover re-runs one card"):
        cards

widget MembersTable(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.members
  if g.members.value.len == 0:
    return ui.hint("Team members you add appear here.")
  var rows: seq[seq[string]]
  for member in g.members.value:
    rows.add @[member.name, member.email, roleNames[member.role], teamNames[member.team],
               $member.hours]
  var sort = TableSort()
  var selected = -1
  DataTable(ui, "team/members", [TableColumn(title: "Name", width: 170, sortable: true),
    TableColumn(title: "Email", width: 230), TableColumn(title: "Role", width: 160, sortable: true),
    TableColumn(title: "Team", width: 120, sortable: true),
    TableColumn(title: "Hours", width: 90, sortable: true)], rows, sort, selected,
    g.membersScroll, visibleRows = clamp(rows.len, 2, 6))

widget AnswerLine(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.answer
  ui.hint(if g.answer.value.len == 0: "Dialog answers appear here." else: "Last answer: " & g.answer.value)

widget DialogLaunchers(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  var member, alert, confirm, prompt, copy = false
  let buttons = ui.gui.build:
    row(gap = 8'px):
      ui.action(widgetId("team/add"), "Add team member...", member, selected = true)
      ui.action(widgetId("team/alert"), "Alert", alert)
      ui.action(widgetId("team/confirm"), "Confirm", confirm)
      ui.action(widgetId("team/prompt"), "Prompt", prompt)
      ui.action(widgetId("team/copy"), "Copy & toast", copy)
  if member:
    g.form.change(form): form.reset()
    g.dialog := MemberDialog
  if alert: g.dialog := AlertDialog
  if confirm: g.dialog := ConfirmDialog
  if prompt:
    g.folder := "Untitled"
    g.dialog := PromptDialog
  if copy:
    discard setClipboardText("Copied from the gallery")
    ui.toast("Copied to clipboard")
    g.note("Copied to the clipboard")
  buttons

widget TeamPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "Dialogs are state"):
        DialogLaunchers(ui, g)
        AnswerLine(ui, g)
        ui.hint("Each dialog is a watched value; the modal appears because a widget watches it.")
      Section(ui, "Team"):
        MembersTable(ui, g)

const
  symbolLines = ["✓ done   ✗ failed   ⚠ warning   ⚙ settings   ★ starred   ♥ liked",
    "← → ↑ ↓ ↔ ⇧ ⌘ ⌥ ⌫ ⏎   ▲ ▼ ◀ ▶ ▴ ▾ ● ○ ■ □ ◆ ◇",
    "× ÷ ± ≤ ≥ ≠ ≈ ∞ √ ∑ ∏ ∫ ∂ π µ Ω   ½ ¼ ¾ ‰ °",
    "€ £ ¥ ¢ ₿ ₹ ₽   “quotes” ‘single’ «guillemets» — en–dash … ellipsis",
    "Ελληνικά · Кириллица · Ünïcödé · ﬁ ligature · ☀ ☁ ☂ ☃ ♪ ♫ ✈ ✉ ✎"]
  rowKinds = ["Inbox", "Drafts", "Review", "Shipped", "Archive"]

widget ScrollReadout(ui: var WidgetUi, key: string) -> WidgetNode:
  ui.gui.runtime.note(ScrollRead, widgetId(key))
  let metrics = ui.gui.runtime.scrollMetrics(widgetId(key))
  ui.hint(&"Offset {int(metrics.offset)} of {int(max(0, metrics.content - metrics.page))} px · content {int(metrics.content)} px")

widget StarRow(ui: var WidgetUi, g: var Gallery, index: int) -> WidgetNode:
  watches g.stars[index]
  let starred = g.stars[index].value
  var toggle = false
  let id = widgetId("scroll/row/" & $index)
  let hovered = ui.hovered(id)
  let star = ui.action(widgetId("scroll/star/" & $index), if starred: "★" else: "☆", toggle,
    selected = starred, width = 44'px)
  if toggle:
    g.stars[index] := not starred
    g.note((if starred: "Unstarred row " else: "Starred row ") & $(index + 1))
  let theme = ui.theme
  let title = &"Row {index + 1} · {rowKinds[index mod rowKinds.len]}"
  let detail = (if starred: "★ starred" else: "○ not starred") & (if index mod 3 == 0: "  ⚠ needs review" else: "  ✓ ok")
  let text = ui.gui.build:
    box(id, id = id, width = 520'px, height = 44'px):
      fill(if hovered: theme.border else: theme.field, 8)
      ui.textPaint(title, 16, theme.text, insetArea(14, 0, 200, 0))
      ui.textPaint(detail, 14, if starred: theme.accent else: theme.muted, insetArea(260, 0, 10, 0))
  ui.gui.build:
    row(gap = 8'px, align = AlignCenter):
      text
      star

widget StarCount(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  var count = 0
  for star in g.stars:
    ui.watch(star)
    if star.value: inc count
  Badge(ui, &"★ {count} starred")

widget SymbolSampler(ui: var WidgetUi) -> WidgetNode:
  var lines: seq[WidgetNode]
  for line in symbolLines:
    lines.add Label(ui, line, size = 16, height = 28)
  for size in [11'f32, 13, 15, 18, 22, 28]:
    lines.add Label(ui, &"{int(size)} px · The quick brown fox ✓ 0123456789 → ★", size = size,
      height = size * 1.6 + 6)
  column(lines, gap = 2'px)

widget NestedList(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ui.scrollArea("scroll/nested", g.nestedScroll, 480, 180):
    var lines: seq[WidgetNode]
    for i in 0 ..< 30:
      lines.add Label(ui, &"Nested line {i + 1}  " & symbolLines[i mod symbolLines.len][0 ..< 24],
        size = 14, height = 26)
    column(lines, gap = 0'px, padding = 6'px)

widget ScrollContent(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  var rows: seq[WidgetNode]
  for index in 0 ..< g.stars.len:
    rows.add StarRow(ui, g, index)
  let starRows = column(rows, gap = 6'px)
  let toggles = ui.gui.build:
    row(gap = 16'px, align = AlignCenter):
      VsyncToggle(ui, g)
      WifiSwitch(ui, g)
      ConnectionBadge(ui, g)
  let pickers = ui.gui.build:
    row(gap = 16'px, align = AlignStart):
      BackendPicker(ui, g)
      QuantityField(ui, g)
  ui.gui.build:
    column(gap = 10'px, padding = 4'px):
      Section(ui, "Controls inside the scroll area"):
        toggles
        Counter(ui, g)
        pickers
        NameField(ui, g)
        ui.hint("The dropdown opens above the clip; hidden controls ignore the pointer.")
      Section(ui, "A table with its own scrollbar"):
        InventoryTable(ui, g)
      Section(ui, "A scroll area inside a scroll area"):
        NestedList(ui, g)
        ScrollReadout(ui, "scroll/nested")
      Section(ui, "Symbols and sizes"):
        SymbolSampler(ui)
      Section(ui, "Rows that each watch their own star"):
        starRows

widget ScrollPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  let header = ui.gui.build:
    row(gap = 12'px, align = AlignCenter):
      ScrollReadout(ui, "scroll/page")
      StarCount(ui, g)
  let area = ui.scrollArea("scroll/page", g.pageScroll, 820, 560):
    ScrollContent(ui, g)
  ui.gui.build:
    column(gap = 8'px):
      header
      area

widget ColorPreview(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.pickColor
  let ink = quantize8(g.pickColor.value)
  let theme = ui.theme
  let command = CustomDraw(
    signature: hash((int(ink.r * 255), int(ink.g * 255), int(ink.b * 255),
      int(ink.a * 255), theme.field.r, theme.border.r, theme.text.r)),
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.paintCheckerboard(bounds, theme.field, theme.border)
      let poly = @[vec2(bounds.x + 30, bounds.y + bounds.h - 24),
                   vec2(bounds.x + 120, bounds.y + 24),
                   vec2(bounds.x + 210, bounds.y + bounds.h - 24)]
      artist.fillPolygon(poly, ink)
      artist.strokePolygon(poly, theme.text, 2'f32)
      artist.fillCircle(circle(vec2(bounds.x + bounds.w - 80, bounds.y + 56),
                               30'f32), ink)
      artist.strokeCircle(circle(vec2(bounds.x + bounds.w - 80, bounds.y + 56),
                                 30'f32), theme.text, 2'f32))
  ui.gui.build:
    box(widgetId("color/preview"), id = widgetId("color/preview"),
        width = 420'px, height = 150'px, shrink = 0):
      command

widget ColorReadout(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.pickColor
  let ink = quantize8(g.pickColor.value)
  let okl = srgbToOklch(ink)
  let lum = relativeLuminance(ink)
  let vsWhite = 1.05'f32 / (lum + 0.05'f32)
  let vsBlack = (lum + 0.05'f32) / 0.05'f32
  let textInk = if vsWhite >= vsBlack: "white" else: "black"
  column([
    Label(ui, &"Hex {formatHex(ink)} - Oklch L {okl.l * 100:.1f}% C {okl.c:.3f} h {okl.h:.0f} deg"),
    ui.hint(&"Relative luminance {lum:.3f} - text on this color reads best in {textInk} (contrast {max(vsWhite, vsBlack):.1f}:1)")],
    gap = 2'px)

widget PaletteFileBar(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.palettePath
  let field = g.palettePath.bound(path):
    TextField(widgetId("color/palette-path"), ui, path, "Palette file", width = 280)
  var save, load = false
  let saveButton = ui.action(widgetId("color/palette-save"), "Save palette", save)
  let loadButton = ui.action(widgetId("color/palette-load"), "Load palette", load)
  if save:
    try:
      discard savePaletteToFile(g.palette.value, g.palettePath.value)
      g.note("Palette saved to " & g.palettePath.value)
    except IOError as error:
      g.note("Palette save failed: " & error.msg)
  if load:
    let (ok, loaded, error) = tryLoadPalette(g.palettePath.value)
    if ok:
      g.palette := loaded
      g.note("Palette loaded from " & g.palettePath.value)
    else:
      g.note("Palette load failed: " & error)
  row([field, saveButton, loadButton], gap = 8'px, align = AlignCenter)

widget ColorPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.pickColor, g.palette
  var ink = g.pickColor.value
  var pal = g.palette.value
  let picker = ColorPicker(ui, "color/picker", ink, pal)
  if ink != g.pickColor.value:
    g.pickColor := ink
  if pal != g.palette.value:
    g.palette := pal
  ui.scrollArea("color/page", g.colorScroll, 820, 560):
    ui.gui.build:
      column(gap = 10'px, padding = 4'px):
        Section(ui, "Color picker"):
          picker
          ui.hint("Win98 Paint layout: click a swatch to pick it, Alt+click stores the current color in that slot, Add color appends it.")
        ui.hint("The square is Saturation by Luminance (HSL) at the current hue: drag in the square for Sat/Lum, drag the rainbow strip for Hue -- or type Hue/Sat/Lum, Red/Green/Blue or Hex. Alpha keeps its slider.")
        Section(ui, "Preview"):
          ColorPreview(ui, g)
          ColorReadout(ui, g)
        Section(ui, "Palette file"):
          PaletteFileBar(ui, g)
          ui.hint("Plain text, one #RRGGBB per line (alpha as #RRGGBBAA). The default palette is PICO-8.")

widget PageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.page
  let page = case g.page.value
    of Overview: OverviewPage(ui, g)
    of Controls: ControlsPage(ui, g)
    of TextPage: TextPageView(ui, g)
    of DataPage: DataPageView(ui, g)
    of LivePage: LivePageView(ui)
    of TeamPage: TeamPageView(ui, g)
    of ScrollPage: ScrollPageView(ui, g)
    of ColorPage: ColorPageView(ui, g)
  ui.gui.build:
    column(grow = 1):
      page

proc closeDialog(g: var Gallery; answer: string) =
  g.dialog := NoDialog
  if answer.len > 0:
    g.answer := answer
    g.note(answer)

widget MemberEditor(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  g.form.bound(form): MemberFields(ui, form)

widget ActiveDialog(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.dialog, g.folder
  let kind = g.dialog.value
  if kind == NoDialog: return WidgetNode()
  var body, footer: seq[WidgetNode]
  var title = ""
  var accept, cancel, dismissed, other = false
  let enter = ui.input.hasKey(Enter)
  case kind
  of MemberDialog:
    title = "Add team member"
    body.add MemberEditor(ui, g)
    footer.add ui.action(widgetId("dialog/accept"), "Add member", accept, selected = true)
  of AlertDialog:
    title = "Build finished"
    body.add [Label(ui, "The build finished without warnings."), ui.hint("412 files, 3.1 s")]
    footer.add ui.action(widgetId("dialog/accept"), "OK", accept, selected = true)
  of ConfirmDialog:
    title = "Delete files"
    body.add Label(ui, "Delete the 3 selected files?")
    footer.add ui.action(widgetId("dialog/accept"), "Delete", accept, selected = true)
  of PromptDialog:
    title = "New folder"
    let field = g.folder.bound(text):
      TextField(widgetId("dialog/folder"), ui, text, width = 380)
    body.add Labeled(ui, "Name the new folder:", field)
    footer.add ui.action(widgetId("dialog/accept"), "Create", accept, selected = true)
    if enter and focused(widgetId("dialog/folder")): accept = true
  of NoDialog: discard
  if kind != AlertDialog:
    footer.insert(ui.action(widgetId("dialog/cancel"), "Cancel", cancel), 0)
  handleEvents:
    event DialogDismissed:
      dismissed = true
    discard Modal(ui, "gallery/dialog", title, body, footer,
                  width = if kind == MemberDialog: 760'f32 else: 460'f32)
  if accept:
    case kind
    of MemberDialog:
      var ok = false
      g.form.change(form):
        form.tried = true
        ok = form.validation().len == 0
      if ok:
        let draft = g.form.value.draft
        g.members.change(list): list.add draft
        g.closeDialog("Added " & draft.name)
    of AlertDialog: g.closeDialog("Alert acknowledged")
    of ConfirmDialog: g.closeDialog("Deleted 3 files")
    of PromptDialog: g.closeDialog("Created folder " & g.folder.value)
    of NoDialog: discard
  elif cancel or dismissed:
    g.closeDialog(if kind == ConfirmDialog: "Kept the files" else: "Cancelled")
  WidgetNode()

widget Shortcuts(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  for stroke in ui.input.keys:
    if stroke.ctrl and stroke.kind == Letter:
      case stroke.ch
      of '+', '=':
        g.count := g.count.value + 1
        g.note("Count changed to " & $g.count.value)
      of '-':
        g.count := g.count.value - 1
        g.note("Count changed to " & $g.count.value)
      else: discard
    if stroke.alt and stroke.kind == Letter and stroke.ch in {'1' .. '8'}:
      g.page := Page(ord(stroke.ch) - ord('1'))
  WidgetNode()

widget GalleryApp(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.themeIndex
  let theme = galleryTheme(g.themeIndex.value)
  if ui.theme != theme:
    ui.theme = theme
    ui.requestFrame()
  discard Shortcuts(ui, g)
  discard ActiveDialog(ui, g)
  ui.gui.build:
    column(gap = 16'px, padding = 20'px):
      Header(ui, g)
      row(gap = 20'px, grow = 1):
        Sidebar(ui, g)
        PageView(ui, g)
