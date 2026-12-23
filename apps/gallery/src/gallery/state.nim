import std/[strutils, times]
import ellipse/ui/widgets
import ellipse/applications
import ellipse/drivers
import nifkit
import niftree/driver
import ./memberform

export memberform

type
  Page* = enum
    Overview, Controls, TextPage, DataPage, LivePage, TeamPage, ScrollPage,
    ColorPage, Cards, DialogsPage, TablesPage, DockPage

  GalleryDialog* = enum
    NoDialog, MemberDialog, AlertDialog, ConfirmDialog, PromptDialog, DecoratedDialog

  Item* = object
    name*, category*: string
    units*: int

  OrderLine* = object
    item*: int
    units*: int

  Gallery* = object
    page*: Watched[Page]
    shownPage*: Page ## last-shown page, for scroll reset on switch
    themeIndex*: Watched[int]
    count*: Watched[int]
    largeCount*: Watched[bool]
    vsync*, wifi*: Watched[bool]
    backend*: Watched[int]
    controlState*: Watched[int]
    modules*: Watched[Selection]
    quantity*: Watched[int]
    volume*: Watched[float]
    animOn*: Watched[bool]
    animSpeed*: Watched[float]
    collapserOpen*: Watched[bool]
    artistName*, notes*: Watched[string]
    filter*: Watched[string]
    category*: Watched[int]
    sort*: Watched[TableSort]
    selected*: Watched[int]
    order*: Watched[seq[OrderLine]]
    members*: Watched[seq[Member]]
    form*: Watched[MemberForm]
    dialog*: Watched[GalleryDialog]
    externalDialogs*: Watched[bool]
    shownDialog*: GalleryDialog ## last-shown kind, kept while its exit fade runs
    folder*: Watched[string]
    answer*: Watched[string]
    overlayMonitor*, overlayX*, overlayY*: int
    overlayPopover*, overlayPopoverAtAnchor*: bool
    overlayMonitors*: seq[OverlayMonitor]
    overlayFeedback*: ref OverlayStatus
    activity*: Watched[seq[string]]
    tree*: TreeEditorState
    treeInfo*: Watched[string]
    pickColor*: Watched[Color]
    palette*: Watched[Palette]
    palettePath*: Watched[string]
    inventory*: seq[Item]
    controlText*, controlNotes*: Watched[string]
    controlNumber*: Watched[float]
    controlTab*: Watched[int]
    tableSort*: Watched[TableSort]
    tableRow*: Watched[int]
    tableScroll*: ScrollPosition
    tablesSort*: Watched[TableSort]
    tablesRow*: Watched[int]
    tablesScroll*: ScrollPosition
    tablesVisible*: Watched[int]
    tablesPicked*: Watched[string]
    tablesCategory*: Watched[int]
    wideWidths*: Watched[seq[float32]]
    wideRow*: Watched[int]
    wideScrollX*, wideScrollY*: ScrollPosition
    membersSort*: Watched[TableSort]
    membersRow*: Watched[int]
    tablesFilterText*: Watched[string]
    tablesFilterSort*: Watched[TableSort]
    tablesFilterRow*: Watched[int]
    tablesFilterScroll*: ScrollPosition
    numericSort*: Watched[TableSort]
    numericRow*: Watched[int]
    numericScroll*: ScrollPosition
    raggedSort*: Watched[TableSort]
    raggedRow*: Watched[int]
    raggedScroll*: ScrollPosition
    emptySort*: Watched[TableSort]
    emptyRow*: Watched[int]
    emptyScroll*: ScrollPosition
    controlTreeItems*: seq[TreeNode]
    controlTreeExpanded*: seq[string]
    controlTreeSelected*: string
    controlTreeScroll*: ScrollPosition
    controlTreeDrag*: TreeDragState
    controlListScroll*: ScrollPosition
    inventoryScroll*, membersScroll*, listScroll*, stripScroll*: ScrollPosition
    colorScroll*: ScrollPosition
    pageScroll*, nestedScroll*: ScrollPosition
    stars*: seq[Watched[bool]]

const
  pageNames* = ["Overview", "Controls", "Text", "Data", "Live", "Team", "Scrolling", "Color", "Cards", "Dialogs", "Tables", "Docking"]
  backendNames* = ["OpenGL", "Vulkan", "Software"]
  controlStateNames* = ["Normal", "Hovered", "Depressed", "Focused", "Disabled"]
  moduleNames* = ["Render", "Audio", "Input", "Networking", "Logging"]
  themeNames* = ["Classic (system)", "Light", "High contrast", "Warm sepia", "Dark"]
  categoryNames* = ["All categories", "Hardware", "Office", "Workshop"]
  itemNames = ["Cable ties", "Labels", "Storage bins", "Tape", "Fasteners", "Markers",
               "Clamps", "Gloves"]

proc initGallery*(): Gallery =
  var form: MemberForm
  form.reset()
  result = Gallery(page: watched(Overview), themeIndex: watched(4), count: watched(0),
    largeCount: watched(false), vsync: watched(true), wifi: watched(false),
    backend: watched(1), controlState: watched(0),
    modules: watched[Selection]({0, 2}), quantity: watched(2),
    volume: watched(0.5), animOn: watched(false), animSpeed: watched(1.0),
    collapserOpen: watched(true),
    artistName: watched("Ada Lovelace"), notes: watched(""),
    filter: watched(""), category: watched(0), sort: watched(TableSort()),
    selected: watched(-1), order: watched(newSeq[OrderLine]()),
    members: watched(newSeq[Member]()), form: watched(form), dialog: watched(NoDialog),
    externalDialogs: watched(false),
    folder: watched("Untitled"), answer: watched(""), overlayX: 40, overlayY: 100,
    controlText: watched(""), controlNotes: watched(""),
    controlNumber: watched(2.5), controlTab: watched(0),
    tableSort: watched(TableSort()), tableRow: watched(-1),
    tablesSort: watched(TableSort(column: 2, active: true, descending: true)),
    tablesRow: watched(-1), tablesVisible: watched(8), tablesPicked: watched(""),
    tablesCategory: watched(0),
    wideWidths: watched(@[230'f32, 170, 110, 110, 110, 140]),
    wideRow: watched(-1),
    membersSort: watched(TableSort()), membersRow: watched(-1),
    tablesFilterText: watched(""), tablesFilterSort: watched(TableSort()),
    tablesFilterRow: watched(-1),
    numericSort: watched(TableSort()), numericRow: watched(-1),
    raggedSort: watched(TableSort()), raggedRow: watched(-1),
    emptySort: watched(TableSort()), emptyRow: watched(-1),
    controlTreeExpanded: @["docs"],
    controlTreeItems: @[
      treeNode("Documents", @[
        treeLeaf("Resume.txt", id = "docs/resume"),
        treeLeaf("Budget.owl", id = "docs/budget")], id = "docs"),
      treeNode("Pictures", @[
        treeLeaf("cat.png", id = "pics/cat")], id = "pics"),
      treeLeaf("Notes.txt", id = "notes")],
    pickColor: watched(pico8Colors()[11]), palette: watched(pico8Palette()),
    palettePath: watched("pico8.palette.txt"),
    activity: watched(@["Gallery opened"]), treeInfo: watched(""), tree: nil)
  registerVendoredDrivers()
  let demoDriver = driverForPath("gallery-tree.md")
  let built = tryTreeEditor(demoDriver, "gallery-tree.md",
    "# Widget Gallery\n\nThe tree editor keeps every edit valid.\n\n" &
    "- structural\n- navigation\n", defaultCodecLimits())
  if built.ok:
    result.tree = built.state
  for index in 0 ..< 24:
    result.stars.add watched(index mod 5 == 0)
  for index in 0 ..< 120:
    result.inventory.add Item(name: itemNames[index mod itemNames.len] & " " & $(index + 1),
      category: categoryNames[1 + index mod 3], units: (index * 17 + 9) mod 101)

proc note*(g: var Gallery; message: string) =
  g.activity.change(log):
    log.insert(now().format("HH:mm:ss") & "  " & message, 0)
    if log.len > 9: log.setLen(9)

func lightTheme(): WidgetTheme =
  WidgetTheme(background: color(0.91, 0.93, 0.96), panel: color(0.82, 0.86, 0.92),
    field: color(0.97, 0.98, 1), border: color(0.65, 0.72, 0.80),
    text: color(0.12, 0.17, 0.25), muted: color(0.33, 0.40, 0.49),
    accent: color(0.08, 0.32, 0.72), onAccent: color(1, 1, 1),
    danger: color(0.69, 0.13, 0.16),
    syntax: SyntaxPalette(
      string: color(0.62, 0.42, 0.08), number: color(0.1, 0.5, 0.25),
      constant: color(0.45, 0.3, 0.7), keyword: color(0.08, 0.32, 0.72),
      property: color(0.75, 0.35, 0.15), function: color(0.35, 0.3, 0.8),
      variable: color(0.2, 0.3, 0.45), typ: color(0.05, 0.5, 0.5),
      comment: color(0.45, 0.5, 0.55),
      punctuation: color(0.45, 0.48, 0.55), operator: color(0.5, 0.4, 0.2)))

proc galleryTheme*(index: int): WidgetTheme =
  case index
  of 1: lightTheme()
  of 2:
    WidgetTheme(background: black2D, panel: color(0.12, 0.12, 0.12), field: black2D,
      border: white2D, text: white2D, muted: white2D, accent: color(1, 0.9, 0.1),
      onAccent: black2D, danger: color(1, 0.5, 0.6),
      syntax: darkWidgets().syntax)
  of 3:
    WidgetTheme(background: color(0.17, 0.13, 0.10), panel: color(0.25, 0.19, 0.14),
      field: color(0.30, 0.23, 0.17), border: color(0.50, 0.40, 0.29),
      text: color(0.96, 0.90, 0.81), muted: color(0.80, 0.70, 0.55),
      accent: color(0.94, 0.69, 0.41), onAccent: color(0.23, 0.14, 0.08),
      danger: color(1, 0.55, 0.54), syntax: darkWidgets().syntax)
  of 4: darkWidgets()
  else:
    if systemThemeIsLight(): lightTheme() else: darkWidgets()

func visibleItems*(g: Gallery; filter: string; category: int): seq[int] =
  let needle = filter.strip.toLowerAscii
  for index, item in g.inventory:
    if category > 0 and item.category != categoryNames[category]: continue
    if needle.len > 0 and needle notin item.name.toLowerAscii: continue
    result.add index

func orderUnits*(order: seq[OrderLine]): int =
  for line in order: result += line.units
