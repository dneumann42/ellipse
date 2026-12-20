## Code-form editor for a project widget definition: the definition
## renders as syntax-highlighted monospace source over a panel, and
## clicking a span (parens, a param, the return type, the pragma
## block, an emits/handler line, an insertion line) opens the editor
## for that part inline. Structural edits go through
## model/widgetDef transforms + editing.applyDefCandidate /
## debounced fragment fields; unrecognized definitions fall back to
## the raw source field in SourceTab.

import std/[sequtils, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ../model/[types, widgetDef, editing]
import ../controller/inspectorEdits

const defReturnOptions = ["WidgetNode", "bool", "void"]

proc defaultCapture(text: string): string =
  if text.startsWith("\""): "@string"
  elif text.len > 0 and text[0].isDigit: "@number"
  else: "@variable"

proc headerRuns(v: WidgetDefView): CodeLine =
  result.add CodeRun(text: "widget ", capture: "@keyword")
  result.add CodeRun(text: v.name, capture: "@function")
  if v.hasParens:
    result.add CodeRun(text: "(", capture: "@punctuation", hotspot: "params")
    for i, p in v.params:
      if i > 0:
        result.add CodeRun(text: ", ", capture: "@punctuation")
      result.add CodeRun(text: p.name, capture: "@variable",
        hotspot: "param:" & $i)
      if p.kind == dpTyped:
        result.add CodeRun(text: ": ", capture: "@punctuation")
        result.add CodeRun(text: p.typeText, capture: "@type",
          hotspot: "param:" & $i)
      elif p.kind == dpDefault:
        result.add CodeRun(text: " = ", capture: "@operator")
        result.add CodeRun(text: p.defaultText,
          capture: defaultCapture(p.defaultText), hotspot: "param:" & $i)
    result.add CodeRun(text: ")", capture: "@punctuation", hotspot: "params")
  if v.hasReturn:
    result.add CodeRun(text: " -> ", capture: "@operator")
    result.add CodeRun(text: v.returnText, capture: "@type",
      hotspot: "return")
  if v.hasPragmas:
    result.add CodeRun(text: " {.", capture: "@punctuation",
      hotspot: "return")
    var first = true
    if v.category.len > 0:
      result.add CodeRun(text: "category = \"" & v.category & "\"",
        capture: "@property", hotspot: "return")
      first = false
    for f in v.features:
      if not first:
        result.add CodeRun(text: ", ", capture: "@punctuation",
          hotspot: "return")
      result.add CodeRun(text: f, capture: "@property", hotspot: "return")
      first = false
    result.add CodeRun(text: ".}", capture: "@punctuation",
      hotspot: "return")
  result.add CodeRun(text: ":", capture: "@punctuation")

proc stmtRuns(v: WidgetDefView; stmtIdx: int): seq[CodeLine] =
  ## rendered lines of one body statement, with hotspots on emits /
  ## event lines; everything else gets the heuristic highlighter
  let text = v.bodyTexts[stmtIdx]
  for e in v.emits:
    if e.stmtIdx == stmtIdx and '\n' notin e.fullText:
      var runs: CodeLine = @[CodeRun(text: "  "),
        CodeRun(text: "emits ", capture: "@keyword")]
      runs.add CodeRun(text: e.name, capture: "@function",
        hotspot: "emits:" & $stmtIdx)
      if e.fieldsText.len > 0:
        runs.add CodeRun(text: "(" & e.fieldsText & ")",
          capture: "@variable", hotspot: "emits:" & $stmtIdx)
      return @[runs]
  for line in text.splitLines:
    let stripped = line.strip()
    if stripped.startsWith("event "):
      let nm = stripped[6 ..< stripped.len].split(':')[0].strip()
      result.add @[CodeRun(text: "  "),
        CodeRun(text: stripped, capture: "@keyword",
          hotspot: "handler:" & nm)]
    else:
      var runs: CodeLine = @[CodeRun(text: "  ")]
      runs.add nimLineRuns(line)
      result.add runs

proc nearRect(p: Vec2; outside: bool; r: Rect;
            pad = 40'f32): bool =
  ## pointer proximity for insert markers: inside the rect inflated
  ## by pad vertically (and a few px horizontally for the panel edge)
  not outside and p.x >= r.x - 8'f32 and p.x <= r.x + r.w + 8'f32 and
    p.y >= r.y - pad and p.y <= r.y + r.h + pad

proc wrapCodeRuns(runs: CodeLine; maxCells = 34): seq[CodeLine] =
  ## split a run line into <= maxCells-wide lines (inspector pane
  ## width); breaks at run boundaries when the whole run fits on the
  ## next line, else splits the run. Continuation lines get a
  ## two-space indent run.
  var cur: CodeLine
  var cells = 0
  for run in runs:
    var text = run.text
    while text.len > 0:
      let room = maxCells - cells
      if room <= 0:
        result.add cur
        cur = @[CodeRun(text: "  ")]
        cells = 2
        continue
      if cells > 2 and text.len > room and text.len <= maxCells - 2:
        result.add cur
        cur = @[CodeRun(text: "  ")]
        cells = 2
        continue
      let take = min(room, text.len)
      cur.add CodeRun(text: text[0 ..< take], capture: run.capture,
        hotspot: run.hotspot)
      cells += take
      text = text[take ..< text.len]
  if cur.len > 0 or result.len == 0:
    result.add cur
proc parseIdx(s: string; fromIdx: int): int =
  result = -1
  try:
    result = parseInt(s[fromIdx ..< s.len])
  except ValueError:
    discard

proc toggleOpen(st: var EditorUiState; v: WidgetDefView; hotspot: string;
                anchor: WidgetId) =
  let cur = st.defFormOpen.value
  if hotspot == "params":
    let wasParams = cur == "params" or cur.startsWith("param:")
    st.defFormOpen := (if wasParams: "" else: "params")
    if not wasParams:
      st.defFormAnchor := anchor.widgetIdLabel
    return
  if hotspot.startsWith("param:"):
    st.defFormOpen := hotspot
    st.defFormAnchor := anchor.widgetIdLabel
    try:
      st.defFormParam := parseInt(hotspot[6 ..< hotspot.len])
    except ValueError:
      discard
    return
  if hotspot == cur:
    st.defFormOpen := ""
    return
  st.defFormOpen := hotspot
  st.defFormAnchor := anchor.widgetIdLabel
  if hotspot.startsWith("insert:"):
    st.defInsertKind := ""
    st.defInsertName := ""
    st.defInsertFields := ""
    st.defInsertBody := "discard"
  elif hotspot.startsWith("emits:"):
    try:
      let idx = parseInt(hotspot[6 ..< hotspot.len])
      for e in v.emits:
        if e.stmtIdx == idx:
          st.defEmitsText := e.fullText
    except ValueError:
      discard
  elif hotspot.startsWith("handler:"):
    let nm = hotspot[8 ..< hotspot.len]
    for h in v.handlers:
      if h.name == nm:
        st.defInsertBody := h.bodyText

proc noteSpanClick(st: var EditorUiState; v: WidgetDefView;
                   clicked: var string; clickedId: var WidgetId) =
  if clicked.len > 0:
    toggleOpen(st, v, clicked, clickedId)
    clicked = ""
    clickedId = WidgetId()

proc applyCandStatus(m: var EditorModel; st: var EditorUiState;
                     cand: NifNode): bool =
  let err = applyDefCandidate(m, st, cand)
  if err.len > 0:
    m.status = err
    false
  else:
    m.status = "Definition updated"
    true

proc paramEditor(m: var EditorModel; st: var EditorUiState;
                 v: WidgetDefView): WidgetNode =
  var rows: seq[WidgetNode]
  for i in 0 ..< st.defParamRows.len:
    let rowName = st.defParamRows[i].name
    let rowKind = st.defParamRows[i].kind
    let nameField = st.debouncedField(st.defParamRows[i].nameCell,
        (ifDefParamName, rowName), val):
      TextField(widgetId("uisnap/codeform/pname/" & rowName), val, "name",
        width = 120)
    var cells: seq[WidgetNode] = @[nameField]
    if rowKind == "typed":
      let typeField = st.debouncedField(st.defParamRows[i].typeCell,
          (ifDefParamType, rowName), val):
        TextField(widgetId("uisnap/codeform/ptype/" & rowName), val, "type",
          width = 150)
      cells.add typeField
    else:
      let defaultField = st.debouncedField(st.defParamRows[i].defaultCell,
          (ifDefParamDefault, rowName), val):
        TextField(widgetId("uisnap/codeform/pdef/" & rowName), val,
          "default", width = 150)
      cells.add defaultField
    var removed = false
    let delBtn = Button(widgetId("uisnap/codeform/pdel/" & rowName), "X",
                        width = 30):
      event Pressed:
        removed = true
    if removed:
      let (foundTop, top0) = defTopNif(m, st.defName)
      if foundTop:
        var cand = top0
        let err = removeDefParam(cand, i)
        if err.len == 0: discard applyCandStatus(m, st, cand)
        else: m.status = err
    cells.add delBtn
    rows.add row(cells, gap = 4'px, align = AlignCenter)
  var added = false
  let addBtn = Button(widgetId("uisnap/codeform/padd"), "+ param"):
    event Pressed:
      added = true
  if added:
    let (foundTop, top0) = defTopNif(m, st.defName)
    if foundTop:
      var fresh = "param"
      var n = 0
      while fresh in v.params.mapIt(it.name):
        inc n
        fresh = "param" & $n
      var cand = top0
      let err = addDefParam(cand, fresh, "int")
      if err.len == 0: discard applyCandStatus(m, st, cand)
      else: m.status = err
  rows.add addBtn
  column(rows, gap = 4'px)

proc returnEditor(m: var EditorModel; st: var EditorUiState;
                  v: WidgetDefView): WidgetNode =
  ## return type + pragma features + category, as direct controls
  ## (buttons/checkboxes, no nested popups) for the anchored popover
  var rows: seq[WidgetNode]
  let curRet = if v.hasReturn: v.returnText else: ""
  var optBtns: seq[WidgetNode]
  var retOpts = @["(none)"]
  for o in defReturnOptions: retOpts.add o
  for opt in retOpts:
    var hit = false
    let isCur = (opt == "(none)" and curRet.len == 0) or opt == curRet
    let b = Button(widgetId("uisnap/codeform/retopt/" & opt), opt,
                   selected = isCur):
      event Pressed:
        hit = true
    if hit:
      let (foundTop, top0) = defTopNif(m, st.defName)
      if foundTop:
        var cand = top0
        let err = setDefReturn(cand, if opt == "(none)": "" else: opt)
        if err.len == 0: discard applyCandStatus(m, st, cand)
        else: m.status = err
    optBtns.add b
  rows.add row([Label("return", size = 13, height = 24),
    row(optBtns, gap = 4'px)], gap = 6'px, align = AlignCenter)
  let customRet = st.debouncedField(st.defReturnText, (ifDefReturn, ""), val):
    TextField(widgetId("uisnap/codeform/retcustom"), val, "custom return type",
      width = 190)
  rows.add row([Label("custom", size = 13, height = 24), customRet],
    gap = 6'px, align = AlignCenter)
  var featNodes: seq[WidgetNode]
  for i, f in defFeatures:
    var on = i in st.defFeatSel.value
    let wasOn = on
    let cb = Checkbox(widgetId("uisnap/codeform/featlist/" & f), f, on)
    if on != wasOn:
      var sel = st.defFeatSel.value
      if on: sel.incl i
      else: sel.excl i
      st.defFeatSel := sel
      var feats: seq[string]
      for j in 0 ..< 64:
        if j in sel and j < defFeatures.len:
          feats.add defFeatures[j]
      let (foundTop, top0) = defTopNif(m, st.defName)
      if foundTop:
        var cand = top0
        let err = setDefFeatures(cand, feats, v.category)
        if err.len == 0: discard applyCandStatus(m, st, cand)
        else: m.status = err
    featNodes.add cb
  rows.add row(featNodes, gap = 6'px, align = AlignCenter)
  let catField = st.debouncedField(st.defCategoryText, (ifDefCategory, ""), val):
    TextField(widgetId("uisnap/codeform/cat"), val, "custom", width = 190)
  rows.add row([Label("category", size = 13, height = 24), catField],
    gap = 6'px, align = AlignCenter)
  column(rows, gap = 4'px)

proc emitsEditor(m: var EditorModel; st: var EditorUiState;
                 stmtIdx: int): WidgetNode =
  let field = st.debouncedField(st.defEmitsText, (ifDefEmits, $stmtIdx), val):
    TextField(widgetId("uisnap/codeform/emits/" & $stmtIdx), val,
      "emits Name(fields)", width = 300)
  var removed = false
  let delBtn = Button(widgetId("uisnap/codeform/emitsdel/" & $stmtIdx),
                      "delete"):
    event Pressed:
      removed = true
  if removed:
    let (foundTop, top0) = defTopNif(m, st.defName)
    if foundTop:
      var cand = top0
      let err = removeDefBodyStmt(cand, stmtIdx)
      if err.len == 0 and applyCandStatus(m, st, cand):
        st.defFormOpen := ""
      elif err.len > 0:
        m.status = err
  row([field, delBtn], gap = 4'px, align = AlignCenter)

proc handlerEditor(st: var EditorUiState; handlerName: string): WidgetNode =
  let field = st.debouncedField(st.defInsertBody,
      (ifDefHandlerBody, handlerName), val):
    MultilineField(widgetId("uisnap/codeform/handler/" & handlerName), val,
      "handler body", width = 320, rows = 4, maxLines = 10)
  column([Label("event " & handlerName, size = 13, height = 20), field],
    gap = 3'px)

proc insertEditor(m: var EditorModel; st: var EditorUiState; pos: int): WidgetNode =
  var nodes: seq[WidgetNode]
  var btns: seq[WidgetNode]
  for (kind, label) in [("emits", "+ emits"), ("handler", "+ handler"),
                        ("stmt", "+ statement")]:
    var hit = false
    let b = Button(widgetId("uisnap/codeform/ins/" & kind), label):
      event Pressed:
        hit = true
    if hit:
      st.defInsertKind := kind
    btns.add b
  nodes.add row(btns, gap = 4'px)
  case st.defInsertKind.value
  of "emits":
    let nameF = st.defInsertName.bound(val):
      TextField(widgetId("uisnap/codeform/insname"), val, "Name", width = 140)
    let fieldsF = st.defInsertFields.bound(val):
      TextField(widgetId("uisnap/codeform/insfields"), val, "fields: Type",
        width = 200)
    var added = false
    let addBtn = Button(widgetId("uisnap/codeform/insadd"), "Add emits"):
      event Pressed:
        added = true
    if added:
      let (foundTop, top0) = defTopNif(m, st.defName)
      if foundTop:
        var cand = top0
        let err = insertDefEmits(cand, pos, st.defInsertName.value,
          st.defInsertFields.value)
        if err.len == 0:
          if applyCandStatus(m, st, cand):
            st.defFormOpen := ""
            st.defInsertKind := ""
        else:
          m.status = err
    nodes.add row([nameF, fieldsF, addBtn], gap = 4'px, align = AlignCenter)
  of "handler":
    let nameF = st.defInsertName.bound(val):
      TextField(widgetId("uisnap/codeform/inshname"), val, "Event name",
        width = 140)
    let bodyF = st.defInsertBody.bound(val):
      MultilineField(widgetId("uisnap/codeform/inshbody"), val, "handler body",
        width = 320, rows = 4, maxLines = 10)
    var added = false
    let addBtn = Button(widgetId("uisnap/codeform/inshadd"), "Add handler"):
      event Pressed:
        added = true
    if added:
      let (foundTop, top0) = defTopNif(m, st.defName)
      if foundTop:
        var cand = top0
        let err = insertDefHandler(cand, pos, st.defInsertName.value,
          st.defInsertBody.value)
        if err.len == 0:
          if applyCandStatus(m, st, cand):
            st.defFormOpen := ""
            st.defInsertKind := ""
        else:
          m.status = err
    nodes.add nameF
    nodes.add bodyF
    nodes.add addBtn
  of "stmt":
    let bodyF = st.defInsertBody.bound(val):
      MultilineField(widgetId("uisnap/codeform/insstmt"), val, "statement nim",
        width = 320, rows = 3, maxLines = 8)
    var added = false
    let addBtn = Button(widgetId("uisnap/codeform/insaddstmt"), "Add statement"):
      event Pressed:
        added = true
    if added:
      let (foundTop, top0) = defTopNif(m, st.defName)
      if foundTop:
        var cand = top0
        let err = insertDefStmt(cand, pos, st.defInsertBody.value)
        if err.len == 0:
          if applyCandStatus(m, st, cand):
            st.defFormOpen := ""
            st.defInsertKind := ""
        else:
          m.status = err
    nodes.add bodyF
    nodes.add addBtn
  else:
    nodes.add Label("Pick what to insert.", size = 13, muted = true,
      height = 20)
  column(nodes, gap = 4'px)

widget CodeForm(m: var EditorModel, st: var EditorUiState) -> WidgetNode {.Region.}:
  watches m.version, st.defFormOpen, st.defInsertKind, st.defFormParam
  let (foundTop, top) = defTopNif(m, st.defName)
  var nodes: seq[WidgetNode]
  if not foundTop:
    nodes.add Label("Definition not found.", size = 13, muted = true,
      height = 20)
  else:
    let v = widgetDefView(top)
    if not v.ok:
      nodes.add Label(v.reason, size = 13, muted = true, height = 20)
    else:
      let open = st.defFormOpen.value
      ## reading the pointer notes PointerArea so the region wakes
      ## as the pointer approaches hidden insert markers
      let pointerNow = input.pointer
      let pointerGone = currentUi().inputSnapshot.pointerOutside
      ## reflow: wrap at the panel's measured width (previous frame;
      ## the strip box spans the full panel width) so wide panes
      ## unwrap lines instead of breaking them at a fixed column
      let panelId0 = widgetId("uisnap/codeform/panel")
      var maxCells = 34
      let prevPanel = widgetBounds(panelId0)
      let cellW = codeCellWidth(codeFontSize)
      if prevPanel.isSome and cellW > 0:
        maxCells = clamp(int((prevPanel.get.w - 16'f32) / cellW), 24, 160)
      var clicked = ""
      var clickedId = WidgetId()
      var hli = 0
      for hruns in wrapCodeRuns(headerRuns(v), maxCells):
        nodes.add CodeLineWidget(hruns,
          "uisnap/codeform/head" & $hli, clicked, clickedId, openHotspot = open)
        noteSpanClick(st, v, clicked, clickedId)
        inc hli
      for stmtIdx in 0 ..< v.bodyTexts.len:
        ## insertion markers reveal only when the pointer is near
        let insProbeId =
          widgetId("uisnap/codeform/insprobe" & $stmtIdx)
        nodes.add box(insProbeId, id = insProbeId,
          width = containerFraction(1), height = px(1))
        let insProbe = widgetBounds(insProbeId)
        let showIns = insProbe.isNone or
          open == "insert:" & $stmtIdx or
          nearRect(pointerNow, pointerGone, insProbe.get)
        if showIns:
          let insRuns: CodeLine = @[CodeRun(text: "  +",
            capture: "@comment", hotspot: "insert:" & $stmtIdx)]
          nodes.add CodeLineWidget(insRuns,
            "uisnap/codeform/ins" & $stmtIdx, clicked, clickedId,
            openHotspot = open)
          noteSpanClick(st, v, clicked, clickedId)
        var li = 0
        for runs in stmtRuns(v, stmtIdx):
          for wruns in wrapCodeRuns(runs, maxCells):
            nodes.add CodeLineWidget(wruns,
              "uisnap/codeform/s" & $stmtIdx & "/" & $li, clicked, clickedId,
              openHotspot = open)
            noteSpanClick(st, v, clicked, clickedId)
            inc li
      let tailProbeId = widgetId("uisnap/codeform/instailprobe")
      nodes.add box(tailProbeId, id = tailProbeId,
        width = containerFraction(1), height = px(1))
      let tailProbe = widgetBounds(tailProbeId)
      let showTail = tailProbe.isNone or
        open == "insert:" & $v.bodyTexts.len or
        nearRect(pointerNow, pointerGone, tailProbe.get)
      if showTail:
        let tailRuns: CodeLine = @[CodeRun(
          text: "  +", capture: "@comment",
          hotspot: "insert:" & $v.bodyTexts.len)]
        nodes.add CodeLineWidget(tailRuns,
          "uisnap/codeform/instail", clicked, clickedId, openHotspot = open)
        noteSpanClick(st, v, clicked, clickedId)
      ## the open editor floats as a popover anchored at the span
      ## that opened it; a click elsewhere (or Escape) closes it,
      ## but a span click this frame wins (it changed the editor)
      let curOpen = st.defFormOpen.value
      if curOpen.len > 0 and st.defFormAnchor.value.len > 0:
        var editorNode: WidgetNode
        var haveEditor = true
        if curOpen == "params" or curOpen.startsWith("param:"):
          editorNode = paramEditor(m, st, v)
        elif curOpen == "return":
          editorNode = returnEditor(m, st, v)
        elif curOpen.startsWith("emits:"):
          let ei = parseIdx(curOpen, 6)
          if ei >= 0: editorNode = emitsEditor(m, st, ei)
          else: haveEditor = false
        elif curOpen.startsWith("handler:"):
          editorNode = handlerEditor(st, curOpen[8 ..< curOpen.len])
        elif curOpen.startsWith("insert:"):
          let ii = parseIdx(curOpen, 7)
          if ii >= 0: editorNode = insertEditor(m, st, ii)
          else: haveEditor = false
        else:
          haveEditor = false
        if haveEditor:
          let popKey = widgetId("uisnap/codeform/pop")
          let anchorId = widgetId(st.defFormAnchor.value)
          if curOpen == open and
              (pressedOutside(popKey, anchorId) or takeKey(Escape)):
            st.defFormOpen := ""
          else:
            popover(popKey, anchorId, editorNode, offsetY = 4)
  let body = column(nodes, gap = 2'px, padding = 8'px)
  var hostUi = currentUi()
  let bodyH = contentSize(body, hostUi.viewport(),
    hostUi.gui.runtime.layout.fontSize).height
  let panelId = widgetId("uisnap/codeform/panel")
  let strip = box(panelId, id = panelId, width = containerFraction(1),
    height = px(1))
  let panelArea = DrawArea(offsetHeight: bodyH + 2'f32)
  hostUi.gui.paintAt(0, panelId,
    fill(hostUi.theme.panel, 8'f32, panelArea))
  hostUi.gui.paintAt(0, panelId, OutlineRoundedRect(
    roundedStroke: hostUi.theme.border, cornerRadius: 8'f32,
    area: panelArea))
  column([strip, body], gap = 0'px)