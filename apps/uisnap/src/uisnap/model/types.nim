## uisnap editor model + view-state types. Pure data, no widgets or
## runtime here: model/ ops mutate EditorModel, views/ widgets read it
## and emit events, controller/ wires runtime + project sessions.

import std/tables
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[debounce, schema]

export schema

export tables

type
  FlatCall* = object
    name*: string
    depth*: int
    path*: seq[int] ## indexes into UiWidget.body children tree

  ProjectFile* = object
    path*: string
    doc*: Doc

  PropKind* = enum
    pkSource, pkText, pkBool, pkInt, pkFloat, pkFloat32, pkLength,
    pkJustify, pkAlign, pkOverflow, pkPadding, pkGlyph

  InspectorFieldKind* = enum
    ifProp, ifEvent, ifCall, ifDefinition, ifDefParamName, ifDefParamType,
    ifDefParamDefault, ifDefReturn, ifDefCategory, ifDefEmits,
    ifDefHandlerBody

  InspectorField* = tuple[kind: InspectorFieldKind, name: string]
  InspectorEdit* = tuple[key: InspectorField, value: string]

  PropRow* = object
    name*: string
    kind*: PropKind
    curText*: string ## current call-site text ("" when using default)
    hasCur*: bool
    isVar*: bool
    poolBool*: bool ## var bool backed by a uisnapVarBool* pool slot (editable)
    value*: Watched[string]
    onVal*: Watched[bool]

  EventRow* = object
    name*: string
    body*: Watched[string]

  DefParamRow* = object
    ## one code-form parameter row buffer (name/type/default cells)
    name*: string
    kind*: string ## "typed" (kv) or "default" (vv)
    nameCell*: Watched[string]
    typeCell*: Watched[string]
    defaultCell*: Watched[string]

  WidgetFormParamRow* = object
    name*: Watched[string]
    typ*: Watched[string] ## may carry a var prefix when loaded
    defaultText*: Watched[string]
    isVar*: Watched[bool]

  WidgetFormFieldRow* = object
    name*: Watched[string]
    typ*: Watched[string]

  ModelFormFieldRow* = object
    name*, typ*: Watched[string]
    exported*: bool

  WidgetFormEmitRow* = object
    name*: Watched[string]
    nameIdx*: int ## known-events combo selection (dialog-local)
    fields*: seq[WidgetFormFieldRow] ## empty = reference only

  WidgetFormHandlerRow* = object
    name*: Watched[string]
    nameIdx*: int ## event-name combo selection (dialog-local)
    binding*: Watched[string]
    body*: Watched[string]

  DragState* = object
    active*: bool
    name*: string
    origin*: string
    itemId*: WidgetId
    fromX*, fromY*, x*, y*: float32
    wasHeld*: bool

  EditorModel* = object
    ## the document model: one project, many open files, one selection.
    ## All editing ops are plain procs on this type (model/editing.nim)
    ## so headless tests drive the same code paths as the widgets.
    path*: Watched[string]
    doc*: Doc
    version*: Watched[int]
    errors*: seq[string]
    status*: string
    dirty*: bool ## unsaved in-memory edits
    selectedTop*: Watched[int]
    selectedCall*: Watched[int]
    selectedPath*: Watched[seq[int]]
    previewWidget*: Watched[string] ## widget rendered on the canvas
    knownWidgets*: seq[string]
    flatCalls*: seq[FlatCall]
    files*: seq[ProjectFile]
    activeFile*: int
    projectRoot*: string
    projectName*: string
    projectEntry*: string
    previewDirty*: bool
    projectWidgets*: seq[string]
    defFileOf*: Table[string, int]
    projectTypes*: seq[ProjectType]
    nextId*: int
    varSlot*: int ## pool slots for generated var-param state (uisnapVar* helpers)
    mapDirty*: bool ## selection map needs resending to the canvas

  FolderPickTarget* = enum
    fptNone, fptNewParent, fptOpenProject, fptSaveParent

  DragOutcome* = enum
    dragNone, dragDropped, dragCancelled

  EditorUiState* = object
    ## transient view state owned by the widget controllers: form
    ## fields, inspector buffers/rows, drag + canvas-press tracking.
    propName*: Watched[string]
    propValue*: Watched[string]
    eventName*: Watched[string]
    eventBody*: Watched[string]
    rawText*: Watched[string]
    inspTab*: Watched[int]
    pendingEdits*: Debounce[InspectorField, string]
    editWakeAt*: int64
    rejectedEdits*: Table[InspectorField, string]
    finderExpanded*: seq[string]
    widgetTreeExpanded*: seq[string] ## tree-pane expansion (path keys)
    widgetTreeSelected*: string
    widgetTreeScroll*: ScrollPosition
    widgetTreeDrag*: TreeDragState
    finderSearchExpanded*: seq[string]
    finderSelected*: string
    finderRootChoice*: int
    finderScroll*: ScrollPosition
    glyphScroll*: ScrollPosition ## glyph popover grid scroll (inspector)
    finderTreeDrag*: TreeDragState
    leftSplitPx*: float32 ## left split view: finder height px (0 = SplitView default)
    leftSplitDrag*: SplitViewState ## left split-view divider drag in flight
    finderQuery*: string
    propRows*: seq[PropRow]
    eventRows*: seq[EventRow]
    callSource*: Watched[string]
    defSource*: Watched[string]
    defName*: string
    defEditable*: bool
    defOrigin*: string
    defFormOpen*: Watched[string] ## code-form hotspot key, "" = closed
    defFormAnchor*: Watched[string] ## widgetIdLabel of the span anchoring the editor popover
    defFormParam*: Watched[int] ## focused param row in the inline editor
    defParamRows*: seq[DefParamRow]
    defFeatSel*: Watched[Selection] ## feature bits into defFeatures order
    defRetIdx*: Watched[int] ## return-type combo index, -1 = custom/none
    defInsertKind*: Watched[string] ## "emits" | "handler" | "stmt" | ""
    defInsertName*: Watched[string]
    defInsertFields*: Watched[string]
    defInsertBody*: Watched[string]
    defRaw*: Watched[bool] ## show raw definition source instead of code-form
    showWidgetForm*: Watched[bool] ## create-widget dialog open
    newWidgetName*: Watched[string]
    widgetFormShown*: bool ## dialog exit-fade latch (see ProjectDialog)
    defCategoryText*: Watched[string]
    defReturnText*: Watched[string]
    defEmitsText*: Watched[string]
    gallerySearch*: Watched[string]
    showNewForm*: Watched[bool] ## new/open project dialog open
    projDialogTab*: Watched[int] ## 0 = new, 1 = open
    savingProject*: Watched[bool]
    savePath*: Watched[string]
    projDialogShown*: bool ## dialog still rendering (exit fade)
    projDialogWasOpen*: bool
    projDialogLastTab*: int
    helpKind*: Watched[int] ## 0 = none, 1 = shortcuts, 2 = about
    helpDialogShown*: bool ## help dialog still rendering (exit fade)
    helpLastKind*: int ## last non-zero helpKind (title while closing)
    ## widget form dialog state (views/widgetFormDialog.nim)
    widgetFormRev*: Watched[int] ## bumped on param/emit/handler row changes
    widgetFormTab*: Watched[int]
    wfName*: Watched[string]
    wfCategory*: Watched[string]
    wfReturn*: Watched[string]
    wfFocusable*: Watched[bool]
    wfHot*: Watched[bool]
    wfInteractive*: Watched[bool]
    wfContainer*: Watched[bool]
    wfRegion*: Watched[bool]
    wfParams*: seq[WidgetFormParamRow]
    wfEmits*: seq[WidgetFormEmitRow]
    wfHandlers*: seq[WidgetFormHandlerRow]
    wfBody*: Watched[string]
    wfAbove*: Watched[string]
    wfBelow*: Watched[string]
    wfError*: Watched[string]
    wfEditing*: string ## widget being edited; empty = creating
    wfTabMaxH*: float32 ## tallest tab content seen (equal tab heights)
    wfBoxSeenH*: float32 ## last measured natural panel height
    wfSpacerH*: float32 ## spacer height applied last frame
    wfShown*: bool ## dialog still rendering (exit fade)
    wfWasOpen*: bool
    wfLastTab*: int
    playPreview*: Watched[bool]
    showModels*, showProjectSource*: Watched[bool]
    modelsShown*, projectSourceShown*: bool
    modelChoice*, modelFile*: int
    modelEditing*: string
    modelName*, modelError*: Watched[string]
    modelRows*: seq[ModelFormFieldRow]
    modelRevision*: Watched[int]
    sourceFile*: int
    sourceText*, sourceName*, sourceError*: Watched[string]
    sourceBaseline*: string
    pickFor*: FolderPickTarget ## native folder picker in flight
    pickedPath*: string ## picker result, drained by the controller
    pickSeq*: Watched[int] ## bumped per picker result so EditorApp reruns
    dragSeq*: Watched[int] ## bumped when poll finalizes a drag drop
    dragDropKind*: DragOutcome
    dragDropName*: string
    dragDropPath*: seq[int]
    newName*: Watched[string]
    newParent*: Watched[string]
    drag*: DragState
    dragPreview*: DragPreview
    dragJustEnded*: bool
    canvasPressActive*: bool
    canvasPressX*, canvasPressY*: float32

proc bump*(m: var EditorModel) =
  m.version := m.version.value + 1

proc isScratch*(m: EditorModel): bool =
  m.projectEntry.len > 0 and m.projectRoot.len == 0
