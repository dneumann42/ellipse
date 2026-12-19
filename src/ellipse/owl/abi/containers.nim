import std/[tables]
import ./state
import ../../ui/widgets

proc ellipse_container_set_gap*(app: pointer; unit: cint; amount: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.topFrame.gap = abiLen(unit, amount)

proc ellipse_container_set_padding*(app: pointer;
    leftU: cint; leftA: cfloat; topU: cint; topA: cfloat;
    rightU: cint; rightA: cfloat; bottomU: cint; bottomA: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.topFrame.padding = Insets(left: abiLen(leftU, leftA),
      top: abiLen(topU, topA), right: abiLen(rightU, rightA),
      bottom: abiLen(bottomU, bottomA))

proc ellipse_container_set_justify*(app: pointer; justify: cint) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).topFrame.justify = abiJustify(justify)

proc ellipse_container_set_align*(app: pointer; align: cint) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).topFrame.align = abiAlign(align)

proc ellipse_row_begin*(app: pointer; gapU: cint; gapA: cfloat;
                        justify: cint; align: cint;
                        widthU: cint; widthA: cfloat;
                        heightU: cint; heightA: cfloat): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Row, gap: abiLen(gapU, gapA),
      justify: abiJustify(justify), align: abiAlign(align),
      width: abiLen(widthU, widthA), height: abiLen(heightU, heightA)))
    result = 1

proc ellipse_column_begin*(app: pointer; gapU: cint; gapA: cfloat;
                           justify: cint; align: cint;
                           widthU: cint; widthA: cfloat;
                           heightU: cint; heightA: cfloat): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Column, gap: abiLen(gapU, gapA),
      justify: abiJustify(justify), align: abiAlign(align),
      width: abiLen(widthU, widthA), height: abiLen(heightU, heightA)))
    result = 1

proc ellipse_row_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    result = h.addNode(row(h.childSeq(f.nodes), gap = f.gap,
      padding = f.padding, justify = f.justify, align = f.align,
      width = f.width, height = f.height))

proc ellipse_column_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    result = h.addNode(column(h.childSeq(f.nodes), gap = f.gap,
      padding = f.padding, justify = f.justify, align = f.align,
      width = f.width, height = f.height))

proc ellipse_box_begin*(app: pointer; key: cstring;
                        widthU: cint; widthA: cfloat;
                        heightU: cint; heightA: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let id = widgetId(cs(key))
    let handle = h.addNode(box(id, width = abiLen(widthU, widthA),
      height = abiLen(heightU, heightA), id = id))
    h.pushFrame(Frame(kind: FrameKind.Box, key: cs(key), nodeId: cast[int](handle)))
    result = handle

proc ellipse_box_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    result = cast[pointer](f.nodeId)

proc ellipse_spacer*(app: pointer; widthU: cint; widthA: cfloat;
                     heightU: cint; heightA: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let s = stateOf(h)
    inc s.spacerCount
    let id = widgetId("ellipse/spacer/" & $s.spacerCount)
    result = h.addNode(box(id, width = abiLen(widthU, widthA),
      height = abiLen(heightU, heightA), id = id))

proc ellipse_section_begin*(app: pointer; title: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Section, title: cs(title)))
    result = 1

proc ellipse_section_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    result = h.addNode(Section(h.ui, f.title, h.childSeq(f.nodes)))

proc ellipse_toolbar_begin*(app: pointer; align: cint): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Toolbar, align: abiAlign(align)))
    result = 1

proc ellipse_toolbar_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    result = h.addNode(Toolbar(h.childSeq(f.nodes), align = f.align))

proc ellipse_card_row_begin*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.CardRow))
    result = 1

proc ellipse_card_row_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    result = h.addNode(CardRow(h.childSeq(f.nodes)))

proc ellipse_card_begin*(app: pointer; title: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Card, title: cs(title)))
    result = 1

proc ellipse_card_actions_begin*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.topFrame.inFooter = true
    h.topFrame.hasFooter = true
    result = 1

proc ellipse_card_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    let body = h.singleOrColumn(f.nodes)
    let actions = if f.footer.len > 0: h.singleOrColumn(f.footer)
                  else: default(WidgetNode)
    result = h.addNode(Card(h.ui, f.title, body, actions))

proc ellipse_dialog_begin*(app: pointer; title: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Dialog, title: cs(title)))
    result = 1

proc ellipse_footer_begin*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.topFrame.inFooter = true
    h.topFrame.hasFooter = true
    result = 1

proc ellipse_footer_end*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).topFrame.inFooter = false
    result = 1

proc ellipse_dialog_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    result = h.addNode(Dialog(h.ui, f.title, h.childSeq(f.nodes),
      h.childSeq(f.footer)))

proc ellipse_modal_begin*(app: pointer; key: cstring; title: cstring;
                          width: cfloat; dismissable: cint;
                          headerFlags: cint): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Modal, key: cs(key), title: cs(title),
      modalWidth: float32(width), dismissable: dismissable != 0,
      headerFlags: headerFlags))
    result = 1

proc ellipse_modal_external_begin*(app: pointer; key: cstring; title: cstring;
                                   width: cfloat; dismissable: cint;
                                   headerFlags: cint; monitor: cstring;
                                   x: cint; y: cint; requireExact: cint): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Modal, key: cs(key), title: cs(title),
      modalWidth: float32(width), dismissable: dismissable != 0,
      headerFlags: headerFlags, presentation: externalOverlay(cs(monitor), x, y, requireExact != 0)))
    result = 1

proc ellipse_modal_end*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let f = h.popFrame()
    let header = DialogHeader(
      enabled: (f.headerFlags and 1) != 0,
      draggable: (f.headerFlags and 2) != 0,
      fullscreen: (f.headerFlags and 4) != 0,
      closeButton: (f.headerFlags and 8) != 0)
    s.dismissReason[f.key] = ""
    var node: WidgetNode
    handleEvents:
      event DialogDismissed(e):
        s.dismissReason[f.key] = e.reason
      node = Modal(h.ui, f.key, f.title, h.childSeq(f.nodes),
        h.childSeq(f.footer), header = header,
        width = f.modalWidth, dismissable = f.dismissable, presentation = f.presentation)
    discard node # floating layer; not part of the parent layout
    result = 1

proc ellipse_node_set_size*(app: pointer; node: pointer;
                            widthU: cint; widthA: cfloat;
                            heightU: cint; heightA: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let id = cast[int](node)
    if id in s.nodes:
      s.nodes[id].setNodeSize(abiLen(widthU, widthA), abiLen(heightU, heightA))

proc ellipse_node_set_grow*(app: pointer; node: pointer; grow: cfloat;
                            shrink: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let id = cast[int](node)
    if id in s.nodes:
      s.nodes[id] = s.nodes[id].withSizing(grow = float32(grow),
        shrink = float32(shrink))

proc ellipse_node_set_limits*(app: pointer; node: pointer;
                              minU: cint; minA: cfloat;
                              maxU: cint; maxA: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let id = cast[int](node)
    if id in s.nodes:
      var limits = SizeLimits()
      limits.min = abiLen(minU, minA)
      if not (maxU == 0 and maxA == 0):
        limits.max = abiLen(maxU, maxA)
      s.nodes[id] = s.nodes[id].withSizing(limits = limits)

proc ellipse_node_set_gap*(app: pointer; node: pointer;
                           unit: cint; amount: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let id = cast[int](node)
    if id in s.nodes:
      s.nodes[id].setNodeGap(abiLen(unit, amount))

proc ellipse_node_set_padding*(app: pointer; node: pointer;
    leftU: cint; leftA: cfloat; topU: cint; topA: cfloat;
    rightU: cint; rightA: cfloat; bottomU: cint; bottomA: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let id = cast[int](node)
    if id in s.nodes:
      s.nodes[id].setNodePadding(Insets(left: abiLen(leftU, leftA),
        top: abiLen(topU, topA), right: abiLen(rightU, rightA),
        bottom: abiLen(bottomU, bottomA)))

proc ellipse_node_set_justify*(app: pointer; node: pointer; justify: cint) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let id = cast[int](node)
    if id in s.nodes:
      s.nodes[id].setNodeJustify(abiJustify(justify))

proc ellipse_node_set_align*(app: pointer; node: pointer; align: cint) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let id = cast[int](node)
    if id in s.nodes:
      s.nodes[id].setNodeAlign(abiAlign(align))

proc ellipse_dismissed*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    result = if s.dismissReason.getOrDefault(cs(key), "").len > 0: 1 else: 0

proc ellipse_dismiss_reason*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).dismissReason.getOrDefault(cs(key), ""))
proc ellipse_dock_begin*(app: pointer; key: cstring; gapU: cint; gapA: cfloat;
                         radius: cfloat): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.Dock, key: cs(key),
      gap: abiLen(gapU, gapA), radiusF: float32(radius)))
    result = 1

proc ellipse_dock_pane_begin*(app: pointer; zone: cint; paneId: cstring;
                              title: cstring; sizeU: cint; sizeA: cfloat;
                              radius: cfloat): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.pushFrame(Frame(kind: FrameKind.DockPane, key: cs(paneId),
      title: cs(title), width: abiLen(sizeU, sizeA),
      zone: if zone in 0 .. 4: cast[DockZone](zone) else: dzCenter,
      radiusF: float32(radius)))
    result = 1

proc ellipse_dock_pane_end*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    let captured = h.singleOrColumn(f.nodes)
    h.topFrame.decls.add DockPaneDecl(id: f.key, title: f.title, zone: f.zone,
      size: f.width, radius: f.radiusF,
      body: proc(u: var WidgetUi): WidgetNode = captured)
    result = 1

proc ellipse_dock_end*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let f = h.popFrame()
    s.dockEvents[f.key] = ""
    var node: WidgetNode
    handleEvents:
      event DockPaneClosed(e):
        s.dockEvents[f.key] = "closed:" & e.id
      event DockPaneUndocked(e):
        s.dockEvents[f.key] = "undocked:" & e.id
      event DockPaneDocked(e):
        s.dockEvents[f.key] = "docked:" & e.id & ":" & $e.zone
      node = DockView(h.ui, f.key, f.decls, gap = f.gap, radius = f.radiusF)
    result = h.addNode(node)

proc ellipse_dock_reset*(app: pointer; key: cstring) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.ui.resetDock(cs(key))

proc ellipse_dock_event*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  ## last dock event for key ("closed:id" / "undocked:id" /
  ## "docked:id:zone"), cleared by reading; "" when none
  guarded(app):
    let s = stateOf(hostOf(app))
    let k = cs(key)
    result = retText(s.dockEvents.getOrDefault(k, ""))
    s.dockEvents[k] = ""
