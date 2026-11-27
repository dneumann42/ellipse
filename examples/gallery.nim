## Widget Gallery -- a tour of the ellipse_ui standard widget set.
##
## Every widget the library ships, on one scrolling page that drives
## module-owned state through the immediate-mode round trip, plus a modal
## form (`gallery/memberform`) that puts most of them in a dialog at once,
## and the quick popups of `ellipse_ui/dialogs` -- each of which can open
## over the page or in a window of its own.
##
## Run:   make run_gallery
##        F1 in the window for the debug overlay

import ellipse_ui

import gallery/memberform

# --- demo state: every value below is owned by this app, mutated through
# the immediate-mode round trip of the widget calls in `drawGallery` --------

var count = 0
var largeCount = false
var showIntro = true

var vsync = true
var wifi = false

var backend = 1
var modules: Selection = bit(0) or bit(2)

var artist {.threadvar.}: string
var notes {.threadvar.}: string

var quantity = 2
var volume = 0.5

var themeIndex = 0

var ownWindow = false      ## dialogs open as their own windows
var lastAnswer {.threadvar.}: string

var backends {.threadvar.}: seq[string]
var moduleNames {.threadvar.}: seq[string]
var tabNames {.threadvar.}: seq[string]
var themeNames {.threadvar.}: seq[string]

var inventorySort, memberSort: TableSort
var selectedInventory = -1

const inventoryCategories = ["Hardware", "Office", "Workshop"]
const inventoryNames = ["Cable ties", "Labels", "Storage bins", "Tape",
                        "Fasteners", "Markers", "Clamps", "Gloves"]

proc fillLists() =
  backends.add "OpenGL"
  backends.add "Vulkan"
  backends.add "Software"
  moduleNames.add "Render"
  moduleNames.add "Audio"
  moduleNames.add "Input"
  moduleNames.add "Networking"
  moduleNames.add "Logging"
  tabNames.add "Stats"
  tabNames.add "Session"
  tabNames.add "Actions"
  themeNames.add "Classic (system)"
  themeNames.add "Light"
  themeNames.add "High contrast"
  themeNames.add "Warm sepia"
  themeNames.add "Dark"

# --- themes ------------------------------------------------------------------
# Presets layered over the library default; every widget reads `activeTheme`
# while it renders, so `setTheme` restyles the whole gallery from the next
# declaration on (the next frame repaints everything anyway).

func classicTheme(dark: bool): Theme =
  result = defaultTheme()
  result.palette = if dark:
    Palette(
      bg: rgb(32, 35, 42),
      panelBg: rgb(47, 51, 61),
      panelBorder: rgb(101, 110, 128),
      buttonBg: rgb(58, 63, 75),
      buttonHoverBg: rgb(71, 79, 95),
      buttonPressBg: rgb(39, 44, 56),
      fieldBg: rgb(27, 30, 38),
      selectedBg: rgb(47, 70, 104),
      accent: rgb(155, 193, 249),
      textColor: rgb(242, 243, 247),
      dimColor: rgb(176, 184, 199),
      labelColor: rgb(209, 215, 227),
      onAccent: rgb(16, 30, 55),
      shadow: rgb(0, 0, 0, 130))
  else:
    Palette(
      bg: rgb(224, 221, 213),
      panelBg: rgb(212, 208, 200),
      panelBorder: rgb(127, 123, 114),
      buttonBg: rgb(221, 217, 208),
      buttonHoverBg: rgb(237, 233, 224),
      buttonPressBg: rgb(199, 195, 185),
      fieldBg: rgb(255, 255, 252),
      selectedBg: rgb(185, 207, 239),
      accent: rgb(26, 65, 131),
      textColor: rgb(25, 25, 22),
      dimColor: rgb(76, 73, 67),
      labelColor: rgb(48, 46, 40),
      onAccent: rgb(255, 255, 255),
      shadow: rgb(25, 24, 23, 100))
  result.relief = ReliefStyle(
    light: (if dark: rgb(117, 126, 146) else: rgb(255, 254, 249)),
    shade: (if dark: rgb(17, 20, 27) else: rgb(108, 104, 95)),
    titleStart: (if dark: rgb(24, 42, 83) else: rgb(17, 42, 111)),
    titleEnd: (if dark: rgb(54, 79, 131) else: rgb(67, 121, 187)),
    titleText: rgb(255, 255, 255))
  result.radii = Radii(
    button: 3, field: 3, check: 2, tick: 1, inner: 2, item: 2,
    panel: 4, popover: 4, popoverShadow: 4, tab: 4, tabPanel: 3,
    card: 4, pill: 3, switch: 4, switchKnob: 2)
  result.text.h1 = 26
  result.text.h2 = 21
  result.text.button = 18
  result.text.menu = 16
  result.metrics.headingPadH2 = 12
  result.metrics.toolbarHeight = 34
  result.metrics.popoverOffset = 2
  result.scrollbar = ScrollbarStyle(
    width: 15, margin: 3, radius: 2, minThumb: 30,
    track: (if dark: rgb(31, 34, 42) else: rgb(194, 191, 182)),
    thumb: result.palette.buttonBg,
    thumbHot: result.palette.buttonHoverBg)

func lightTheme(): Theme =
  var t = defaultTheme()
  t.palette = Palette(
    bg: rgb(244, 245, 248),
    panelBg: rgb(255, 255, 255),
    panelBorder: rgb(208, 212, 222),
    buttonBg: rgb(226, 230, 238),
    buttonHoverBg: rgb(203, 210, 224),
    buttonPressBg: rgb(178, 187, 206),
    fieldBg: rgb(255, 255, 255),
    selectedBg: rgb(206, 221, 248),
    accent: rgb(46, 92, 190),
    textColor: rgb(24, 27, 34),
    dimColor: rgb(116, 122, 138),
    labelColor: rgb(72, 78, 94),
    onAccent: rgb(255, 255, 255),
    shadow: rgb(20, 24, 40, 60),
  )
  t.scrollbar = ScrollbarStyle(
    width: 10.0, margin: 4.0, radius: 5.0, minThumb: 28.0,
    track: rgb(226, 229, 238, 150),
    thumb: rgb(150, 158, 176, 190),
    thumbHot: rgb(112, 122, 145, 230))
  t

func contrastTheme(): Theme =
  var t = defaultTheme()
  t.palette = Palette(
    bg: rgb(0, 0, 0),
    panelBg: rgb(8, 8, 8),
    panelBorder: rgb(255, 255, 255),
    buttonBg: rgb(24, 24, 24),
    buttonHoverBg: rgb(64, 64, 64),
    buttonPressBg: rgb(130, 130, 130),
    fieldBg: rgb(0, 0, 0),
    selectedBg: rgb(0, 0, 128),
    accent: rgb(255, 214, 0),
    textColor: rgb(255, 255, 255),
    dimColor: rgb(208, 208, 208),
    labelColor: rgb(235, 235, 235),
    onAccent: rgb(0, 0, 0),
    shadow: rgb(0, 0, 0, 0),
  )
  t.radii = Radii(  ## sharp edges everywhere -- except the switch pill
    button: 0.0, field: 0.0, check: 0.0, tick: 0.0, inner: 0.0,
    item: 0.0, panel: 0.0,
    popover: 0.0, popoverShadow: 0.0, tab: 0.0, tabPanel: 0.0,
    card: 0.0, pill: 0.0, switch: 12.0, switchKnob: 8.0,
  )
  t.scrollbar = ScrollbarStyle(
    width: 12.0, margin: 4.0, radius: 0.0, minThumb: 32.0,
    track: rgb(24, 24, 24, 200),
    thumb: rgb(255, 214, 0, 230),
    thumbHot: rgb(255, 255, 255, 255))
  t

func warmTheme(): Theme =
  var t = defaultTheme()
  t.palette = Palette(
    bg: rgb(28, 24, 20),
    panelBg: rgb(42, 36, 30),
    panelBorder: rgb(82, 68, 52),
    buttonBg: rgb(72, 60, 46),
    buttonHoverBg: rgb(98, 82, 62),
    buttonPressBg: rgb(46, 38, 29),
    fieldBg: rgb(34, 29, 24),
    selectedBg: rgb(92, 74, 52),
    accent: rgb(224, 164, 78),
    textColor: rgb(240, 230, 214),
    dimColor: rgb(156, 140, 118),
    labelColor: rgb(200, 184, 158),
    onAccent: rgb(26, 22, 18),
    shadow: rgb(0, 0, 0, 80),
  )
  t.scrollbar = ScrollbarStyle(
    width: 10.0, margin: 4.0, radius: 5.0, minThumb: 28.0,
    track: rgb(20, 17, 14, 140),
    thumb: rgb(150, 128, 96, 180),
    thumbHot: rgb(200, 170, 120, 235))
  t

proc applyTheme(dark = systemDarkMode()) =
  case themeIndex
  of 1: setTheme(lightTheme())
  of 2: setTheme(contrastTheme())
  of 3: setTheme(warmTheme())
  of 4: setTheme(defaultTheme())
  else: setTheme(classicTheme(dark))

proc galleryAppearance(dark: bool) =
  applyTheme(dark)

proc resetAll() =
  count = 0
  largeCount = false
  showIntro = true
  vsync = true
  wifi = false
  backend = 1
  modules = bit(0) or bit(2)
  artist = "Ada Lovelace"
  notes = ""
  quantity = 2
  volume = 0.5
  themeIndex = 0
  inventorySort = TableSort()
  memberSort = TableSort()
  selectedInventory = -1
  applyTheme()

func inventoryName(row: int): string =
  inventoryNames[row mod inventoryNames.len] & " " & $(row + 1)

func inventoryCategory(row: int): string =
  inventoryCategories[row mod inventoryCategories.len]

func inventoryUnits(row: int): int =
  (row * 17 + 9) mod 101

proc inventoryTable() =
  let action = dataTable(hashId("inventory"), [
    tableColumn("Item", grow(180)),
    tableColumn("Category", grow(120)),
    tableColumn("Units", fixedPx(90), right)], 120,
    cell = proc(row, column: int) =
      case column
      of 0: tableText(inventoryName(row))
      of 1: tableText(inventoryCategory(row))
      else: tableText($inventoryUnits(row)),
    sort = inventorySort,
    compare = proc(a, b, column: int): int =
      case column
      of 0: cmp(inventoryName(a), inventoryName(b))
      of 1: cmp(inventoryCategory(a), inventoryCategory(b))
      else: cmp(inventoryUnits(a), inventoryUnits(b)),
    selectable = true, selectedRow = selectedInventory,
    height = fixedPx(232))
  if action.sortChanged:
    inventorySort = action.sort
  if action.row >= 0:
    selectedInventory = action.row
  if selectedInventory >= 0:
    caption("Selected item: " & inventoryName(selectedInventory))

proc membersTable() =
  let action = dataTable(hashId("members"), [
    tableColumn("Name", grow(130)),
    tableColumn("Email", grow(180), sortable = false),
    tableColumn("Role", grow(110)),
    tableColumn("Team", grow(100)),
    tableColumn("Hours / wk", fixedPx(106), right),
    tableColumn("Flags", grow(120), sortable = false)], members.len,
    cell = proc(row, column: int) =
      let member = members[row]
      case column
      of 0: tableText(member.name)
      of 1: tableText(member.email)
      of 2: tableText(roleNames[member.role])
      of 3: tableText(teamNames[member.team])
      of 4: tableText($member.hours)
      else:
        var flags = if member.admin: "Admin" else: ""
        if member.remote:
          if flags.len > 0: flags.add ", "
          flags.add "Remote"
        tableText(flags),
    sort = memberSort,
    compare = proc(a, b, column: int): int =
      case column
      of 0: cmp(members[a].name, members[b].name)
      of 2: cmp(roleNames[members[a].role], roleNames[members[b].role])
      of 3: cmp(teamNames[members[a].team], teamNames[members[b].team])
      of 4: cmp(members[a].hours, members[b].hours)
      else: 0,
    emptyText = "Team members you add appear here.",
    height = fixedPx(float32(36 + 38 * clamp(members.len, 2, 5))))
  if action.sortChanged:
    memberSort = action.sort

proc dialogMode(): DialogMode =
  if ownWindow: dmWindow else: dmInline

proc alertDone(r: DialogResult) =
  lastAnswer = "alert closed"

proc confirmDone(yes: bool) =
  lastAnswer = if yes: "confirm: deleted" else: "confirm: kept"

proc askDone(i: int) =
  lastAnswer = "ask: answer #" & $i

proc promptDone(s: string) =
  lastAnswer = "prompt: \"" & s & "\""

proc popupButtons() =
  let m = dialogMode()
  if button(hashId("pop-alert"), "Alert", height = fixedPx(40)):
    alert("The build finished without warnings.", title = "Build",
          detail = "412 files, 3.1 s", mode = m, onDone = alertDone)
  if button(hashId("pop-confirm"), "Confirm", height = fixedPx(40)):
    confirm("Delete the 3 selected files?", confirmDone, title = "Delete",
            yes = "Delete", mode = m)
  if button(hashId("pop-ask"), "Ask", height = fixedPx(40)):
    ask("Save changes to notes.txt before closing?",
        ["Save", "Don't save", "Cancel"], askDone,
        title = "Unsaved changes", cancelIndex = 2, mode = m)
  if button(hashId("pop-prompt"), "Prompt", height = fixedPx(40)):
    prompt("Name the new folder:", promptDone, title = "New folder",
           text = "Untitled", mode = m)
  if button(hashId("pop-toast"), "Toast", height = fixedPx(40)):
    toast("Copied to clipboard")

proc tabActions() =
  if button(hashId("btn-tab-reset"), "Reset all"):
    resetAll()

proc counterFontSize(): uint16 =
  if largeCount:
    return 96.uint16
  return 48.uint16

# --- page scaffolding -------------------------------------------------------

widget Page(body: proc(): void):
  let t = activeTheme
  var frame = col(width = grow(), height = grow(), alignX = centerX).bg(bgColor)
  if themeIndex == 0:
    frame.layout.padding = padAll(4)
    frame = frame.reliefBorder(t, 2).corner(t.radii.panel)
  clay "app", frame:
    if themeIndex == 0:
      clay "gallery.title", row(width = grow(), height = fit(), alignY = centerY,
          padding = Padding(left: 10, right: 10, top: 4, bottom: 4))
          .titleSurface(t).corner(t.radii.panel):
        text("Widget Gallery", t.text.h1, t.relief.titleText)
    body()

widget Toolbar(body: proc(): void):
  toolBar("toolbar", body)

widget Scroll(body: proc(): void):
  ## Wheel-scrollable page body: a vertical clip container whose children
  ## ride the engine's current scroll offset (`updateUI` feeds it the wheel,
  ## through the accel/glide filter in `ui`). `scrollPanel` attaches the
  ## floating scrollbar that hugs the right edge whenever content overflows.
  scrollPanel "scroll", col(width = grow(), height = grow(),
      alignX = centerX, padding = padAll(28))
      .clip(horizontal = false, vertical = true,
            childOffset = currentScrollOffset()):
    clay "content", col(width = grow(max = 820), height = fit(), gap = 10,
                        alignX = centerX):
      body()

widget GallerySection(title: string, body: proc(): void):
  if themeIndex == 0:
    let t = activeTheme
    container(col(width = grow(), padding = padAll(2))
        .bg(t.palette.panelBg).reliefBorder(t, 1, inset = true).corner(t.radii.panel)):
      container(row(width = grow(), padding = Padding(left: 10, top: 5, bottom: 5))
          .bg(t.palette.buttonBg).reliefBorder(t, 1).corner(t.radii.inner)):
        text(title, t.text.h2, t.palette.textColor)
      container(col(width = grow(), padding = padAll(10), gap = t.metrics.gapTight)):
        body()
  else:
    Section(title = title):
      body()

# --- the gallery itself -------------------------------------------------------

proc drawGallery() =
  Scroll:
    if themeIndex != 0:
      heading("Widget Gallery", 1)
    if showIntro:
      bodyText("Explore Ellipse controls, tables, and dialogs. Use the scrollbar to browse the examples.")

    GallerySection(title = "Theme"):
      clay "throw", row(width = grow(), height = fit(), gap = 16,
                        alignY = top):
        Labeled(label = "Look"):
          let sel = comboBox(hashId("combo-theme"), themeNames, themeIndex,
                             "Pick one")
          if sel != themeIndex:
            themeIndex = sel
            applyTheme()
      caption("Classic follows your system’s light or dark appearance.")

    GallerySection(title = "Toggles & buttons"):
      clay "trow", row(width = grow(), height = fit(), gap = 28,
                       alignY = centerY):
        vsync = checkbox(hashId("cb-vsync"), "VSync", vsync)
        wifi = switch(hashId("sw-wifi"), "Wifi", wifi)
        if button(hashId("btn-inc"), "Increment", height = fixedPx(48)):
          inc count
        badge("beta")

    GallerySection(title = "Dropdowns"):
      clay "drow", row(width = grow(), height = fit(), gap = 16,
                       alignY = top):
        Labeled(label = "Renderer backend"):
          backend = comboBox(hashId("combo-backend"), backends, backend,
                             "Pick one")
        Labeled(label = "Engine modules"):
          modules = multiSelect(hashId("multi-modules"), moduleNames,
                                modules, "None selected")

    GallerySection(title = "Text entry"):
      clay "trow2", row(width = grow(), height = fit(), gap = 16,
                        alignY = top):
        Labeled(label = "Artist"):
          artist = textField(hashId("tf-artist"), artist, "Your name")
        Labeled(label = "Notes"):
          notes = multilineField(hashId("tf-notes"), notes,
                                 "Leave a note...", rows = 3, maxLines = 6)
      caption("Enter commits, Escape reverts, a click outside commits too. Caret and selection live in the widget; the text is yours. Notes grows with each new line up to six, then scrolls.")
      caption("Emacs bindings: C-a/C-e line edges, C-b/C-f chars, M-b/M-f words, Up/Down and C-p/C-n lines, C-k/C-u/C-w/M-d kill, C-y yank, C-d/C-h delete, Enter commit, C-g or Escape cancel.")

    GallerySection(title = "Numbers"):
      clay "nrow", row(width = grow(), height = fit(), gap = 16,
                       alignY = top):
        Labeled(label = "Quantity"):
          quantity = intNumberField(hashId("nf-qty"), quantity, 1)
        Labeled(label = "Volume (0..1, step 0.05)"):
          volume = numberField(hashId("nf-vol"), volume, 0.05, 0.0, 1.0)
      label("Counter -- driven by the File menu, too")
      clay "counter", row(width = grow(), height = fit(), gap = 12,
                          alignY = centerY):
        text($count, counterFontSize())
        clay "buttons", row(gap = 8):
          if button(hashId("dec"), "Decrement", height = fixedPx(44)):
            dec count
          if button(hashId("inc"), "Increment", height = fixedPx(44)):
            inc count

    GallerySection(title = "Tabs & cards"):
      caption("A TabbedView container: the strip swaps whole pages, and cards frame the controls on them.")
      clay "tabwrap", row(width = grow(), height = fixedPx(250)):
        TabbedView(id = hashId("gallery-tabs"), tabs = tabNames):
          let page = tabIndex
          if page == 0:
            CardRow:
              StatCard(label = "Count", value = $count, hint = "menu or buttons")
              StatCard(label = "Quantity", value = $quantity, hint = "")
              StatCard(label = "Modules", value = $countSelected(modules),
                       hint = "of " & $moduleNames.len)
          elif page == 1:
            Card(title = "Session", actions = emptySlot):
              bodyText("Cards hug their content; the empty `actions` slot costs nothing.")
              wifi = switch(hashId("sw-tab"), "Wifi", wifi)
          else:
            Card(title = "Actions", actions = tabActions):
              bodyText("The header's right edge is the `actions` slot -- here a button that resets the gallery.")

    GallerySection(title = "Scrolling containers"):
      caption("Clip containers with floating scrollbars: grab a thumb and drag, click a bare track to jump, or spin the wheel -- the feel ramps up with velocity, glides to a stop, and springs at the ends.")
      clay "scrow", row(width = grow(), height = fixedPx(240), gap = 16,
                        alignY = top):
        scrollPanel "vpanel", col(width = pct(0.5), height = grow(), gap = 2,
            padding = padAll(padItem))
            .bg(fieldBg)
            .border(hairline, panelBorder)
            .corner(panelRadius)
            .clip(horizontal = false, vertical = true,
                  childOffset = currentScrollOffset()):
          var r = 0
          while r < 24:
            listRow("vpanel.row", r):
              text("Module entry " & $r, 16)
            inc r
        clay "hwrap", col(width = grow(), height = grow(), gap = 6):
          label("Horizontal strip")
          scrollPanel "hstrip", row(width = grow(), height = grow(), gap = 10,
              padding = padAll(8))
              .bg(fieldBg)
              .border(hairline, panelBorder)
              .corner(panelRadius)
              .clip(horizontal = true, vertical = false,
                    childOffset = currentScrollOffset()):
            var c = 0
            while c < 10:
              listCard("hstrip.card", c, fixedPx(150)):
                text("Card " & $c)
              inc c

    GallerySection(title = "Tables"):
      caption("Sort by a column header or select an inventory row. Use Tab and Enter to do either with the keyboard.")
      inventoryTable()

    GallerySection(title = "Dialogs"):
      caption("A modal form: text, combos, a multiselect, number fields, switches and checkboxes in one dialog, validated on submit. Escape, Cancel or a click on the backdrop discards the draft; Enter (outside the bio) submits.")
      caption("With the switch on, every dialog here opens as a window of its own: a child process parented to this window, whose answer comes back serialized.")
      ownWindow = switch(hashId("sw-ownwin"), "Open dialogs in their own window",
                         ownWindow)
      clay "dlgrow", row(width = grow(), height = fit(), gap = 16,
                         alignY = centerY):
        if button(hashId("btn-member"), "Add team member...",
                  height = fixedPx(44)):
          memberform.begin(dialogMode())
        badge($members.len & " added")
      label("Quick popups")
      clay "poprow", row(width = grow(), height = fit(), gap = 10,
                         alignY = centerY):
        popupButtons()
      if lastAnswer.len > 0:
        caption("Last answer -- " & lastAnswer)
      membersTable()

    clay "footer", row(width = grow(), height = fit(), gap = 14,
                       alignY = centerY):
      if textLink(hashId("lnk-intro"), "Toggle intro"):
        showIntro = not showIntro
      badge(if vsync: "vsync on" else: "vsync off")

proc view()  =
  Page:
    Toolbar:
      menu("File") do():
        if menuItem("Increment", "Ctrl++"): inc count
        if menuItem("Decrement", "Ctrl+-"): dec count
        menuSeparator()
        if menuItem("Scroll to top"):
          setScrollPosition(hashId("scroll"), vec2(0.0, 0.0))
        if menuItem("Add team member..."): memberform.begin(dialogMode())
        if menuItem("Reset gallery"): resetAll()
      menu("View") do():
        if menuItem("Intro text"): showIntro = not showIntro
        if menuItem("Large count"): largeCount = not largeCount
    drawGallery()

proc prepare()  =
  ## Every process -- the gallery and its dialog windows -- needs the
  ## form's lists; the dialogs themselves are defined at module level.
  memberform.fillLists()

proc setup()  =
  fillLists()
  artist = "Ada Lovelace"

when isMainModule:
  run App(window: WindowConfig(title: "Widget Gallery"), prepare: prepare,
          setup: setup, view: view, onAppearance: galleryAppearance)
