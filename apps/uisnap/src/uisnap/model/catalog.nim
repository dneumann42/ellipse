## widget catalog: known names, project definitions, container
## detection, and the finder's grouped/filtered entry lists.

import std/[strutils, tables]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup]

proc rebuildDefs*(m: var EditorModel) =
  m.defFileOf = initTable[string, int]()
  m.projectWidgets = @[]
  m.projectTypes = @[]
  for i, f in m.files:
    for top in f.doc.tops:
      m.projectTypes.add projectTypes(NifNode(children: @[top.nif]), i)
    for name in definedWidgetNames(f.doc):
      if name notin m.projectWidgets:
        m.projectWidgets.add name
      m.defFileOf[name] = i

const
  editorWidgetNames = ["EditorApp", "Toolbar", "WidgetFinder", "FinderItem",
    "FinderFilters", "FinderList", "CanvasPane", "Inspector",
    "InspectorHeader", "InspectorBody", "PropRowWidget", "EventRowWidget",
    "ChildrenTab", "SourceTab", "ProblemsPane", "ProjectDialog", "HelpDialog",
    "WidgetFormDialog", "ProjectModelsDialog", "ProjectSourceDialog",
    "ModelTypeField", "NimCodeField", "EventFieldsField",
    "GlyphField",
    "LengthField", "EnumField", "PaddingField", "WidgetTree", "CodeForm",
    "CodeSpan", "CodeTextRun", "CodeLineWidget", "CreateWidgetDialog",
    "TreePaneBody", "PropsForm"]
  editorModules = ["editorapp", "toolbar", "finder", "canvaspane",
    "inspectorPane", "problems", "projectdialog", "helpdialog", "lengthfield",
    "glyphfield", "codeform", "codetext", "widgetdialog", "widgetformdialog",
    "eventfieldsfield", "enumfield", "paddingfield", "widgettree"]

const paletteExcludedNames = ["SplitView"]
  ## application-layout containers (like Dock): their state and
  ## WidgetNode children params have no meaningful palette-insert
  ## form, so the finder never offers them — but they stay known
  ## calls, so the inspector still loads their props in documents

proc isEditorWidget*(entry: WidgetCatalogEntry): bool =
  ## uisnap's own pane widgets: never offered in the finder, never
  ## treated as known calls in user documents
  entry.name in editorWidgetNames or
    entry.module.toLowerAscii() in editorModules or
    "uisnap" in entry.module

proc refreshKnown*(m: var EditorModel) =
  var names: seq[string]
  for entry in widgetCatalog():
    if isEditorWidget(entry):
      continue
    if entry.name notin names:
      names.add entry.name
  for n in definedWidgetNames(m.doc):
    if n notin names:
      names.add n
  for n in m.projectWidgets:
    if n notin names:
      names.add n
  m.knownWidgets = names

proc isContainerName*(m: EditorModel; name: string): bool =
  if name in layoutNames:
    return true
  let (found, entry) = findWidget(name)
  if found and "Container" in entry.features:
    return true
  ## project widget taking layout children (e.g. generated BaseContainer)
  for p in projectWidgetParams(m, name):
    if p.typeText == "openArray[WidgetNode]":
      return true
  false

type
  FinderItem* = tuple[name: string, badge: string]
  FinderGroup* = tuple[heading: string, items: seq[FinderItem]]

proc finderGroups*(m: EditorModel; search: string): seq[FinderGroup] =
  let filter = search.toLowerAscii()
  for cat in widgetCategories():
    var items: seq[FinderItem]
    for entry in widgetsInCategory(cat):
      if entry.name in m.projectWidgets:
        continue
      if isEditorWidget(entry) or entry.name in paletteExcludedNames:
        continue
      if filter.len > 0 and filter notin entry.name.toLowerAscii():
        continue
      let badge = if "Container" in entry.features: "  [container]" else: ""
      items.add (name: entry.name, badge: badge)
    if items.len > 0:
      result.add (heading: cat, items: items)

proc modelImports*(m: EditorModel; destination, source: string;
                   expressions: openArray[string]): string =
  for model in m.projectTypes:
    let origin = m.files[model.file].path
    if not model.exported or origin == destination:
      continue
    var count = 0
    for other in m.projectTypes:
      if normalizedIdent(other.name) == normalizedIdent(model.name):
        inc count
    if count != 1:
      continue
    let relative = relativeModule(destination, origin)
    let fromLine = moduleImport(destination, origin, model.name)
    if fromLine in source or "import " & relative & "\n" in source or
        "import " & relative.escape & "\n" in source:
      continue
    for expr in expressions:
      if typeMentions(expr, model.name):
        result.add fromLine
        break
