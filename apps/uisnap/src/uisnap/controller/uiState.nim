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
    defReturnText: watched(""), defEmitsText: watched(""))
