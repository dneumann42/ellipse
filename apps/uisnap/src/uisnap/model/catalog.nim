## widget catalog: known names, project definitions, container
## detection, and the finder's grouped/filtered entry lists.

import std/[strutils, tables]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup]

proc rebuildDefs*(m: var EditorModel) =
  m.defFileOf = initTable[string, int]()
  m.projectWidgets = @[]
  for i, f in m.files:
    for name in definedWidgetNames(f.doc):
      if name notin m.projectWidgets:
        m.projectWidgets.add name
      m.defFileOf[name] = i

const
  editorWidgetNames = ["EditorApp", "Toolbar", "WidgetFinder", "FinderItem",
    "FinderFilters", "FinderList", "CanvasPane", "Inspector",
    "InspectorHeader", "InspectorBody", "PropRowWidget", "EventRowWidget",
    "ChildrenTab", "SourceTab", "ProblemsPane", "ProjectDialog"]
  editorModules = ["editorapp", "toolbar", "finder", "canvaspane",
    "inspectorPane", "problems", "projectdialog"]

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
  FinderItem* = tuple[name: string, badge: string, origin: string]
  FinderGroup* = tuple[heading: string, items: seq[FinderItem]]

proc finderGroups*(m: EditorModel; search: string): seq[FinderGroup] =
  ## gallery contents grouped for the finder widget: project widgets
  ## first, then stdlib categories in catalog order, filtered by search.
  let filter = search.toLowerAscii()
  proc matches(name: string): bool =
    filter.len == 0 or filter in name.toLowerAscii()
  if m.projectWidgets.len > 0:
    var items: seq[FinderItem]
    for name in m.projectWidgets:
      if matches(name):
        items.add (name: name, badge: " - def", origin: "project")
    if items.len > 0:
      result.add (heading: "Project widgets", items: items)
  for cat in widgetCategories():
    var items: seq[FinderItem]
    for entry in widgetsInCategory(cat):
      if entry.name in m.projectWidgets:
        continue
      if isEditorWidget(entry):
        continue
      if not matches(entry.name):
        continue
      let badge = if "Container" in entry.features: "  [container]" else: ""
      items.add (name: entry.name, badge: badge, origin: "stdlib")
    if items.len > 0:
      result.add (heading: cat, items: items)
