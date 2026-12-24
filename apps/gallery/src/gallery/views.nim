import std/[math, strformat, strutils, tables, times]
import ellipse/ui/widgets
import ellipse/applications
import ./state

export state

proc action(id: WidgetId; label: string; fired: var bool;
            selected = false; width = Length()): WidgetNode =
  var hit = false
  result = Button(id, label, selected = selected, width = width):
    event Pressed:
      hit = true
  if hit: fired = true

proc link(id: WidgetId; label: string; fired: var bool): WidgetNode =
  var hit = false
  result = TextLink(id, label):
    event Pressed:
      hit = true
  if hit: fired = true

proc iconAction(g: var Gallery; id: WidgetId;
                glyph: IconGlyph; label: string; shortcut = ""): WidgetNode =
  var hit = false
  result = IconButton(id, glyph):
    event Pressed:
      hit = true
  result = result.tip( label, shortcut = shortcut)
  if hit: g.note(label & " icon pressed")

proc hint(text: string): WidgetNode =
  Label( text, size = 14, muted = true, height = 22)

widget CountBadge(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.count
  Badge( "count " & $g.count.value)

widget OrderBadge(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.order
  let units = orderUnits(g.order.value)
  Badge( $units & (if units == 1: " unit" else: " units") & " ordered")

widget TeamBadge(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.members
  let count = g.members.value.len
  Badge( $count & (if count == 1: " team member" else: " team members"))

widget HeaderClock() -> WidgetNode {.category = "display", Region.}:
  island(widgetId("gallery/clock"), every(initDuration(seconds = 1), wall = true)):
    Label( now().format("HH:mm:ss"), size = 18, muted = true)

widget ThemePicker(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.themeIndex
  let before = g.themeIndex.value
  let node = g.themeIndex.bound(index):
    ComboBox(widgetId("gallery/theme"), "gallery/theme", ThemeNames, index, width = 190)
  if g.themeIndex.value != before:
    g.note("Theme set to " & ThemeNames[g.themeIndex.value])
  node

widget Header(g: var Gallery) -> WidgetNode {.category = "layout", Region.}:
  row(gap = 12'px, align = AlignCenter):
    Label( "Widget Gallery", size = 26, height = 40)
    CountBadge( g)
    OrderBadge( g)
    TeamBadge( g)
    HeaderClock()
    ThemePicker( g)

widget Sidebar(g: var Gallery) -> WidgetNode {.category = "layout", Region.}:
  watches g.page
  var items: seq[WidgetNode]
  var picked = -1
  for page in Page:
    var fired = false
    items.add action(childId("gallery/nav", $ord(page)), PageNames[ord(page)], fired,
      selected = g.page.value == page, width = 170'px)
    if fired: picked = ord(page)
  if picked >= 0 and Page(picked) != g.page.value:
    g.page := Page(picked)
  items.add hint("F12 shows what runs.")
  column(items, gap = 6'px, width = 180'px)

widget CountStat(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.count
  StatCard( "Count", $g.count.value, "Controls page, Ctrl+= and Ctrl+-")

widget OrderStat(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.order
  StatCard( "Ordered", $orderUnits(g.order.value), $g.order.value.len & (if g.order.value.len == 1: " line" else: " lines") & " on the Data page")

widget TeamStat(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.members
  var cost = 0.0
  for member in g.members.value: cost += member.rate * float(member.hours)
  StatCard( "Team", $g.members.value.len, "$" & $int(round(cost)) & " per week")

widget RendererStat(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.backend, g.modules
  var count = 0
  for module in g.modules.value: inc count
  StatCard( "Renderer", BackendNames[g.backend.value], $count & " modules enabled")

widget ActivityLog(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.activity
  var lines: seq[WidgetNode]
  for entry in g.activity.value:
    lines.add Label( entry, size = 14, height = 22)
  Section(  "Activity", lines)

widget OverviewPage(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  column(gap = 12'px):
    hint("Every value on this page lives on another page. Each card watches only")
    hint("its own fields, so a change re-runs exactly the cards that show it.")
    row(gap = 12'px):
      CountStat( g)
      OrderStat( g)
      TeamStat( g)
      RendererStat( g)
    ActivityLog( g)

widget VsyncToggle(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.vsync
  let before = g.vsync.value
  let node = g.vsync.bound(on):
    Checkbox(widgetId("controls/vsync"), "VSync", on)
  if g.vsync.value != before: g.note("VSync " & (if g.vsync.value: "on" else: "off"))
  node

widget WifiSwitch(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.wifi
  let before = g.wifi.value
  let node = g.wifi.bound(on):
    Switch(widgetId("controls/wifi"), "Wi-Fi", on)
  if g.wifi.value != before: g.note("Wi-Fi " & (if g.wifi.value: "on" else: "off"))
  node

widget ConnectionBadge(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.vsync, g.wifi
  Badge( (if g.vsync.value: "vsync" else: "no vsync") & " · " &
    (if g.wifi.value: "online" else: "offline"))

widget Counter(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.count, g.largeCount
  var minus, plus, reset = false
  let large = g.largeCount.value
  let shown = Label( $g.count.value, size = if large: 56'f32 else: 32'f32,
                    height = if large: 70'f32 else: 46'f32)
  let decrement = action(widgetId("counter/minus"), "−", minus, width = 44'px)
  let increment = action(widgetId("counter/plus"), "+", plus, selected = true, width = 44'px)
  let clear = link(widgetId("counter/reset"), "Reset", reset)
  if minus or plus:
    g.count := g.count.value + (if plus: 1 else: -1)
    g.note("Count changed to " & $g.count.value)
  if reset and g.count.value != 0:
    g.count := 0
    g.note("Count reset")
  row(gap = 10'px, align = AlignCenter):
    shown
    decrement
    increment
    clear

widget LargeCountToggle(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.largeCount
  g.largeCount.bound(on):
    Checkbox(widgetId("counter/large"), "Large digits", on)

widget BackendPicker(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.backend
  let before = g.backend.value
  let picker = g.backend.bound(index):
    ComboBox(widgetId("controls/backend"), "controls/backend", BackendNames, index)
  let node = Labeled( "Renderer backend", picker)
  if g.backend.value != before: g.note("Backend set to " & BackendNames[g.backend.value])
  node

const ControlStates = [WidgetState.Normal, WidgetState.Hovered, WidgetState.Depressed, WidgetState.Focused, WidgetState.Disabled]

func forcedControlState(index: int): Option[WidgetState] =
  if index in 0 .. high(ControlStates): some(ControlStates[index])
  else: none(WidgetState)

widget ControlStatePicker(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.controlState
  let before = g.controlState.value
  let picker = g.controlState.bound(index):
    ComboBox(widgetId("controls/state"), "controls/state",
             ControlStateNames, index)
  let node = Labeled( "Widget state", picker)
  if g.controlState.value != before:
    invalidateAll()
    g.note("Widget state: " & ControlStateNames[g.controlState.value])
  node

widget ModulePicker(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.modules
  let picker = g.modules.bound(selection):
    MultiSelect(widgetId("controls/modules"), "controls/modules", ModuleNames, selection)
  Labeled( "Engine modules", picker)

widget RendererSummary(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.backend, g.modules
  var Names: seq[string]
  for module in g.modules.value: Names.add ModuleNames[module]
  hint(BackendNames[g.backend.value] & " with " &
    (if Names.len == 0: "no modules" else: Names.join(", ")))

widget QuantityField(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.quantity
  let field = g.quantity.bound(value):
    IntNumberField( "controls/quantity", value, 1, 0, 99)
  Labeled( "Quantity", field)

widget VolumeField(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.volume
  let field = g.volume.bound(value):
    row([Slider(widgetId("controls/volume/slider"), "controls/volume/slider",
                value, 0.0, 1.0, 0.05).withSizing(grow = 1),
         NumberField(widgetId("controls/volume"), "controls/volume",
                     value, 0.05, 0.0, 1.0)], gap = 8'px)
  Labeled( "Volume", field)

widget AnimSpeedField(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.animSpeed
  let before = g.animSpeed.value
  let field = g.animSpeed.bound(speed):
    NumberField(widgetId("controls/animspeed"), "controls/animspeed",
                speed, 0.25, 0.25, 4.0)
  if g.animSpeed.value != before:
    setAnimationSpeed(g.animSpeed.value.float32)
    g.note("Animation speed " & $g.animSpeed.value & "x")
  Labeled( "Animation speed", field)

widget AnimDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.animOn, g.animSpeed
  setAnimationSpeed(g.animSpeed.value.float32)
  var on = g.animOn.value
  let boxId = widgetId("controls/anim/box")
  let x = animate(widgetId("controls/anim/x"),
    if on: 250'f32 else: 6'f32, spring(240, 31), parent = boxId)
  let ink = animColor(widgetId("controls/anim/ink"),
    if on: theme.accent else: theme.muted, parent = boxId)
  var fired = false
  let toggle = action(widgetId("controls/anim/toggle"),
    if on: "Bounce back" else: "Bounce there", fired)
  if fired:
    on = not on
    g.animOn := on
  column(gap = 8'px):
    box(boxId, width = 300'px, height = 44'px, id = boxId):
      PaintCircle(fill: ink, area: localArea(rect(x, 8, 28, 28)))
    toggle

widget CollapserDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.collapserOpen
  var open = g.collapserOpen.value
  let node = Collapser(widgetId("controls/collapser"), "Collapser", open,
                       250'f32,
                       proc(): WidgetNode =
                         Label("Body shown while open.", size = 14, height = 22))
  if open != g.collapserOpen.value:
    g.collapserOpen := open
  node

widget MixSummary(g: Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.quantity, g.volume
  hint(&"{g.quantity.value} × {g.volume.value:.2f} = {float(g.quantity.value) * g.volume.value:.2f}")

widget ExternalDialogToggle(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.externalDialogs
  g.externalDialogs.bound(enabled):
    Checkbox(widgetId("dialogs/external"), "Open dialogs in a separate process", enabled)

widget DialogLaunchers(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  var member, alert, confirm, prompt, copy, decorated = false
  let buttons = currentUi().gui.build:
    row(gap = 8'px):
      action(widgetId("team/add"), "Add team member...", member, selected = true)
      action(widgetId("team/alert"), "Alert", alert)
      action(widgetId("team/confirm"), "Confirm", confirm)
      action(widgetId("team/prompt"), "Prompt", prompt)
      action(widgetId("team/copy"), "Copy & toast", copy)
      action(widgetId("team/decorated"), "Decorated...", decorated)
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
    toast(currentUi(), "Copied to clipboard")
    g.note("Copied to the clipboard")
  buttons

widget ButtonsDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  var saved, linked = false
  let saveBtn = action(widgetId("controls/buttons/save"), "Save", saved)
  let selectedBtn = Button(widgetId("controls/buttons/selected"),
                           "Selected", selected = true)
  let disabledBtn = Button(widgetId("controls/buttons/disabled"),
                           "Disabled", enabled = false)
  let docLink = link(widgetId("controls/buttons/link"), "Documentation", linked)
  let starBtn = IconButton(widgetId("controls/buttons/star"), IconStar,
                           selected = true)
  let undoBtn = IconButton(widgetId("controls/buttons/undo-off"), IconUndo,
                           enabled = false)
  if saved: g.note("Button: Save")
  if linked: g.note("Button: Documentation link")
  row([saveBtn, selectedBtn, disabledBtn, docLink, starBtn, undoBtn],
      gap = 10'px, align = AlignCenter)

widget TextEntryDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.controlText, g.controlNotes, g.controlNumber
  let field = g.controlText.bound(text):
    TextField(widgetId("controls/text"), text, "Type here", width = 220)
  let notes = g.controlNotes.bound(text):
    MultilineField(widgetId("controls/notes"), text, "Multi-line notes",
                   width = 260, rows = 3)
  let number = g.controlNumber.bound(value):
    NumberField(widgetId("controls/number"), "controls/number", value,
                0.5, 0.0, 10.0, decimals = 1, width = 110)
  row([Labeled( "Text", field), Labeled( "Notes", notes),
       Labeled( "Number", number)], gap = 16'px, align = AlignStart)

widget TabsDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.controlTab
  const Names = ["Alpha", "Beta", "Gamma"]
  let tabs = g.controlTab.bound(index):
    TabStrip( "controls/tabs", Names, index)
  row([tabs, Label( "selected: " & Names[g.controlTab.value], muted = true)],
      gap = 12'px, align = AlignCenter)

widget MenuDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  var picked = ""
  var fileMenu, editMenu: WidgetNode
  handleEvents:
    event MenuPicked(e):
      picked = e.label
    fileMenu = MenuTree( "controls/menu/file", "File",
      [menuItem("New", "Ctrl+N"), menuSeparator(),
       menuItem("Open", "Ctrl+O"), menuItem("Recent", enabled = false)])
    editMenu = MenuTree( "controls/menu/edit", "Edit",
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
    cell = TableHeaderCell(id, title, width,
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
  TableHeaderCell(id, title, width, sortable = false,
                  resizable = resizable, leading = leading,
                  trailing = trailing, shift = shift)

proc cellBody(rows: seq[seq[string]];
              order: seq[int]; selectedPos: int;
              rightAlignCol = -1): TableCellBody =
  ## <td> factory over string rows by display order (empty = identity);
  ## built inside each row's region so the row background paints
  ## underneath. missing values pad blank.
  result = proc( row, col: int;
                shift, width: float32): WidgetNode {.closure.} =
    let orig = if order.len == rows.len: order[row] else: row
    let text = if col < rows[orig].len: rows[orig][col] else: ""
    TableCell( width, text, selected = row == selectedPos, shift = shift,
      align = (if col == rightAlignCol: TableTextAlign.Right else: TableTextAlign.Left))

proc displayPos(order: openArray[int]; original: int): int =
  ## where `original` (an index into the un-sorted rows) sits on screen
  for pos, idx in order:
    if idx == original: return pos
  -1

widget TableDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.tableSort, g.tableRow
  let rows = @[@["Ada", "92", "1.2 MB"], @["Babbage", "87", "3.4 MB"],
               @["Hopper", "98", "0.8 MB"], @["Turing", "90", "2.1 MB"]]
  let order = sortedTableOrder(rows, g.tableSort.value)
  var widths = @[150'f32, 90, 90]
  let gp = addr g
  let headBody: TableHeaderBody =
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      if col == 0:
        result = gp[].tableSort.bound(sort):
          sortHeader(currentUi(),  childId("controls/table", "header0"), "Name",
                     w, sort, gp[].tableScroll, 0, shift = shift)
      elif col == 1:
        result = gp[].tableSort.bound(sort):
          sortHeader(currentUi(),  childId("controls/table", "header1"), "Score",
                     w, sort, gp[].tableScroll, 1, shift = shift)
      else:
        result = plainHeader(currentUi(),  childId("controls/table", "header2"), "Size",
                             w, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table( "controls/table", widths, rows.len, scrollX,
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

widget TreeDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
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
    tree = Tree(widgetId("controls/tree"), "controls/tree",
                g.controlTreeItems, g.controlTreeExpanded,
                g.controlTreeSelected, g.controlTreeScroll,
                proc(nodeId: string): bool {.closure.} = nodeId != "docs",
                g.controlTreeDrag, visibleRows = 5, width = 280)
  if moveId.len > 0: discard moveTreeNode(g.controlTreeItems, moveId, moveTo)
  if picked.len > 0: g.note("Tree: " & picked)
  if reordered.len > 0: g.note("Tree moved: " & reordered)
  tree

widget ColorDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.pickColor, g.palette
  let picker = g.pickColor.bound(ink):
    g.palette.bound(pal):
      ColorPicker( "controls/picker", ink, pal, pickerWidth = 300)
  picker

widget ScrollListDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  ScrollPanel( "controls/scrolllist",
    ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta"],
    g.controlListScroll, visible = 4)

widget ControlsPage(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  # the picker itself stays unforced so it can always be operated
  let statePicker = ControlStatePicker( g)
  forcedState = forcedControlState(g.controlState.value)
  let buttons = ButtonsDemo( g)
  let textEntry = TextEntryDemo( g)
  let tabs = TabsDemo( g)
  let menus = MenuDemo( g)
  let table = TableDemo( g)
  let tree = TreeDemo( g)
  let color = ColorDemo( g)
  let scrollList = ScrollListDemo( g)
  let toggles = currentUi().gui.build:
    row(gap = 16'px, align = AlignCenter):
      VsyncToggle( g)
      WifiSwitch( g)
      ConnectionBadge( g)
  let counter = currentUi().gui.build:
    row(gap = 24'px, align = AlignCenter):
      Counter( g)
      LargeCountToggle( g)
  let collapser = CollapserDemo(g)
  let dropdowns = currentUi().gui.build:
    row(gap = 16'px, align = AlignStart):
      BackendPicker( g)
      ModulePicker( g)
  let numbers = currentUi().gui.build:
    row(gap = 16'px, align = AlignStart):
      QuantityField( g)
      VolumeField( g)
  let animation = currentUi().gui.build:
    row(gap = 16'px, align = AlignStart):
      AnimDemo( g)
      AnimSpeedField( g)
  let iconButtons = currentUi().gui.build:
    row(gap = 8'px, align = AlignCenter):
      iconAction( g, widgetId("gallery/icons/save"), IconSave, "Save", "Ctrl+S")
      iconAction( g, widgetId("gallery/icons/undo"), IconUndo, "Undo", "Ctrl+Z")
      iconAction( g, widgetId("gallery/icons/redo"), IconRedo, "Redo", "Ctrl+Y")
      iconAction( g, widgetId("gallery/icons/star"), IconStar, "Starred")
  let iconInline = Button(widgetId("gallery/icons/inline-save"),
                          "Save " & IconSave)
  let iconSizes = currentUi().gui.build:
    row(gap = 16'px, align = AlignCenter):
      Icon( IconHeart, size = 16)
      Icon( IconHeart, size = 24)
      Icon( IconHeart, size = 36)
  let tipButton = Button(widgetId("gallery/tip/save"), "Save").tip(
    "Save the world\nYour palette travels with the file.",
    shortcut = "Ctrl+S")
  let tipSwatch = currentUi().gui.build:
    box(widgetId("gallery/tip/swatch"), id = widgetId("gallery/tip/swatch"),
        width = 36'px, height = 28'px, shrink = 0):
      fill(theme.danger, 4)
  withTip(widgetId("gallery/tip/swatch")):
    column([Label( "A swatch tip", size = 13, height = 21),
            Label( "Any widget tree can be a tip.", size = 13,
                  height = 21, muted = true)], gap = 4'px)
  forcedState = none(WidgetState)
  column(gap = 10'px):
    Section(  "Widget state"):
      statePicker
      hint("Forces every control below into the selected state. Pick Normal to use them for real.")
    Section(  "Buttons"):
      buttons
      hint("Button, IconButton and TextLink, in their resting, selected and disabled forms. The Widget state picker above restyles all of them.")
    Section(  "Toggles"):
      toggles
    Section(  "Text entry"):
      textEntry
    Section(  "Animation"):
      animation
      hint("The dot springs and its colour lerps while the speed scales every animation (cursors included).")
    Section(  "Shared counter"):
      counter
      hint("The header badge and the Overview card watch the same value.")
    Section(  "Dropdowns"):
      dropdowns
      RendererSummary( g)
    Section(  "Collapser"):
      collapser
      hint("Section header, not a dropdown: combobox-style triangle, centred, on its own tinted fill.")
    Section(  "Tabs and menus"):
      tabs
      menus
    Section(  "Numbers"):
      numbers
      MixSummary( g)
    Section(  "Data table"):
      table
    Section(  "Tree"):
      tree
      hint("Twisty toggles, arrows move, leaves drag to reorder.")
    Section(  "Color"):
      color
    Section(  "Scrolling list"):
      scrollList
    Section(  "Icons"):
      row([iconButtons, iconInline, iconSizes], gap = 24'px,
          align = AlignCenter)
      hint("Lucide icons, vendored under ISC: inline in labels via & iconName, fitted into boxes by Icon and IconButton.")
    Section(  "Tooltips"):
      row([tipButton, tipSwatch], gap = 16'px, align = AlignCenter)
      hint("Hover a control: text tips, shortcut chips and lazy widget trees.")

widget NameField(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.artistName
  let field = g.artistName.bound(text):
    TextField(widgetId("text/name"), text, "Your name", width = 360)
  Labeled( "Your name", field)

widget Greeting(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.artistName
  let name = g.artistName.value.strip
  Label( if name.len == 0: "Who's there?" else: "Hello, " & name & "!", size = 24,
        height = 38)

widget NotesField(g: var Gallery) -> WidgetNode {.category = "input", Region.}:
  watches g.notes
  let field = g.notes.bound(text):
    MultilineField(widgetId("text/notes"), text, "Leave a note...", width = 640,
                   rows = 4, maxLines = 8)
  Labeled( "Notes", field)

widget NotesStats(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.notes
  let text = g.notes.value
  proc plural(count: int; word: string): string =
    $count & " " & word & (if count == 1: "" else: "s")
  hint(plural(text.splitWhitespace.len, "word") & " · " & plural(text.countLines, "line") &
    " · " & plural(text.len, "byte"))

widget TreeDemoView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.treeInfo
  var nodes: seq[WidgetNode] = @[]
  if not g.tree.isNil:
    nodes.add TreeEditor(widgetId("text/tree"), g.tree, width = 640,
                         height = 260)
    var info = cursorSummary(g.tree)
    if g.tree.message.len > 0:
      info &= "  ·  " & g.tree.message
    if info != g.treeInfo.value:
      g.treeInfo := info
  nodes.add hint("Type anywhere: arrows and Ctrl-F/B/P/N move the caret " &
    "through the text; Ctrl+O opens a line above (pending until it parses), " &
    "Ctrl+Alt+U/D/N/P move over the nesting, Ctrl+K kills a subtree.")
  nodes.add hint("Cursor: " & g.treeInfo.value)
  column(nodes, gap = 6'px)

widget TextPageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  column(gap = 10'px):
    Section(  "A field and the label that watches it"):
      NameField( g)
      Greeting( g)
    Section(  "Derived counts"):
      NotesField( g)
      NotesStats( g)
      hint("Emacs keys work: Ctrl+A/E, Alt+B/F, Ctrl+K/U/W, Ctrl+Y.")
    Section(  "Tree editor (Markdown)"):
      TreeDemoView( g)

widget FilterBar(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.filter, g.category
  let field = g.filter.bound(text):
    TextField(widgetId("data/filter"), text, "Filter items", width = 260)
  let picker = g.category.bound(index):
    ComboBox(widgetId("data/category"), "data/category", CategoryNames, index, width = 200)
  row(gap = 10'px, align = AlignCenter):
    field
    picker

widget MatchCount(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.filter, g.category
  let shown = g.visibleItems(g.filter.value, g.category.value).len
  hint(&"Showing {shown} of {g.inventory.len} items")

widget InventoryTable(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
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
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Item", "Category", "Units"]
      result = gp[].sort.bound(sort):
        sortHeader(currentUi(),  childId("data/inventory", "header" & $col), titles[col],
                   w, sort, gp[].inventoryScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table( "data/inventory", widths, rows.len, scrollX,
                  g.inventoryScroll, selected = selectedPos,
                  visibleRows = 7, headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 2))
  if pickedPos in 0 ..< origOrder.len and
      origOrder[pickedPos] != g.selected.value:
    g.selected := origOrder[pickedPos]
    g.note("Selected " & g.inventory[origOrder[pickedPos]].name)
  table

widget SelectionCard(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.selected
  if g.selected.value < 0:
    return Card( "Selection", hint("Pick a row to see it here."))
  let item = g.inventory[g.selected.value]
  var add = false
  let button = action(widgetId("data/add"), "Add one to the order", add, selected = true)
  if add:
    g.order.change(lines):
      var found = false
      for line in lines.mitems:
        if line.item == g.selected.value:
          inc line.units
          found = true
      if not found: lines.add OrderLine(item: g.selected.value, units: 1)
    g.note("Ordered " & item.name)
  let details = currentUi().gui.build:
    column(gap = 8'px):
      hint(item.category & " · " & $item.units & " in stock")
      button
  Card( item.name, details)

widget OrderSummary(g: var Gallery) -> WidgetNode {.category = "display", Region.}:
  watches g.order
  var lines: seq[WidgetNode]
  for line in g.order.value:
    lines.add Label( &"{line.units} × {g.inventory[line.item].name}", size = 14, height = 22)
  if lines.len == 0: lines.add hint("Nothing ordered yet.")
  var clear = false
  if g.order.value.len > 0:
    lines.add link(widgetId("data/clear"), "Clear the order", clear)
  if clear:
    g.order := newSeq[OrderLine]()
    g.note("Order cleared")
  Card( &"Order · {orderUnits(g.order.value)} units", column(lines, gap = 2'px))

widget DataPageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  column(gap = 8'px):
    FilterBar( g)
    MatchCount( g)
    row(gap = 16'px, align = AlignStart):
      InventoryTable( g)
      column(gap = 10'px, width = 300'px):
        SelectionCard( g)
        OrderSummary( g)

func signal(t: float): float32 =
  float32(0.5 + 0.28 * sin(t * 1.3) + 0.14 * sin(t * 3.7 + 1.0) + 0.06 * sin(t * 9.1))

widget Sparkline() -> WidgetNode {.category = "demo", Region.}:
  island(widgetId("live/sparkline"), every(initDuration(milliseconds = 250))):
    let t = epochTime()
    var points: seq[Vec2]
    for i in 0 ..< 48:
      let x = float32(i) / 47
      points.add vec2(x, 1 - signal(t - float(47 - i) * 0.25))
    let theme = theme
    let latest = signal(t)
    let node = currentUi().gui.build:
      box(widgetId("live/sparkline/plot"), width = 420'px, height = 120'px,
          id = widgetId("live/sparkline/plot")):
        fill(theme.field)
        PaintPolyline(points: points, pathColor: theme.accent, pathThickness: 2,
                      area: insetArea(8, 8, 8, 8))
    column(gap = 4'px):
      Label( "Load " & $int(round(latest * 100)) & "%", size = 20, height = 32)
      node

widget FrameTicker() -> WidgetNode {.category = "demo", Region.}:
  island(widgetId("live/ticker"), everyFrames(30)):
    Label( &"Every 30 display ticks · frame {frameIndex()}", size = 16)

widget BigClock() -> WidgetNode {.category = "display", Region.}:
  island(widgetId("live/clock"), every(initDuration(seconds = 1), wall = true)):
    Label( now().format("HH:mm:ss"), size = 44, height = 60)

widget HoverCard(key: string, title: string) -> WidgetNode {.category = "demo", Region.}:
  let id = widgetId(key)
  let hovered = hovered(id)
  let theme = theme
  box(id, id = id, width = 150'px, height = 90'px):
    fill(if hovered: theme.accent else: theme.field, 10)
    textPaint(title, 18, if hovered: theme.onAccent else: theme.text)

widget LivePageView() -> WidgetNode {.category = "demo", Region.}:
  let timers = currentUi().gui.build:
    row(gap = 24'px, align = AlignCenter):
      BigClock()
      FrameTicker()
  let cards = currentUi().gui.build:
    row(gap = 12'px):
      HoverCard( "live/a", "Alpha")
      HoverCard( "live/b", "Beta")
      HoverCard( "live/c", "Gamma")
      HoverCard( "live/d", "Delta")
  column(gap = 10'px):
    Section(  "Islands run alone"):
      timers
      hint("The clock and ticker re-run on their own timers; nothing around them runs.")
    Section(  "Live data, four times a second"):
      Sparkline()
    Section(  "Hover re-runs one card"):
      cards

widget MembersTable(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.members, g.membersSort, g.membersRow
  if g.members.value.len == 0:
    return hint("Team members you add appear here.")
  var rows: seq[seq[string]]
  for member in g.members.value:
    rows.add @[member.name, member.email, RoleNames[member.role], TeamNames[member.team],
               $member.hours]
  let order = sortedTableOrder(rows, g.membersSort.value)
  var widths = @[170'f32, 230, 160, 120, 90]
  let selectedPos = displayPos(order, g.membersRow.value)
  let gp = addr g
  let headBody: TableHeaderBody =
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Name", "Email", "Role", "Team", "Hours"]
      let headerId = childId("team/members", "header" & $col)
      if col == 1:
        result = plainHeader(currentUi(),  headerId, titles[col], w, shift = shift)
      else:
        result = gp[].membersSort.bound(sort):
          sortHeader(currentUi(),  headerId, titles[col], w, sort,
                     gp[].membersScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table( "team/members", widths, rows.len, scrollX,
                  g.membersScroll, selected = selectedPos,
                  visibleRows = clamp(rows.len, 2, 6),
                  headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 4))
  if pickedPos in 0 ..< order.len:
    g.membersRow := order[pickedPos]
  table

widget AnswerLine(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.answer
  hint(if g.answer.value.len == 0: "Dialog answers appear here." else: "Last answer: " & g.answer.value)

widget TeamPageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  column(gap = 10'px):
    Section(  "Team"):
      MembersTable( g)
      hint("Members are added through the Add team member dialog on the Dialogs page.")

func placementText(status: OverlayStatus): string =
  case status.placement
  of Inactive: ""
  of Pending: "Opening window…"
  of Positioned: "Positioned on the requested monitor"
  of LayerAnchored: "Anchored with Wayland layer-shell"
  of CompositorPlaced, Failed: status.detail
  of Closed: "Window closed"

widget ExternalOverlaysDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  let monitors = g.overlayMonitors
  if monitors.len == 0: return hint("No native overlay monitors are available.")
  g.overlayMonitor = clamp(g.overlayMonitor, 0, monitors.high)
  var labels: seq[string]
  for monitor in monitors: labels.add monitor.id
  let display = ComboBox(widgetId("overlays/monitor"), "overlays/monitor", labels, g.overlayMonitor)
  let monitor = monitors[g.overlayMonitor]
  let status = overlayStatus("overlays/popover")
  var dialog, anchorPressed, popoverPressed, popoverDone: bool
  let x = IntNumberField( "overlays/x", g.overlayX, minimum = 0, maximum = monitor.width - 1)
  let y = IntNumberField( "overlays/y", g.overlayY, minimum = 0, maximum = monitor.height - 1)
  let dialogButton = action(widgetId("overlays/open-dialog"), "Open dialog", dialog)
  let anchorButton = action(widgetId("overlays/open-anchor"), "Open anchored popover", anchorPressed)
  let popoverButton = action(widgetId("overlays/open-popover"), "Open popover at X/Y", popoverPressed)
  if dialog:
    # The message box has its own key, so report placement via its callback.
    let feedback = g.overlayFeedback
    let onStatus = proc(status: OverlayStatus) =
      if feedback != nil: feedback[] = status
    alert("This dialog is running in a separate process.",
      title = "External dialog", presentation = externalOverlay(onStatus))
  if anchorPressed or popoverPressed:
    g.overlayPopover = not g.overlayPopover or g.overlayPopoverAtAnchor != anchorPressed
    g.overlayPopoverAtAnchor = anchorPressed
  elif g.overlayPopover and pressedOutside(widgetId("overlays/popover"),
      widgetId("overlays/open-popover"), widgetId("overlays/open-anchor")) and
      status.placement != OverlayPlacement.Failed:
    g.overlayPopover = false
  if g.overlayPopover:
    let close = action(widgetId("overlays/close-popover"), "Close popover", popoverDone)
    if popoverDone: g.overlayPopover = false
    else:
      let anchor = if g.overlayPopoverAtAnchor: "overlays/open-anchor" else: "overlays/open-popover"
      let presentation = if g.overlayPopoverAtAnchor: externalOverlay()
                         else: externalOverlay(monitor.id, int32(g.overlayX), int32(g.overlayY))
      popover(widgetId("overlays/popover"), widgetId(anchor), close,
        title = "External popover", presentation = presentation)
  let units = if monitor.units == OverlayMonitorUnits.LogicalCoordinates: "logical coordinates" else: "physical pixels"
  var controls = @[display, row([Labeled( "X", x), Labeled( "Y", y)], gap = 8'px),
    row([dialogButton, anchorButton, popoverButton], gap = 8'px), hint(units)]
  if status.placement != OverlayPlacement.Inactive: controls.add hint(placementText(status))
  if g.overlayFeedback != nil and g.overlayFeedback[].placement != OverlayPlacement.Inactive:
    controls.add hint(placementText(g.overlayFeedback[]))
  column(controls, gap = 6'px)

proc dockLines(ui: var WidgetUi; lines: openArray[string]): WidgetNode =
  var nodes: seq[WidgetNode] = @[]
  for line in lines:
    nodes.add Label( line, size = 15, height = 24)
  column(nodes, gap = 2'px, padding = 4'px)

widget DockLogLines(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.activity
  dockLines(currentUi(),  g.activity.value)

proc dockBodyBox(ui: var WidgetUi; label: string): WidgetNode =
  let wid = widgetId("dockdemo/body/" & label)
  currentUi().gui.build:
    box(wid, id = wid, width = 200'px, height = 80'px):
      fill(theme.field, 6)
      textPaint(label, 15, theme.text)

widget DockDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  var galleryCopy = g
  var resetHit = false
  let resetBtn = action(widgetId("dockdemo/reset"), "Reset dock", resetHit)
  if resetHit:
    resetDock(currentUi(), "gallery-dock")
    g.note("Dock reset")
  let viewMenu = DockViewMenu(currentUi(), "dockdemo/View", "gallery-dock",
    layoutsDir = "layouts")
  var dockNode: WidgetNode
  var closedId, undockedId, dockedId, savedLayout, loadedLayout: string
  var appliedPreset = ""
  var dockedZone = DockZone.Center
  handleEvents:
    event DockPaneClosed(e):
      closedId = e.id
    event DockPaneUndocked(e):
      undockedId = e.id
    event DockPaneDocked(e):
      dockedId = e.id
      dockedZone = e.zone
    event DockLayoutSaved(e):
      savedLayout = e.name
    event DockLayoutLoaded(e):
      loadedLayout = e.name
    event DockPresetApplied(e):
      appliedPreset = e.preset
    dockNode = Dock("gallery-dock", gap = 8'px, radius = 12'f32):
      left "explorer", "Explorer", 240'px:
        dockBodyBox(currentUi(),  "Explorer body")
      right "inspector", "Inspector", 260'px, radius = 0:
        dockBodyBox(currentUi(),  "Inspector body")
      bottom "log", "Log", 150'px:
        DockLogLines( galleryCopy)
      center "canvas", "Canvas":
        dockBodyBox(currentUi(),  "Canvas body")
      center "preview", "Preview":
        dockBodyBox(currentUi(),  "Preview body")
  if closedId.len > 0:
    g.note("Dock pane closed: " & closedId)
  if undockedId.len > 0:
    g.note("Undocked pane into its own window: " & undockedId)
  if dockedId.len > 0:
    g.note("Redocked " & dockedId & " to " & $dockedZone)
  if savedLayout.len > 0:
    g.note("Saved dock layout: " & savedLayout)
  if loadedLayout.len > 0:
    g.note("Loaded dock layout: " & loadedLayout)
  if appliedPreset.len > 0:
    g.note("Dock preset applied: " & appliedPreset)
  column(gap = 8'px):
    row([resetBtn, viewMenu], gap = 8'px, align = AlignCenter)
    column([dockNode], height = 470'px)
widget DockPageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  column(gap = 10'px):
    hint("Five zones, draggable splitters, tabbed center panes.")
    hint("Undock a pane into its own window, then redock it as a tab or by replacing a pane.")
    hint("The View menu restores undocked/closed panes, applies presets, and saves layouts as NIF files.")
    DockDemo( g)
    hint("Replace closes the displaced pane. External minimize: Sway scratchpad. In-app: restore pill.")
widget DialogsPageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  let tail = currentUi().gui.build:
    box(widgetId("dialogs/tail"), id = widgetId("dialogs/tail"),
        width = 520'px, height = 120'px, shrink = 0):
      fill(theme.panel, 10)
      textPaint("End of the dialogs page", 16, theme.text,
                   insetArea(14, 10, 14, 0))
  column(gap = 10'px):
    Section(  "Dialogs are state"):
      ExternalDialogToggle( g)
      DialogLaunchers( g)
      AnswerLine( g)
      hint("Each dialog is a watched value; the modal appears because a widget watches it.")
      hint("In-app dialogs replay the fade and slide each time they open.")
    Section(  "Window decoration"):
      hint("The Decorated... launcher opens a dialog with generic minimize/fullscreen/close decoration.")
      hint("External windows: minimize moves the helper window to the Sway scratchpad (restore with $mod+minus); fullscreen toggles the native window.")
      hint("In-app: minimize collapses the dialog to a restore pill at the bottom-left.")
    Section(  "External windows"):
      ExternalOverlaysDemo( g)
    Section(  "The four kinds"):
      hint("Add team member: a form body with validation - Accept stays open until the draft is valid.")
      hint("Alert: a single OK, dismissable by Escape or by clicking the backdrop.")
      hint("Confirm: a destructive action - Cancel and dismissal both keep the files.")
      hint("Prompt: a text field, Enter accepts while it is focused.")
      hint("Copy & toast: no dialog - copies to the clipboard and floats a toast instead.")
    Section(  "In-app closing animation"):
      hint("Accept, Cancel, Escape and backdrop click all run the same exit fade.")
      hint("While the exit runs, the app behind stays blocked - clicks and wheel alike - until DialogClosed.")
    Section(  "Wheel over a modal"):
      hint("Hover the open dialog and scroll: this page does not move. The modal masks the wheel the same way it masks clicks.")
      hint("Close the dialog and the same wheel scrolls this page again; the tail card sits at the bottom.")
    tail

const
  SymbolLines = ["✓ done   ✗ failed   ⚠ warning   ⚙ settings   ★ starred   ♥ liked",
    "← → ↑ ↓ ↔ ⇧ ⌘ ⌥ ⌫ ⏎   ▲ ▼ ◀ ▶ ▴ ▾ ● ○ ■ □ ◆ ◇",
    "× ÷ ± ≤ ≥ ≠ ≈ ∞ √ ∑ ∏ ∫ ∂ π µ Ω   ½ ¼ ¾ ‰ °",
    "€ £ ¥ ¢ ₿ ₹ ₽   “quotes” ‘single’ «guillemets» — en–dash … ellipsis",
    "Ελληνικά · Кириллица · Ünïcödé · ﬁ ligature · ☀ ☁ ☂ ☃ ♪ ♫ ✈ ✉ ✎"]
  RowKinds = ["Inbox", "Drafts", "Review", "Shipped", "Archive"]

widget ScrollReadout(key: string) -> WidgetNode {.category = "demo", Region.}:
  rt.note(ScrollRead, widgetId(key))
  let metrics = rt.scrollMetrics(widgetId(key))
  hint(&"Offset {int(metrics.offset)} of {int(max(0, metrics.content - metrics.page))} px · content {int(metrics.content)} px")

widget StarRow(g: var Gallery, index: int) -> WidgetNode {.category = "demo", Region.}:
  watches g.stars[index]
  let starred = g.stars[index].value
  var toggle = false
  let id = widgetId("scroll/row/" & $index)
  let hovered = hovered(id)
  let star = action(widgetId("scroll/star/" & $index), if starred: "★" else: "☆", toggle,
    selected = starred, width = 44'px)
  if toggle:
    g.stars[index] := not starred
    g.note((if starred: "Unstarred row " else: "Starred row ") & $(index + 1))
  let theme = theme
  let title = &"Row {index + 1} · {RowKinds[index mod RowKinds.len]}"
  let detail = (if starred: "★ starred" else: "○ not starred") & (if index mod 3 == 0: "  ⚠ needs review" else: "  ✓ ok")
  let text = currentUi().gui.build:
    box(id, id = id, width = 520'px, height = 44'px):
      fill(if hovered: theme.border else: theme.field, 8)
      textPaint(title, 16, theme.text, insetArea(14, 0, 200, 0))
      textPaint(detail, 14, if starred: theme.accent else: theme.muted, insetArea(260, 0, 10, 0))
  row(gap = 8'px, align = AlignCenter):
    text
    star

widget StarCount(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  var count = 0
  for star in g.stars:
    watch(currentUi(), star)
    if star.value: inc count
  Badge( &"★ {count} starred")

widget SymbolSampler() -> WidgetNode {.category = "demo", Region.}:
  var lines: seq[WidgetNode]
  for line in SymbolLines:
    lines.add Label( line, size = 16, height = 28)
  for size in [11'f32, 13, 15, 18, 22, 28]:
    lines.add Label( &"{int(size)} px · The quick brown fox ✓ 0123456789 → ★", size = size,
      height = size * 1.6 + 6)
  column(lines, gap = 2'px)

widget NestedList(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  scrollArea("scroll/nested", g.nestedScroll, 480, 180):
    var lines: seq[WidgetNode]
    for i in 0 ..< 30:
      lines.add Label( &"Nested line {i + 1}  " & SymbolLines[i mod SymbolLines.len][0 ..< 24],
        size = 14, height = 26)
    column(lines, gap = 0'px, padding = 6'px)

widget ScrollContent(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  var rows: seq[WidgetNode]
  for index in 0 ..< g.stars.len:
    rows.add StarRow( g, index)
  let starRows = column(rows, gap = 6'px)
  let toggles = currentUi().gui.build:
    row(gap = 16'px, align = AlignCenter):
      VsyncToggle( g)
      WifiSwitch( g)
      ConnectionBadge( g)
  let pickers = currentUi().gui.build:
    row(gap = 16'px, align = AlignStart):
      BackendPicker( g)
      QuantityField( g)
  column(gap = 10'px, padding = 4'px):
    Section(  "Controls inside the scroll area"):
      toggles
      Counter( g)
      pickers
      NameField( g)
      hint("The dropdown opens above the clip; hidden controls ignore the pointer.")
    Section(  "A table with its own scrollbar"):
      InventoryTable( g)
    Section(  "A scroll area inside a scroll area"):
      NestedList( g)
      ScrollReadout( "scroll/nested")
    Section(  "Symbols and sizes"):
      SymbolSampler()
    Section(  "Rows that each watch their own star"):
      starRows

widget ScrollPageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  let header = currentUi().gui.build:
    row(gap = 12'px, align = AlignCenter):
      ScrollReadout( "scroll/page")
      StarCount( g)
  let area = scrollArea("scroll/page", g.pageScroll, 820, 560):
    ScrollContent( g)
  column(gap = 8'px):
    header
    area

widget ColorPreview(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.pickColor
  let ink = quantize8(g.pickColor.value)
  let theme = theme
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
  box(widgetId("color/preview"), id = widgetId("color/preview"),
      width = 420'px, height = 150'px, shrink = 0):
    command

widget ColorReadout(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.pickColor
  let ink = quantize8(g.pickColor.value)
  let okl = srgbToOklch(ink)
  let lum = relativeLuminance(ink)
  let vsWhite = 1.05'f32 / (lum + 0.05'f32)
  let vsBlack = (lum + 0.05'f32) / 0.05'f32
  let textInk = if vsWhite >= vsBlack: "white" else: "black"
  column([
    Label( &"Hex {formatHex(ink)} - Oklch L {okl.l * 100:.1f}% C {okl.c:.3f} h {okl.h:.0f} deg"),
    hint(&"Relative luminance {lum:.3f} - text on this color reads best in {textInk} (contrast {max(vsWhite, vsBlack):.1f}:1)")],
    gap = 2'px)

widget PaletteFileBar(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.palettePath
  let field = g.palettePath.bound(path):
    TextField(widgetId("color/palette-path"), path, "Palette file", width = 280)
  var save, load = false
  let saveButton = action(widgetId("color/palette-save"), "Save palette", save)
  let loadButton = action(widgetId("color/palette-load"), "Load palette", load)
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

widget ColorPageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.pickColor, g.palette
  var ink = g.pickColor.value
  var pal = g.palette.value
  # the picker is built inside the scroll region: built outside and
  # handed in as a node, it does not paint at all (verified by pixel
  # probe: bounds resolve, but no commands reach the canvas)
  scrollArea("color/page", g.colorScroll, 820, 560):
    let picker = ColorPicker( "color/picker", ink, pal)
    let content = currentUi().gui.build:
      column(gap = 10'px, padding = 4'px):
        Section(  "Color picker"):
          picker
          hint("Win98 Paint layout: click a swatch to pick it, Alt+click stores the current color in that slot, Add color appends it.")
        hint("The square is Saturation by Luminance (HSL) at the current hue: drag in the square for Sat/Lum, drag the rainbow strip for Hue -- or type Hue/Sat/Lum, Red/Green/Blue or Hex. Alpha keeps its slider.")
        Section(  "Preview"):
          ColorPreview( g)
          ColorReadout( g)
        Section(  "Palette file"):
          PaletteFileBar( g)
          hint("Plain text, one #RRGGBB per line (alpha as #RRGGBBAA). The default palette is PICO-8.")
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
  let theme = theme
  let accent = variant == pvAccent
  let titleInk = if accent: theme.onAccent else: theme.text
  let bodyInk = if accent: theme.onAccent else: theme.muted
  currentUi().gui.build:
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
      textPaint(title, 16, titleInk, localArea(rect(14, 10, 232, 24)))
      textPaint(body, 14, bodyInk, localArea(rect(14, 40, 232, 52)))

proc radiusPanel(ui: var WidgetUi; key: string; radius: float32): WidgetNode {.gcsafe.} =
  let id = widgetId(key)
  let theme = theme
  currentUi().gui.build:
    box(id, id = id, width = px(190), height = px(72), shrink = 0):
      fill(theme.panel, radius)
      OutlineRoundedRect(roundedStroke: theme.border, cornerRadius: radius,
                         area: insetArea(0.5, 0.5, 0.5, 0.5))
      textPaint($int(radius) & "px radius", 15, theme.text,
                   localArea(rect(12, 24, 166, 24)))

widget CardsPage(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  let panelRow1 = currentUi().gui.build:
    row(gap = 12'px, align = AlignStart):
      panelCard(currentUi(),  "cards/shadow-outline", "Shadow + outline",
                "Panel with drop shadow, fill and border - the popover and dialog look.",
                pvShadowOutline)
      panelCard(currentUi(),  "cards/outline", "Outline",
                "Panel fill with a border, no shadow.", pvOutline)
      panelCard(currentUi(),  "cards/fill-only", "Fill only",
                "Panel fill with no border and no shadow.", pvFillOnly)
  let panelRow2 = currentUi().gui.build:
    row(gap = 12'px, align = AlignStart):
      panelCard(currentUi(),  "cards/outline-only", "Outline only",
                "Border with nothing behind it.", pvOutlineOnly)
      panelCard(currentUi(),  "cards/plain", "Plain",
                "No fill, no outline, no shadow - just the content.", pvPlain)
      panelCard(currentUi(),  "cards/accent", "Accent",
                "Accent fill with a darker outline.", pvAccent)
  let radii = currentUi().gui.build:
    row(gap = 12'px, align = AlignStart):
      radiusPanel(currentUi(),  "cards/r0", 0)
      radiusPanel(currentUi(),  "cards/r6", 6)
      radiusPanel(currentUi(),  "cards/r12", 12)
      radiusPanel(currentUi(),  "cards/r20", 20)
  var fired = false
  let plainCard = Card( "Plain card",
    Label(  "Card is a title row and a body - no paint of its own.", height = 40))
  let actionCard = Card( "Card with actions",
    Label(  "Actions sit at the top-right, opposite the title.", height = 40),
    action(widgetId("cards/card-action"), "Action", fired))
  let sliderRow = g.volume.bound(value):
    row([Slider(widgetId("cards/slider"), "cards/slider", value,
                0.0, 1.0, 0.05).withSizing(grow = 1),
         Label( &"{value * 100:.0f}%", muted = true)],
        gap = 10'px, align = AlignCenter).withSizing(grow = 1)
  let controlsCard = Card( "Card with controls", sliderRow)
  if fired: g.note("Card action pressed")
  let statCards = currentUi().gui.build:
    row(gap = 12'px):
      StatCard( "Frames", "60 fps", "last second")
      StatCard( "Regions", "128", "12 skipped")
      StatCard( "Damage", "3 rects", "this frame")
  column(gap = 10'px):
    Section(  "Panels"):
      panelRow1
      panelRow2
      radii
      hint("One box per card, paint picked per variant: shadow, fill and outline combine freely (fill(ink, radius), outline(ink), PaintRoundedShadow).")
    Section(  "Cards"):
      row([plainCard, actionCard, controlsCard], gap = 16'px, align = AlignStart)
      hint("Card itself paints nothing - put it on a panel from the row above, or leave it plain like this.")
    Section(  "Stat cards"):
      statCards
      hint("StatCard is the Overview header strip: label, big value, muted hint, no panel either.")

const TablesColumnTitles = ["Item", "Category", "Units", "Status"]

widget TablesReadout(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.tablesSort, g.tablesRow, g.tablesPicked
  let sort = g.tablesSort.value
  let sortLine = if not sort.active: "No sort · rows in their original order."
    elif sort.column in 0 ..< TablesColumnTitles.len:
      "Sorted by " & TablesColumnTitles[sort.column] & " " &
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
  column([hint(sortLine), hint(selectionLine), hint(pickedLine)], gap = 2'px)

widget TablesMainTable(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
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
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      if col == 0:
        result = gp[].tablesSort.bound(sort):
          sortHeader(currentUi(),  childId("tables/main", "header0"), "Item", w,
                     sort, gp[].tablesScroll, 0, shift = shift,
                     leading = proc(): WidgetNode {.closure.} =
                       Icon(IconPackage, size = 16, muted = not itemActive))
      elif col == 1:
        result = TableHeaderCell(childId("tables/main", "header1"), "",
                                  w, sortable = false, shift = shift,
                                  leading = proc(): WidgetNode {.closure.} =
                                    gp[].tablesCategory.bound(sel):
                                      ComboBox(widgetId("tables/main/filter"),
                                               "tables/main/filter",
                                               CategoryNames, sel,
                                               width = w - 36,
                                               height = 36'px),
                                  trailing = TableAdornerBody(nil))
      elif col == 2:
        result = gp[].tablesSort.bound(sort):
          sortHeader(currentUi(),  childId("tables/main", "header2"), "Units", w,
                     sort, gp[].tablesScroll, 2, shift = shift,
                     trailing = proc(): WidgetNode {.closure.} =
                       Icon(IconTrendingUp, size = 16, muted = not unitsActive))
      else:
        result = TableHeaderCell(childId("tables/main", "header3"), "Status",
                                  w, sortable = false, shift = shift,
                                  leading = TableAdornerBody(nil),
                                  trailing = proc(): WidgetNode {.closure.} =
                                    Icon(IconTriangleAlert, size = 16)).tip(
          childId("tables/main", "header3"), "Some stock counts are zero")
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table( "tables/main", widths, rows.len, scrollX, g.tablesScroll,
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

widget TablesControls(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.tablesVisible
  var clearSort, unitsDesc, clearSelection = false
  let field = g.tablesVisible.bound(value):
    IntNumberField( "tables/visible", value, 1, 2, 14)
  let buttons = currentUi().gui.build:
    row(gap = 8'px, align = AlignCenter):
      action(widgetId("tables/clear-sort"), "Clear sort", clearSort)
      action(widgetId("tables/units-desc"), "Units descending", unitsDesc)
      action(widgetId("tables/clear-selection"), "Clear selection", clearSelection)
  if clearSort: g.tablesSort := TableSort()
  if unitsDesc:
    g.tablesSort := TableSort(column: 2, active: true, descending: true)
    g.tablesScroll.offset = 0
  if clearSelection: g.tablesRow := -1
  row(gap = 16'px, align = AlignCenter):
    column([hint("Rows per page (visibleRows)"), field], gap = 2'px)
    buttons

widget TablesFilterBar(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.tablesFilterText
  let field = g.tablesFilterText.bound(text):
    TextField(widgetId("tables/filter"), text, "Filter items", width = 280)
  Labeled( "Filter (type zzzz to empty the table)", field)

widget TablesFilterCount(g: Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.tablesFilterText
  let shown = g.visibleItems(g.tablesFilterText.value, 0).len
  hint(if shown == 0: "0 rows handed over · the table shows its empty message."
    else: &"Handing {shown} of {g.inventory.len} rows to the table")

widget TablesFilteredTable(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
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
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Item", "Category", "Units"]
      result = gp[].tablesFilterSort.bound(sort):
        sortHeader(currentUi(),  childId("tables/filtered", "header" & $col), titles[col],
                   w, sort, gp[].tablesFilterScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table( "tables/filtered", widths, rows.len, scrollX,
                  g.tablesFilterScroll, selected = selectedPos,
                  visibleRows = 5, headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 2))
  if pickedPos in 0 ..< origOrder.len:
    g.tablesFilterRow := origOrder[pickedPos]
    g.note("Filtered table row: " & rows[order[pickedPos]][0])
  table

const WideSuppliers = ["Acme", "Globex", "Initech", "Umbrella"]

widget WideTableDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.wideWidths, g.wideRow
  let titles = ["Item", "Category", "Units", "Status", "Location", "Supplier"]
  let gp = addr g
  let headBody: TableHeaderBody =
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      result = gp[].wideWidths.bound(ws):
        var cell: WidgetNode
        cell = TableHeaderCell(childId("tables/wide", "header" & $col),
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
               "Aisle " & $(index div 8 + 1), WideSuppliers[index mod 4]]
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table( "tables/wide", ws, rows.len, g.wideScrollX,
                  g.wideScrollY, selected = g.wideRow.value,
                  viewportWidth = 640'f32, visibleRows = 6,
                  headerCell = headBody,
                  cell = cellBody(rows, @[], g.wideRow.value, rightAlignCol = 2))
  if pickedPos in 0 ..< rows.len:
    g.wideRow := pickedPos
    g.note("Wide table row: " & rows[pickedPos][0])
  table

widget NumericTableDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.numericSort, g.numericRow
  let rows = @[@["Ada Lovelace", "9"], @["Charles Babbage", "10"],
               @["Grace Hopper", "100"], @["Alan Turing", "2"],
               @["Katherine Johnson", "9"], @["Edsger Dijkstra", "20"]]
  let order = sortedTableOrder(rows, g.numericSort.value)
  var widths = @[200'f32, 110]
  let selectedPos = displayPos(order, g.numericRow.value)
  let gp = addr g
  let headBody: TableHeaderBody =
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Name", "Score"]
      result = gp[].numericSort.bound(sort):
        sortHeader(currentUi(),  childId("tables/numeric", "header" & $col), titles[col],
                   w, sort, gp[].numericScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table( "tables/numeric", widths, rows.len, scrollX,
                  g.numericScroll, selected = selectedPos,
                  visibleRows = 6, headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 1))
  if pickedPos in 0 ..< order.len:
    g.numericRow := order[pickedPos]
    g.note("Numeric table row: " & rows[order[pickedPos]][0])
  table

widget RaggedTableDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.raggedSort, g.raggedRow
  let rows = @[@["Ada"], @["Babbage", "87", "past the last column"],
               @["Hopper", "98"], @["A name far too long for its column", "90"],
               @["Turing", "90"]]
  let order = sortedTableOrder(rows, g.raggedSort.value)
  var widths = @[180'f32, 100]
  let selectedPos = displayPos(order, g.raggedRow.value)
  let gp = addr g
  let headBody: TableHeaderBody =
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Name", "Score"]
      result = gp[].raggedSort.bound(sort):
        sortHeader(currentUi(),  childId("tables/ragged", "header" & $col), titles[col],
                   w, sort, gp[].raggedScroll, col, shift = shift)
  var scrollX: ScrollPosition
  var pickedPos = -1
  var table: WidgetNode
  handleEvents:
    event Picked(e):
      pickedPos = e.index
    table = Table( "tables/ragged", widths, rows.len, scrollX,
                  g.raggedScroll, selected = selectedPos,
                  visibleRows = 5, headerCell = headBody,
                  cell = cellBody(rows, order, selectedPos, rightAlignCol = 1))
  if pickedPos in 0 ..< order.len:
    g.raggedRow := order[pickedPos]
    g.note("Ragged table row: " & rows[order[pickedPos]][0])
  table

widget EmptyTableDemo(g: var Gallery) -> WidgetNode {.category = "pages", Region.}:
  watches g.emptySort
  var widths = @[180'f32, 100]
  let gp = addr g
  let headBody: TableHeaderBody =
    proc( col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      let titles = ["Name", "Score"]
      result = gp[].emptySort.bound(sort):
        sortHeader(currentUi(),  childId("tables/empty", "header" & $col), titles[col],
                   w, sort, gp[].emptyScroll, col, shift = shift)
  var scrollX: ScrollPosition
  Table( "tables/empty", widths, 0, scrollX, g.emptyScroll,
        visibleRows = 3, headerCell = headBody,
        cell = proc( row, col: int;
                    shift, width: float32): WidgetNode {.closure.} =
          WidgetNode())

widget TablesPageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  let main = TablesMainTable( g)
  let readout = TablesReadout( g)
  let controls = TablesControls( g)
  let wide = WideTableDemo( g)
  let numeric = NumericTableDemo( g)
  let filterBar = TablesFilterBar( g)
  let filterCount = TablesFilterCount( g)
  let filtered = TablesFilteredTable( g)
  let empty = EmptyTableDemo( g)
  let ragged = RaggedTableDemo( g)
  let edgeCases = currentUi().gui.build:
    row(gap = 24'px, align = AlignStart):
      column([hint("Empty: no rows handed in"), empty], gap = 4'px)
      column([hint("Ragged: short, extra and over-long cells"), ragged], gap = 4'px)
  column(gap = 10'px):
    Section(  "Sort, select, scroll"):
      main
      readout
      controls
      hint("Headers are integrated cells, not buttons: hover lifts them, the sorted column tints, the arrow marks direction.")
      hint("Category's header is a combobox that filters the column. Item wears its icon left, Units right; Status has an alert icon.")
      hint("Wheel over the table scrolls just the table; drag the thumb on the right too.")
      hint("Tab stops on the built rows: Enter or Space selects the focused one, accent outline and all.")
      hint("Selection is the original row index, so resorting keeps it on the same data. Picked fires only on change.")
    Section(  "Horizontal scrolling, resizable columns"):
      wide
      hint("The bottom bar (or a sideways wheel) slides smoothly through the 640px viewport, partial columns clipped at both edges.")
      hint("Drag any header's right edge to resize it; widths are caller-owned, so they survive sorting and scrolling.")
    Section(  "Numeric sorting, stable ties"):
      numeric
      hint("A pair compares as numbers when both cells parse as floats (2 < 9 < 10 < 100), else as text.")
      hint("Equal scores keep their original order in both directions: Ada (9) stays ahead of Katherine (9).")
    Section(  "Filtering is the caller's job"):
      filterBar
      filterCount
      filtered
      hint("The table renders exactly the rows it is handed; narrowing the inventory happens in the widget above.")
    Section(  "Empty and ragged rows"):
      edgeCases
      hint("Short rows leave the missing cells blank; cells past the last column never paint; long text clips.")

widget PageView(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.page
  ## one region hosts every tab's filling scroller, so its scroll state
  ## would carry across tabs: switching pages starts at the top (snap,
  ## no spring travel across the new document)
  if g.shownPage != g.page.value:
    g.shownPage = g.page.value
    rt.scrollTo(rt.currentRegion(), 0'f32)
  let page = case g.page.value
    of Overview: OverviewPage( g)
    of Controls: ControlsPage( g)
    of TextPage: TextPageView( g)
    of DataPage: DataPageView( g)
    of LivePage: LivePageView()
    of TeamPage: TeamPageView( g)
    of ScrollPage: ScrollPageView( g)
    of ColorPage: ColorPageView( g)
    of Cards: CardsPage( g)
    of DialogsPage: DialogsPageView( g)
    of TablesPage: TablesPageView( g)
    of DockPage: DockPageView( g)
  column(grow = 1, overflowY = OverflowMode.Auto):
    page

proc closeDialog(g: var Gallery; answer: string) =
  g.dialog := NoDialog
  if answer.len > 0:
    g.answer := answer
    g.note(answer)

widget MemberEditor(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  g.form.bound(form): MemberFields( form)

widget ActiveDialog(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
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
  let enter = input.hasKey(Enter)
  case shown
  of MemberDialog:
    title = "Add team member"
    body.add MemberEditor( g)
    footer.add action(widgetId("dialog/accept"), "Add member", accept, selected = true)
  of AlertDialog:
    title = "Build finished"
    body.add [Label( "The build finished without warnings."), hint("412 files, 3.1 s")]
    footer.add action(widgetId("dialog/accept"), "OK", accept, selected = true)
  of ConfirmDialog:
    title = "Delete files"
    body.add Label( "Delete the 3 selected files?")
    footer.add action(widgetId("dialog/accept"), "Delete", accept, selected = true)
  of PromptDialog:
    title = "New folder"
    let field = g.folder.bound(text):
      TextField(widgetId("dialog/folder"), text, width = 380)
    body.add Labeled( "Name the new folder:", field)
    footer.add action(widgetId("dialog/accept"), "Create", accept, selected = true)
    if enter and focused(widgetId("dialog/folder")): accept = true
  of DecoratedDialog:
    title = "Decorated dialog"
    body.add Label( "This dialog carries generic window decoration: minimize, fullscreen and close.")
    body.add hint("External: minimize sends the helper window to the Sway scratchpad; fullscreen toggles the native window. In-app: minimize collapses to a restore pill.")
    footer.add action(widgetId("dialog/accept"), "OK", accept, selected = true)
  of NoDialog: discard
  if shown != AlertDialog:
    footer.insert(action(widgetId("dialog/cancel"), "Cancel", cancel), 0)
  let presentation = if g.externalDialogs.value: externalOverlay() else: OverlayPresentation()
  handleEvents:
    event DialogDismissed(e):
      dismissReason = e.reason
    event DialogClosed:
      gone = true
    discard Modal( "gallery/dialog", title, body, footer,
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
    g.closeDialog(overlayStatus("gallery/dialog").detail)
  elif cancel or dismissReason.len > 0:
    g.closeDialog(if shown == ConfirmDialog: "Kept the files" else: "Cancelled")
  WidgetNode()

widget Shortcuts(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  for stroke in input.keys:
    case stroke:
    of Letter(ch):
      if stroke.ctrl:
        case ch
        of '+', '=':
          g.count := g.count.value + 1
          g.note("Count changed to " & $g.count.value)
        of '-':
          g.count := g.count.value - 1
          g.note("Count changed to " & $g.count.value)
        else: discard
      if stroke.alt and ch in {'1' .. '9', '0'}:
        let index = if ch == '0': 9 else: ord(ch) - ord('1')
        if index <= ord(high(Page)): g.page := Page(index)
    else:
      discard
  WidgetNode()

widget GalleryApp(g: var Gallery) -> WidgetNode {.category = "demo", Region.}:
  watches g.themeIndex
  let nextTheme = galleryTheme(g.themeIndex.value)
  if theme != nextTheme:
    theme = nextTheme
    requestFrame()
  discard Shortcuts( g)
  discard ActiveDialog( g)
  column(gap = 16'px, padding = 20'px):
    Header( g)
    row(gap = 20'px, grow = 1, limits = SizeLimits(min: px(0))):
      Sidebar( g)
      PageView( g)
