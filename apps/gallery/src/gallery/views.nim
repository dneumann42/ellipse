import std/[math, strformat, strutils, tables, times]
import ellipse/ui/widgets
import ellipse/applications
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

const controlStates = [wsNormal, wsHovered, wsDepressed, wsFocused, wsDisabled]

func forcedControlState(index: int): Option[WidgetState] =
  if index in 0 .. high(controlStates): some(controlStates[index])
  else: none(WidgetState)

widget ControlStatePicker(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.controlState
  let before = g.controlState.value
  let picker = g.controlState.bound(index):
    ComboBox(widgetId("controls/state"), ui, "controls/state",
             controlStateNames, index)
  result = Labeled(ui, "Widget state", picker)
  if g.controlState.value != before:
    ui.gui.invalidateAll()
    g.note("Widget state: " & controlStateNames[g.controlState.value])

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

widget ExternalDialogToggle(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.externalDialogs
  g.externalDialogs.bound(enabled):
    Checkbox(widgetId("dialogs/external"), ui, "Open dialogs in a separate process", enabled)

widget DialogLaunchers(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  var member, alert, confirm, prompt, copy, decorated = false
  let buttons = ui.gui.build:
    row(gap = 8'px):
      ui.action(widgetId("team/add"), "Add team member...", member, selected = true)
      ui.action(widgetId("team/alert"), "Alert", alert)
      ui.action(widgetId("team/confirm"), "Confirm", confirm)
      ui.action(widgetId("team/prompt"), "Prompt", prompt)
      ui.action(widgetId("team/copy"), "Copy & toast", copy)
      ui.action(widgetId("team/decorated"), "Decorated...", decorated)
  if member:
    g.form.change(form): form.reset()
    g.dialog := MemberDialog
  if alert: g.dialog := AlertDialog
  if confirm: g.dialog := ConfirmDialog
  if prompt:
    g.folder := "Untitled"
    g.dialog := PromptDialog
  if decorated: g.dialog := DecoratedDialog
  if copy:
    discard setClipboardText("Copied from the gallery")
    ui.toast("Copied to clipboard")
    g.note("Copied to the clipboard")
  buttons

widget ButtonsDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  var saved, linked = false
  let saveBtn = ui.action(widgetId("controls/buttons/save"), "Save", saved)
  let selectedBtn = Button(widgetId("controls/buttons/selected"), ui,
                           "Selected", selected = true)
  let disabledBtn = Button(widgetId("controls/buttons/disabled"), ui,
                           "Disabled", enabled = false)
  let docLink = ui.link(widgetId("controls/buttons/link"), "Documentation", linked)
  let starBtn = IconButton(widgetId("controls/buttons/star"), ui, iconStar,
                           selected = true)
  let undoBtn = IconButton(widgetId("controls/buttons/undo-off"), ui, iconUndo,
                           enabled = false)
  if saved: g.note("Button: Save")
  if linked: g.note("Button: Documentation link")
  row([saveBtn, selectedBtn, disabledBtn, docLink, starBtn, undoBtn],
      gap = 10'px, align = AlignCenter)

widget TextEntryDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.controlText, g.controlNotes, g.controlNumber
  let field = g.controlText.bound(text):
    TextField(widgetId("controls/text"), ui, text, "Type here", width = 220)
  let notes = g.controlNotes.bound(text):
    MultilineField(widgetId("controls/notes"), ui, text, "Multi-line notes",
                   width = 260, rows = 3)
  let number = g.controlNumber.bound(value):
    NumberField(widgetId("controls/number"), ui, "controls/number", value,
                0.5, 0.0, 10.0, decimals = 1, width = 110)
  row([Labeled(ui, "Text", field), Labeled(ui, "Notes", notes),
       Labeled(ui, "Number", number)], gap = 16'px, align = AlignStart)

widget TabsDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.controlTab
  const names = ["Alpha", "Beta", "Gamma"]
  let tabs = g.controlTab.bound(index):
    TabStrip(ui, "controls/tabs", names, index)
  row([tabs, Label(ui, "selected: " & names[g.controlTab.value], muted = true)],
      gap = 12'px, align = AlignCenter)

widget MenuDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  var picked = ""
  var fileMenu, editMenu: WidgetNode
  handleEvents:
    event MenuPicked(e):
      picked = e.label
    fileMenu = MenuTree(ui, "controls/menu/file", "File",
      [menuItem("New", "Ctrl+N"), menuSeparator(),
       menuItem("Open", "Ctrl+O"), menuItem("Recent", enabled = false)])
    editMenu = MenuTree(ui, "controls/menu/edit", "Edit",
      [menuItem("Undo", "Ctrl+Z"),
       subMenu("More", [menuItem("Deep cut")])])
  if picked.len > 0: g.note("Menu: " & picked)
  row([fileMenu, editMenu], gap = 8'px, align = AlignCenter)

proc sortHeader(ui: var WidgetUi; id: WidgetId; title: string;
                width: var float32; sort: var TableSort;
                scroll: var ScrollPosition; column: int;
                leading: TableAdornerBody = nil;
                trailing: TableAdornerBody = nil;
                resizable = false; shift = 0'f32): WidgetNode =
  ## sortable header cell: a press toggles `sort` and jumps back to the
  ## first row, like the old DataTable headers did internally
  var pressed = false
  var cell: WidgetNode
  handleEvents:
    event Pressed:
      pressed = true
    cell = TableHeaderCell(id, ui, title, width,
      active = sort.active and sort.column == column,
      descending = sort.descending, resizable = resizable,
      leading = leading, trailing = trailing, shift = shift)
  if pressed:
    toggleTableSort(sort, column)
    scroll.offset = 0
  cell

proc plainHeader(ui: var WidgetUi; id: WidgetId; title: string;
                 width: var float32;
                 leading: TableAdornerBody = nil;
                 trailing: TableAdornerBody = nil;
                 resizable = false; shift = 0'f32): WidgetNode =
  TableHeaderCell(id, ui, title, width, sortable = false,
                  resizable = resizable, leading = leading,
                  trailing = trailing, shift = shift)

proc cellBody(rows: seq[seq[string]];
              order: seq[int]; selectedPos: int;
              rightAlignCol = -1): TableCellBody =
  ## <td> factory over string rows by display order (empty = identity);
  ## built inside each row's region so the row background paints
  ## underneath. missing values pad blank.
  result = proc(ui: var WidgetUi; row, col: int;
                shift, width: float32): WidgetNode {.closure.} =
    let orig = if order.len == rows.len: order[row] else: row
    let text = if col < rows[orig].len: rows[orig][col] else: ""
    TableCell(ui, width, text, selected = row == selectedPos, shift = shift,
      align = (if col == rightAlignCol: taRight else: taLeft))

proc displayPos(order: openArray[int]; original: int): int =
  ## where `original` (an index into the un-sorted rows) sits on screen
  for pos, idx in order:
    if idx == original: return pos
  -1

widget TableDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.tableSort, g.tableRow
  let rows = @[@["Ada", "92", "1.2 MB"], @["Babbage", "87", "3.4 MB"],
               @["Hopper", "98", "0.8 MB"], @["Turing", "90", "2.1 MB"]]
  let order = sortedTableOrder(rows, g.tableSort.value)
  var widths = @[150'f32, 90, 90]
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      if col == 0:
        result = gp[].tableSort.bound(sort):
          sortHeader(u, childId("controls/table", "header0"), "Name",
                     w, sort, gp[].tableScroll, 0, shift = shift)
      elif col == 1:
        result = gp[].tableSort.bound(sort):
          sortHeader(u, childId("controls/table", "header1"), "Score",
                     w, sort, gp[].tableScroll, 1, shift = shift)
      else:
        result = plainHeader(u, childId("controls/table", "header2"), "Size",
                             w, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table(ui, "controls/table", widths, rows.len, scrollX,
                  g.tableScroll,
                  selected = displayPos(order, g.tableRow.value),
                  visibleRows = 4, headerCell = headBody,
                  cell = cellBody(rows, order,
                                  displayPos(order, g.tableRow.value)))
  if pickedPos in 0 ..< order.len:
    g.tableRow := order[pickedPos]
    g.note("Table row: " & rows[order[pickedPos]][0])
  table

proc moveTreeNode(items: var seq[TreeNode]; nodeId: string; toIndex: int): bool =
  for i, item in items:
    if item.id == nodeId:
      let node = items[i]
      items.delete(i)
      items.insert(node, min(toIndex, items.len))
      return true
  for item in items.mitems:
    if moveTreeNode(item.children, nodeId, toIndex): return true
  false

widget TreeDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  var picked, reordered = ""
  var moveId = ""
  var moveTo = -1
  var tree: WidgetNode
  handleEvents:
    event TreePicked(e):
      picked = e.label
    event TreeReordered(e):
      reordered = e.nodeId
      moveId = e.nodeId
      moveTo = e.toIndex
    tree = Tree(widgetId("controls/tree"), ui, "controls/tree",
                g.controlTreeItems, g.controlTreeExpanded,
                g.controlTreeSelected, g.controlTreeScroll,
                proc(nodeId: string): bool {.closure.} = nodeId != "docs",
                g.controlTreeDrag, visibleRows = 5, width = 280)
  if moveId.len > 0: discard moveTreeNode(g.controlTreeItems, moveId, moveTo)
  if picked.len > 0: g.note("Tree: " & picked)
  if reordered.len > 0: g.note("Tree moved: " & reordered)
  tree

widget ColorDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.pickColor, g.palette
  let picker = g.pickColor.bound(ink):
    g.palette.bound(pal):
      ColorPicker(ui, "controls/picker", ink, pal, pickerWidth = 300)
  picker

widget ScrollListDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ScrollPanel(ui, "controls/scrolllist",
    ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta"],
    g.controlListScroll, visible = 4)

widget ControlsPage(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  # the picker itself stays unforced so it can always be operated
  let statePicker = ControlStatePicker(ui, g)
  ui.forcedState = forcedControlState(g.controlState.value)
  let buttons = ButtonsDemo(ui, g)
  let textEntry = TextEntryDemo(ui, g)
  let tabs = TabsDemo(ui, g)
  let menus = MenuDemo(ui, g)
  let table = TableDemo(ui, g)
  let tree = TreeDemo(ui, g)
  let color = ColorDemo(ui, g)
  let scrollList = ScrollListDemo(ui, g)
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
  ui.forcedState = none(WidgetState)
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "Widget state"):
        statePicker
        ui.hint("Forces every control below into the selected state. Pick Normal to use them for real.")
      Section(ui, "Buttons"):
        buttons
        ui.hint("Button, IconButton and TextLink, in their resting, selected and disabled forms. The Widget state picker above restyles all of them.")
      Section(ui, "Toggles"):
        toggles
      Section(ui, "Text entry"):
        textEntry
      Section(ui, "Animation"):
        animation
        ui.hint("The dot springs and its colour lerps while the speed scales every animation (cursors included).")
      Section(ui, "Shared counter"):
        counter
        ui.hint("The header badge and the Overview card watch the same value.")
      Section(ui, "Dropdowns"):
        dropdowns
        RendererSummary(ui, g)
      Section(ui, "Tabs and menus"):
        tabs
        menus
      Section(ui, "Numbers"):
        numbers
        MixSummary(ui, g)
      Section(ui, "Data table"):
        table
      Section(ui, "Tree"):
        tree
        ui.hint("Twisty toggles, arrows move, leaves drag to reorder.")
      Section(ui, "Color"):
        color
      Section(ui, "Scrolling list"):
        scrollList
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
  watches g.filter, g.category, g.selected, g.sort
  let visible = g.visibleItems(g.filter.value, g.category.value)
  var rows: seq[seq[string]]
  for index in visible:
    let item = g.inventory[index]
    rows.add @[item.name, item.category, $item.units]
  let order = sortedTableOrder(rows, g.sort.value)
  var origOrder: seq[int]
  for idx in order: origOrder.add visible[idx]
  var widths = @[230'f32, 170, 110]
  let selectedPos = displayPos(origOrder, g.selected.value)
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Item", "Category", "Units"]
      result = gp[].sort.bound(sort):
        sortHeader(u, childId("data/inventory", "header" & $col), titles[col],
                   w, sort, gp[].inventoryScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table(ui, "data/inventory", widths, rows.len, scrollX,
                  g.inventoryScroll, selected = selectedPos,
                  visibleRows = 7, headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 2))
  if pickedPos in 0 ..< origOrder.len and
      origOrder[pickedPos] != g.selected.value:
    g.selected := origOrder[pickedPos]
    g.note("Selected " & g.inventory[origOrder[pickedPos]].name)
  table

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
  watches g.members, g.membersSort, g.membersRow
  if g.members.value.len == 0:
    return ui.hint("Team members you add appear here.")
  var rows: seq[seq[string]]
  for member in g.members.value:
    rows.add @[member.name, member.email, roleNames[member.role], teamNames[member.team],
               $member.hours]
  let order = sortedTableOrder(rows, g.membersSort.value)
  var widths = @[170'f32, 230, 160, 120, 90]
  let selectedPos = displayPos(order, g.membersRow.value)
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Name", "Email", "Role", "Team", "Hours"]
      let headerId = childId("team/members", "header" & $col)
      if col == 1:
        result = plainHeader(u, headerId, titles[col], w, shift = shift)
      else:
        result = gp[].membersSort.bound(sort):
          sortHeader(u, headerId, titles[col], w, sort,
                     gp[].membersScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table(ui, "team/members", widths, rows.len, scrollX,
                  g.membersScroll, selected = selectedPos,
                  visibleRows = clamp(rows.len, 2, 6),
                  headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 4))
  if pickedPos in 0 ..< order.len:
    g.membersRow := order[pickedPos]
  table

widget AnswerLine(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.answer
  ui.hint(if g.answer.value.len == 0: "Dialog answers appear here." else: "Last answer: " & g.answer.value)

widget TeamPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "Team"):
        MembersTable(ui, g)
        ui.hint("Members are added through the Add team member dialog on the Dialogs page.")

func placementText(status: OverlayStatus): string =
  case status.placement
  of overlayInactive: ""
  of overlayPending: "Opening window…"
  of overlayPositioned: "Positioned on the requested monitor"
  of overlayLayerAnchored: "Anchored with Wayland layer-shell"
  of overlayCompositorPlaced, overlayFailed: status.detail
  of overlayClosed: "Window closed"

widget ExternalOverlaysDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  let monitors = g.overlayMonitors
  if monitors.len == 0: return ui.hint("No native overlay monitors are available.")
  g.overlayMonitor = clamp(g.overlayMonitor, 0, monitors.high)
  var labels: seq[string]
  for monitor in monitors: labels.add monitor.id
  let display = ComboBox(widgetId("overlays/monitor"), ui, "overlays/monitor", labels, g.overlayMonitor)
  let monitor = monitors[g.overlayMonitor]
  let status = ui.overlayStatus("overlays/popover")
  var dialog, anchorPressed, popoverPressed, popoverDone: bool
  let x = IntNumberField(ui, "overlays/x", g.overlayX, minimum = 0, maximum = monitor.width - 1)
  let y = IntNumberField(ui, "overlays/y", g.overlayY, minimum = 0, maximum = monitor.height - 1)
  let dialogButton = ui.action(widgetId("overlays/open-dialog"), "Open dialog", dialog)
  let anchorButton = ui.action(widgetId("overlays/open-anchor"), "Open anchored popover", anchorPressed)
  let popoverButton = ui.action(widgetId("overlays/open-popover"), "Open popover at X/Y", popoverPressed)
  if dialog:
    # The message box has its own key, so report placement via its callback.
    let feedback = g.overlayFeedback
    let onStatus = proc(status: OverlayStatus) =
      if feedback != nil: feedback[] = status
    ui.alert("This dialog is running in a separate process.",
      title = "External dialog", presentation = externalOverlay(onStatus))
  if anchorPressed or popoverPressed:
    g.overlayPopover = not g.overlayPopover or g.overlayPopoverAtAnchor != anchorPressed
    g.overlayPopoverAtAnchor = anchorPressed
  elif g.overlayPopover and ui.pressedOutside(widgetId("overlays/popover"),
      widgetId("overlays/open-popover"), widgetId("overlays/open-anchor")) and
      status.placement != overlayFailed:
    g.overlayPopover = false
  if g.overlayPopover:
    let close = ui.action(widgetId("overlays/close-popover"), "Close popover", popoverDone)
    if popoverDone: g.overlayPopover = false
    else:
      let anchor = if g.overlayPopoverAtAnchor: "overlays/open-anchor" else: "overlays/open-popover"
      let presentation = if g.overlayPopoverAtAnchor: externalOverlay()
                         else: externalOverlay(monitor.id, int32(g.overlayX), int32(g.overlayY))
      ui.popover(widgetId("overlays/popover"), widgetId(anchor), close,
        title = "External popover", presentation = presentation)
  let units = if monitor.units == overlayLogicalCoordinates: "logical coordinates" else: "physical pixels"
  var controls = @[display, row([Labeled(ui, "X", x), Labeled(ui, "Y", y)], gap = 8'px),
    row([dialogButton, anchorButton, popoverButton], gap = 8'px), ui.hint(units)]
  if status.placement != overlayInactive: controls.add ui.hint(placementText(status))
  if g.overlayFeedback != nil and g.overlayFeedback[].placement != overlayInactive:
    controls.add ui.hint(placementText(g.overlayFeedback[]))
  column(controls, gap = 6'px)

proc dockLines(ui: var WidgetUi; lines: openArray[string]): WidgetNode =
  var nodes: seq[WidgetNode] = @[]
  for line in lines:
    nodes.add Label(ui, line, size = 15, height = 24)
  column(nodes, gap = 2'px, padding = 4'px)

widget DockLogLines(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.activity
  dockLines(ui, g.activity.value)

proc dockBodyBox(ui: var WidgetUi; label: string): WidgetNode =
  let wid = widgetId("dockdemo/body/" & label)
  ui.gui.build:
    box(wid, id = wid, width = 200'px, height = 80'px):
      fill(ui.theme.field, 6)
      ui.textPaint(label, 15, ui.theme.text)

widget DockDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  var galleryCopy = g
  var resetHit = false
  let resetBtn = ui.action(widgetId("dockdemo/reset"), "Reset dock", resetHit)
  if resetHit:
    resetDock(ui, "gallery-dock")
    g.note("Dock reset")
  var dockNode: WidgetNode
  var closedId, undockedId, dockedId: string
  var dockedZone = dzCenter
  handleEvents:
    event DockPaneClosed(e):
      closedId = e.id
    event DockPaneUndocked(e):
      undockedId = e.id
    event DockPaneDocked(e):
      dockedId = e.id
      dockedZone = e.zone
    dockNode = Dock(ui, "gallery-dock", gap = 8'px, radius = 12'f32):
      left "explorer", "Explorer", 240'px:
        dockBodyBox(ui, "Explorer body")
      right "inspector", "Inspector", 260'px, radius = 0:
        dockBodyBox(ui, "Inspector body")
      bottom "log", "Log", 150'px:
        DockLogLines(ui, galleryCopy)
      center "canvas", "Canvas":
        dockBodyBox(ui, "Canvas body")
      center "preview", "Preview":
        dockBodyBox(ui, "Preview body")
  if closedId.len > 0:
    g.note("Dock pane closed: " & closedId)
  if undockedId.len > 0:
    g.note("Undocked pane into its own window: " & undockedId)
  if dockedId.len > 0:
    g.note("Redocked " & dockedId & " to " & $dockedZone)
  ui.gui.build:
    column(gap = 8'px):
      resetBtn
      column([dockNode], height = 470'px)
widget DockPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  ui.gui.build:
    column(gap = 10'px):
      ui.hint("Five zones, draggable splitters, tabbed center panes.")
      ui.hint("Undock a pane into its own window, then redock it as a tab or by replacing a pane.")
      DockDemo(ui, g)
      ui.hint("Replace closes the displaced pane. External minimize: Sway scratchpad. In-app: restore pill.")
widget DialogsPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  let tail = ui.gui.build:
    box(widgetId("dialogs/tail"), id = widgetId("dialogs/tail"),
        width = 520'px, height = 120'px, shrink = 0):
      fill(ui.theme.panel, 10)
      ui.textPaint("End of the dialogs page", 16, ui.theme.text,
                   insetArea(14, 10, 14, 0))
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "Dialogs are state"):
        ExternalDialogToggle(ui, g)
        DialogLaunchers(ui, g)
        AnswerLine(ui, g)
        ui.hint("Each dialog is a watched value; the modal appears because a widget watches it.")
        ui.hint("In-app dialogs replay the fade and slide each time they open.")
      Section(ui, "Window decoration"):
        ui.hint("The Decorated... launcher opens a dialog with generic minimize/fullscreen/close decoration.")
        ui.hint("External windows: minimize moves the helper window to the Sway scratchpad (restore with $mod+minus); fullscreen toggles the native window.")
        ui.hint("In-app: minimize collapses the dialog to a restore pill at the bottom-left.")
      Section(ui, "External windows"):
        ExternalOverlaysDemo(ui, g)
      Section(ui, "The four kinds"):
        ui.hint("Add team member: a form body with validation - Accept stays open until the draft is valid.")
        ui.hint("Alert: a single OK, dismissable by Escape or by clicking the backdrop.")
        ui.hint("Confirm: a destructive action - Cancel and dismissal both keep the files.")
        ui.hint("Prompt: a text field, Enter accepts while it is focused.")
        ui.hint("Copy & toast: no dialog - copies to the clipboard and floats a toast instead.")
      Section(ui, "In-app closing animation"):
        ui.hint("Accept, Cancel, Escape and backdrop click all run the same exit fade.")
        ui.hint("While the exit runs, the app behind stays blocked - clicks and wheel alike - until DialogClosed.")
      Section(ui, "Wheel over a modal"):
        ui.hint("Hover the open dialog and scroll: this page does not move. The modal masks the wheel the same way it masks clicks.")
        ui.hint("Close the dialog and the same wheel scrolls this page again; the tail card sits at the bottom.")
      tail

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
  # the picker is built inside the scroll region: built outside and
  # handed in as a node, it does not paint at all (verified by pixel
  # probe: bounds resolve, but no commands reach the canvas)
  ui.scrollArea("color/page", g.colorScroll, 820, 560):
    let picker = ColorPicker(ui, "color/picker", ink, pal)
    let content = ui.gui.build:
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
    if ink != g.pickColor.value:
      g.pickColor := ink
    if pal != g.palette.value:
      g.palette := pal
    content

type PanelVariant = enum
  pvShadowOutline, pvOutline, pvFillOnly, pvOutlineOnly, pvPlain, pvAccent

proc panelCard(ui: var WidgetUi; key, title, body: string;
               variant: PanelVariant): WidgetNode {.gcsafe.} =
  ## one box, six paints: shadow/outline/fill picked per variant
  let id = widgetId(key)
  let theme = ui.theme
  let accent = variant == pvAccent
  let titleInk = if accent: theme.onAccent else: theme.text
  let bodyInk = if accent: theme.onAccent else: theme.muted
  ui.gui.build:
    box(id, id = id, width = px(260), height = px(104), shrink = 0):
      if variant == pvShadowOutline:
        PaintRoundedShadow(shadowFill: color(0, 0, 0, 0.32'f32),
                           shadowRadius: 12'f32, shadowBlur: 14'f32,
                           shadowOffset: vec2(0, 4))
        fill(theme.panel, 10)
        outline(theme.border)
      elif variant == pvOutline:
        fill(theme.panel, 10)
        outline(theme.border)
      elif variant == pvFillOnly:
        fill(theme.panel, 10)
      elif variant == pvOutlineOnly:
        outline(theme.border)
      elif variant == pvAccent:
        fill(theme.accent, 10)
        outline(shade(theme.accent, 0.75'f32))
      ui.textPaint(title, 16, titleInk, localArea(rect(14, 10, 232, 24)))
      ui.textPaint(body, 14, bodyInk, localArea(rect(14, 40, 232, 52)))

proc radiusPanel(ui: var WidgetUi; key: string; radius: float32): WidgetNode {.gcsafe.} =
  let id = widgetId(key)
  let theme = ui.theme
  ui.gui.build:
    box(id, id = id, width = px(190), height = px(72), shrink = 0):
      fill(theme.panel, radius)
      OutlineRoundedRect(roundedStroke: theme.border, cornerRadius: radius,
                         area: insetArea(0.5, 0.5, 0.5, 0.5))
      ui.textPaint($int(radius) & "px radius", 15, theme.text,
                   localArea(rect(12, 24, 166, 24)))

widget CardsPage(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  let panelRow1 = ui.gui.build:
    row(gap = 12'px, align = AlignStart):
      panelCard(ui, "cards/shadow-outline", "Shadow + outline",
                "Panel with drop shadow, fill and border - the popover and dialog look.",
                pvShadowOutline)
      panelCard(ui, "cards/outline", "Outline",
                "Panel fill with a border, no shadow.", pvOutline)
      panelCard(ui, "cards/fill-only", "Fill only",
                "Panel fill with no border and no shadow.", pvFillOnly)
  let panelRow2 = ui.gui.build:
    row(gap = 12'px, align = AlignStart):
      panelCard(ui, "cards/outline-only", "Outline only",
                "Border with nothing behind it.", pvOutlineOnly)
      panelCard(ui, "cards/plain", "Plain",
                "No fill, no outline, no shadow - just the content.", pvPlain)
      panelCard(ui, "cards/accent", "Accent",
                "Accent fill with a darker outline.", pvAccent)
  let radii = ui.gui.build:
    row(gap = 12'px, align = AlignStart):
      radiusPanel(ui, "cards/r0", 0)
      radiusPanel(ui, "cards/r6", 6)
      radiusPanel(ui, "cards/r12", 12)
      radiusPanel(ui, "cards/r20", 20)
  var fired = false
  let plainCard = Card(ui, "Plain card",
    Label(ui, "Card is a title row and a body - no paint of its own.", height = 40))
  let actionCard = Card(ui, "Card with actions",
    Label(ui, "Actions sit at the top-right, opposite the title.", height = 40),
    ui.action(widgetId("cards/card-action"), "Action", fired))
  let sliderRow = g.volume.bound(value):
    row([Slider(widgetId("cards/slider"), ui, "cards/slider", value,
                0.0, 1.0, 0.05).withSizing(grow = 1),
         Label(ui, &"{value * 100:.0f}%", muted = true)],
        gap = 10'px, align = AlignCenter).withSizing(grow = 1)
  let controlsCard = Card(ui, "Card with controls", sliderRow)
  if fired: g.note("Card action pressed")
  let statCards = ui.gui.build:
    row(gap = 12'px):
      StatCard(ui, "Frames", "60 fps", "last second")
      StatCard(ui, "Regions", "128", "12 skipped")
      StatCard(ui, "Damage", "3 rects", "this frame")
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "Panels"):
        panelRow1
        panelRow2
        radii
        ui.hint("One box per card, paint picked per variant: shadow, fill and outline combine freely (fill(ink, radius), outline(ink), PaintRoundedShadow).")
      Section(ui, "Cards"):
        row([plainCard, actionCard, controlsCard], gap = 16'px, align = AlignStart)
        ui.hint("Card itself paints nothing - put it on a panel from the row above, or leave it plain like this.")
      Section(ui, "Stat cards"):
        statCards
        ui.hint("StatCard is the Overview header strip: label, big value, muted hint, no panel either.")

const tablesColumnTitles = ["Item", "Category", "Units", "Status"]

widget TablesReadout(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.tablesSort, g.tablesRow, g.tablesPicked
  let sort = g.tablesSort.value
  let sortLine = if not sort.active: "No sort · rows in their original order."
    elif sort.column in 0 ..< tablesColumnTitles.len:
      "Sorted by " & tablesColumnTitles[sort.column] & " " &
        (if sort.descending: "descending" else: "ascending")
    else: "Sorted by an unknown column."
  let row = g.tablesRow.value
  let selectionLine = if row < 0: "Nothing selected."
    elif row < g.inventory.len:
      "Selected original row " & $row & ": " & g.inventory[row].name & " · " &
        g.inventory[row].category & ", " & $g.inventory[row].units & " units"
    else: "Selected row " & $row & "."
  let pickedLine = if g.tablesPicked.value.len == 0:
      "No Picked event yet · click a row."
    else: "Last Picked: " & g.tablesPicked.value
  column([ui.hint(sortLine), ui.hint(selectionLine), ui.hint(pickedLine)], gap = 2'px)

widget TablesMainTable(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.tablesSort, g.tablesRow, g.tablesVisible, g.tablesCategory
  let visible = g.visibleItems("", g.tablesCategory.value)
  var rows: seq[seq[string]]
  for index in visible:
    let item = g.inventory[index]
    let status = if item.units == 0: "Out"
                 elif item.units < 25: "Low" else: "In stock"
    rows.add @[item.name, item.category, $item.units, status]
  let order = sortedTableOrder(rows, g.tablesSort.value)
  var origOrder: seq[int]
  for idx in order: origOrder.add visible[idx]
  var widths = @[210'f32, 190, 110, 110]
  let selectedPos = displayPos(origOrder, g.tablesRow.value)
  let itemActive = g.tablesSort.value.active and g.tablesSort.value.column == 0
  let unitsActive = g.tablesSort.value.active and g.tablesSort.value.column == 2
  let beforeCat = g.tablesCategory.value
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      if col == 0:
        result = gp[].tablesSort.bound(sort):
          sortHeader(u, childId("tables/main", "header0"), "Item", w,
                     sort, gp[].tablesScroll, 0, shift = shift,
                     leading = proc(u2: var WidgetUi): WidgetNode {.closure.} =
                       Icon(u2, iconPackage, size = 16, muted = not itemActive))
      elif col == 1:
        result = TableHeaderCell(childId("tables/main", "header1"), u, "",
                                  w, sortable = false, shift = shift,
                                  leading = proc(u2: var WidgetUi): WidgetNode {.closure.} =
                                    gp[].tablesCategory.bound(sel):
                                      ComboBox(widgetId("tables/main/filter"), u2,
                                               "tables/main/filter",
                                               categoryNames, sel,
                                               width = w - 36,
                                               height = 36'px),
                                  trailing = TableAdornerBody(nil))
      elif col == 2:
        result = gp[].tablesSort.bound(sort):
          sortHeader(u, childId("tables/main", "header2"), "Units", w,
                     sort, gp[].tablesScroll, 2, shift = shift,
                     trailing = proc(u2: var WidgetUi): WidgetNode {.closure.} =
                       Icon(u2, iconTrendingUp, size = 16, muted = not unitsActive))
      else:
        result = TableHeaderCell(childId("tables/main", "header3"), u, "Status",
                                  w, sortable = false, shift = shift,
                                  leading = TableAdornerBody(nil),
                                  trailing = proc(u2: var WidgetUi): WidgetNode {.closure.} =
                                    Icon(u2, iconTriangleAlert, size = 16)).tip(
          u, childId("tables/main", "header3"), "Some stock counts are zero")
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table(ui, "tables/main", widths, rows.len, scrollX, g.tablesScroll,
                  selected = selectedPos,
                  visibleRows = g.tablesVisible.value,
                  headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 2))
  if g.tablesCategory.value != beforeCat:
    g.tablesRow := -1
    g.tablesScroll.offset = 0
  if pickedPos in 0 ..< origOrder.len and
      origOrder[pickedPos] != g.tablesRow.value:
    g.tablesRow := origOrder[pickedPos]
    g.tablesPicked := $origOrder[pickedPos] & ": " &
      rows[order[pickedPos]].join(" · ")
    g.note("Table picked: " & g.inventory[origOrder[pickedPos]].name)
  table

widget TablesControls(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.tablesVisible
  var clearSort, unitsDesc, clearSelection = false
  let field = g.tablesVisible.bound(value):
    IntNumberField(ui, "tables/visible", value, 1, 2, 14)
  let buttons = ui.gui.build:
    row(gap = 8'px, align = AlignCenter):
      ui.action(widgetId("tables/clear-sort"), "Clear sort", clearSort)
      ui.action(widgetId("tables/units-desc"), "Units descending", unitsDesc)
      ui.action(widgetId("tables/clear-selection"), "Clear selection", clearSelection)
  if clearSort: g.tablesSort := TableSort()
  if unitsDesc:
    g.tablesSort := TableSort(column: 2, active: true, descending: true)
    g.tablesScroll.offset = 0
  if clearSelection: g.tablesRow := -1
  ui.gui.build:
    row(gap = 16'px, align = AlignCenter):
      column([ui.hint("Rows per page (visibleRows)"), field], gap = 2'px)
      buttons

widget TablesFilterBar(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.tablesFilterText
  let field = g.tablesFilterText.bound(text):
    TextField(widgetId("tables/filter"), ui, text, "Filter items", width = 280)
  Labeled(ui, "Filter (type zzzz to empty the table)", field)

widget TablesFilterCount(ui: var WidgetUi, g: Gallery) -> WidgetNode:
  watches g.tablesFilterText
  let shown = g.visibleItems(g.tablesFilterText.value, 0).len
  ui.hint(if shown == 0: "0 rows handed over · the table shows its empty message."
    else: &"Handing {shown} of {g.inventory.len} rows to the table")

widget TablesFilteredTable(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.tablesFilterText, g.tablesFilterSort, g.tablesFilterRow
  let visible = g.visibleItems(g.tablesFilterText.value, 0)
  var rows: seq[seq[string]]
  for index in visible:
    let item = g.inventory[index]
    rows.add @[item.name, item.category, $item.units]
  let order = sortedTableOrder(rows, g.tablesFilterSort.value)
  var origOrder: seq[int]
  for idx in order: origOrder.add visible[idx]
  var widths = @[230'f32, 170, 110]
  let selectedPos = displayPos(origOrder, g.tablesFilterRow.value)
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Item", "Category", "Units"]
      result = gp[].tablesFilterSort.bound(sort):
        sortHeader(u, childId("tables/filtered", "header" & $col), titles[col],
                   w, sort, gp[].tablesFilterScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table(ui, "tables/filtered", widths, rows.len, scrollX,
                  g.tablesFilterScroll, selected = selectedPos,
                  visibleRows = 5, headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 2))
  if pickedPos in 0 ..< origOrder.len:
    g.tablesFilterRow := origOrder[pickedPos]
    g.note("Filtered table row: " & rows[order[pickedPos]][0])
  table

const wideSuppliers = ["Acme", "Globex", "Initech", "Umbrella"]

widget WideTableDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.wideWidths, g.wideRow
  let titles = ["Item", "Category", "Units", "Status", "Location", "Supplier"]
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      result = gp[].wideWidths.bound(ws):
        var cell: WidgetNode
        cell = TableHeaderCell(childId("tables/wide", "header" & $col), u,
                               titles[col], w, sortable = false,
                               resizable = true, shift = shift,
                               leading = TableAdornerBody(nil),
                               trailing = TableAdornerBody(nil))
        ws[col] += w - width
        cell
  let ws = g.wideWidths.value
  var rows: seq[seq[string]]
  for index in 0 ..< min(24, g.inventory.len):
    let item = g.inventory[index]
    let status = if item.units == 0: "Out"
                 elif item.units < 25: "Low" else: "In stock"
    rows.add @[item.name, item.category, $item.units, status,
               "Aisle " & $(index div 8 + 1), wideSuppliers[index mod 4]]
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table(ui, "tables/wide", ws, rows.len, g.wideScrollX,
                  g.wideScrollY, selected = g.wideRow.value,
                  viewportWidth = 640'f32, visibleRows = 6,
                  headerCell = headBody,
                  cell = cellBody(rows, @[], g.wideRow.value, rightAlignCol = 2))
  if pickedPos in 0 ..< rows.len:
    g.wideRow := pickedPos
    g.note("Wide table row: " & rows[pickedPos][0])
  table

widget NumericTableDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.numericSort, g.numericRow
  let rows = @[@["Ada Lovelace", "9"], @["Charles Babbage", "10"],
               @["Grace Hopper", "100"], @["Alan Turing", "2"],
               @["Katherine Johnson", "9"], @["Edsger Dijkstra", "20"]]
  let order = sortedTableOrder(rows, g.numericSort.value)
  var widths = @[200'f32, 110]
  let selectedPos = displayPos(order, g.numericRow.value)
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Name", "Score"]
      result = gp[].numericSort.bound(sort):
        sortHeader(u, childId("tables/numeric", "header" & $col), titles[col],
                   w, sort, gp[].numericScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table(ui, "tables/numeric", widths, rows.len, scrollX,
                  g.numericScroll, selected = selectedPos,
                  visibleRows = 6, headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 1))
  if pickedPos in 0 ..< order.len:
    g.numericRow := order[pickedPos]
    g.note("Numeric table row: " & rows[order[pickedPos]][0])
  table

widget RaggedTableDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.raggedSort, g.raggedRow
  let rows = @[@["Ada"], @["Babbage", "87", "past the last column"],
               @["Hopper", "98"], @["A name far too long for its column", "90"],
               @["Turing", "90"]]
  let order = sortedTableOrder(rows, g.raggedSort.value)
  var widths = @[180'f32, 100]
  let selectedPos = displayPos(order, g.raggedRow.value)
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Name", "Score"]
      result = gp[].raggedSort.bound(sort):
        sortHeader(u, childId("tables/ragged", "header" & $col), titles[col],
                   w, sort, gp[].raggedScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table(ui, "tables/ragged", widths, rows.len, scrollX,
                  g.raggedScroll, selected = selectedPos,
                  visibleRows = 5, headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 1))
  if pickedPos in 0 ..< order.len:
    g.raggedRow := order[pickedPos]
    g.note("Ragged table row: " & rows[order[pickedPos]][0])
  table

widget EmptyTableDemo(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.emptySort
  var widths = @[180'f32, 100]
  let gp = addr g
  let headBody: TableHeaderBody =
    proc(u: var WidgetUi; col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Name", "Score"]
      result = gp[].emptySort.bound(sort):
        sortHeader(u, childId("tables/empty", "header" & $col), titles[col],
                   w, sort, gp[].emptyScroll, col, shift = shift)
  var scrollX: ScrollPosition
  Table(ui, "tables/empty", widths, 0, scrollX, g.emptyScroll,
        visibleRows = 3, headerCell = headBody,
        cell = proc(u: var WidgetUi; row, col: int;
                    shift, width: float32): WidgetNode {.closure.} =
          WidgetNode())

widget TablesPageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  let main = TablesMainTable(ui, g)
  let readout = TablesReadout(ui, g)
  let controls = TablesControls(ui, g)
  let wide = WideTableDemo(ui, g)
  let numeric = NumericTableDemo(ui, g)
  let filterBar = TablesFilterBar(ui, g)
  let filterCount = TablesFilterCount(ui, g)
  let filtered = TablesFilteredTable(ui, g)
  let empty = EmptyTableDemo(ui, g)
  let ragged = RaggedTableDemo(ui, g)
  let edgeCases = ui.gui.build:
    row(gap = 24'px, align = AlignStart):
      column([ui.hint("Empty: no rows handed in"), empty], gap = 4'px)
      column([ui.hint("Ragged: short, extra and over-long cells"), ragged], gap = 4'px)
  ui.gui.build:
    column(gap = 10'px):
      Section(ui, "Sort, select, scroll"):
        main
        readout
        controls
        ui.hint("Headers are integrated cells, not buttons: hover lifts them, the sorted column tints, the arrow marks direction.")
        ui.hint("Category's header is a combobox that filters the column. Item wears its icon left, Units right; Status has an alert icon.")
        ui.hint("Wheel over the table scrolls just the table; drag the thumb on the right too.")
        ui.hint("Tab stops on the built rows: Enter or Space selects the focused one, accent outline and all.")
        ui.hint("Selection is the original row index, so resorting keeps it on the same data. Picked fires only on change.")
      Section(ui, "Horizontal scrolling, resizable columns"):
        wide
        ui.hint("The bottom bar (or a sideways wheel) slides smoothly through the 640px viewport, partial columns clipped at both edges.")
        ui.hint("Drag any header's right edge to resize it; widths are caller-owned, so they survive sorting and scrolling.")
      Section(ui, "Numeric sorting, stable ties"):
        numeric
        ui.hint("A pair compares as numbers when both cells parse as floats (2 < 9 < 10 < 100), else as text.")
        ui.hint("Equal scores keep their original order in both directions: Ada (9) stays ahead of Katherine (9).")
      Section(ui, "Filtering is the caller's job"):
        filterBar
        filterCount
        filtered
        ui.hint("The table renders exactly the rows it is handed; narrowing the inventory happens in the widget above.")
      Section(ui, "Empty and ragged rows"):
        edgeCases
        ui.hint("Short rows leave the missing cells blank; cells past the last column never paint; long text clips.")

widget PageView(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.page
  ## one region hosts every tab's filling scroller, so its scroll state
  ## would carry across tabs: switching pages starts at the top (snap,
  ## no spring travel across the new document)
  if g.shownPage != g.page.value:
    g.shownPage = g.page.value
    ui.gui.runtime.scrollTo(ui.gui.runtime.currentRegion(), 0'f32)
  let page = case g.page.value
    of Overview: OverviewPage(ui, g)
    of Controls: ControlsPage(ui, g)
    of TextPage: TextPageView(ui, g)
    of DataPage: DataPageView(ui, g)
    of LivePage: LivePageView(ui)
    of TeamPage: TeamPageView(ui, g)
    of ScrollPage: ScrollPageView(ui, g)
    of ColorPage: ColorPageView(ui, g)
    of Cards: CardsPage(ui, g)
    of DialogsPage: DialogsPageView(ui, g)
    of TablesPage: TablesPageView(ui, g)
    of DockPage: DockPageView(ui, g)
  ui.gui.build:
    column(grow = 1, overflowY = OvAuto):
      page

proc closeDialog(g: var Gallery; answer: string) =
  g.dialog := NoDialog
  if answer.len > 0:
    g.answer := answer
    g.note(answer)

widget MemberEditor(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  g.form.bound(form): MemberFields(ui, form)

widget ActiveDialog(ui: var WidgetUi, g: var Gallery) -> WidgetNode:
  watches g.dialog, g.folder, g.externalDialogs
  let kind = g.dialog.value
  if kind != NoDialog: g.shownDialog = kind
  let shown = g.shownDialog
  if shown == NoDialog: return WidgetNode()
  ## watched value cleared, exit fade still running: keep rendering the
  ## last dialog with closing = true until Modal reports DialogClosed
  let closing = kind == NoDialog
  var body, footer: seq[WidgetNode]
  var title = ""
  var accept, cancel, gone = false
  var dismissReason = ""
  let enter = ui.input.hasKey(Enter)
  case shown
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
  of DecoratedDialog:
    title = "Decorated dialog"
    body.add Label(ui, "This dialog carries generic window decoration: minimize, fullscreen and close.")
    body.add ui.hint("External: minimize sends the helper window to the Sway scratchpad; fullscreen toggles the native window. In-app: minimize collapses to a restore pill.")
    footer.add ui.action(widgetId("dialog/accept"), "OK", accept, selected = true)
  of NoDialog: discard
  if shown != AlertDialog:
    footer.insert(ui.action(widgetId("dialog/cancel"), "Cancel", cancel), 0)
  let presentation = if g.externalDialogs.value: externalOverlay() else: OverlayPresentation()
  handleEvents:
    event DialogDismissed(e):
      dismissReason = e.reason
    event DialogClosed:
      gone = true
    discard Modal(ui, "gallery/dialog", title, body, footer,
                  width = if shown == MemberDialog: 760'f32 else: 460'f32,
                  header = (if shown == DecoratedDialog:
                    DialogHeader(enabled: true, draggable: true, fullscreen: true,
                      minimize: true, closeButton: true)
                  else: DialogHeader()),
                  closing = closing, presentation = presentation)
  if gone:
    g.shownDialog = NoDialog
  elif closing:
    discard
  elif accept:
    case shown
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
    of DecoratedDialog: g.closeDialog("Decorated dialog confirmed")
    of NoDialog: discard
  elif dismissReason == "external-error":
    g.closeDialog(ui.overlayStatus("gallery/dialog").detail)
  elif cancel or dismissReason.len > 0:
    g.closeDialog(if shown == ConfirmDialog: "Kept the files" else: "Cancelled")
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
    if stroke.alt and stroke.kind == Letter and stroke.ch in {'1' .. '9', '0'}:
      let index = if stroke.ch == '0': 9 else: ord(stroke.ch) - ord('1')
      if index <= ord(high(Page)): g.page := Page(index)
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
      row(gap = 20'px, grow = 1, limits = SizeLimits(min: px(0))):
        Sidebar(ui, g)
        PageView(ui, g)
