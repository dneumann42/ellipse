## view-state initialisation (fields live in model/types.nim).

import ellipse/ui/widgets
import ../model/types

proc initEditorUiState*(): EditorUiState =
  EditorUiState(
    propName: watched("size"), propValue: watched(""),
    eventName: watched("Pressed"), eventBody: watched("discard"),
    rawText: watched(""), inspTab: watched(0),
    callSource: watched(""), defSource: watched(""),
    gallerySearch: watched(""), showNewForm: watched(false),
    savingProject: watched(false), savePath: watched(""),
    projDialogTab: watched(0), helpKind: watched(0), pickSeq: watched(0),
    dragSeq: watched(0),
    newName: watched(""), newParent: watched(""),
    defFormOpen: watched(""), defFormAnchor: watched(""),
    defFormParam: watched(-1),
    defFeatSel: watched(Selection {}), defRetIdx: watched(-1),
    defInsertKind: watched(""), defInsertName: watched(""),
    defInsertFields: watched(""), defInsertBody: watched("discard"),
    defRaw: watched(false), showWidgetForm: watched(false),
    newWidgetName: watched(""), defCategoryText: watched(""),
    defReturnText: watched(""), defEmitsText: watched(""),
    widgetFormRev: watched(0), widgetFormTab: watched(0), wfName: watched(""),
    wfCategory: watched("custom"), wfReturn: watched("WidgetNode"),
    wfFocusable: watched(false), wfHot: watched(false),
    wfInteractive: watched(false), wfContainer: watched(false),
    wfRegion: watched(true), wfBody: watched(""), wfAbove: watched(""),
    playPreview: watched(false), showModels: watched(false),
    showProjectSource: watched(false), modelChoice: -1, modelFile: -1,
    modelName: watched(""), modelError: watched(""), modelRevision: watched(0),
    sourceFile: -1, sourceText: watched(""), sourceName: watched(""),
    sourceError: watched(""),
    wfBelow: watched(""), wfError: watched(""))
