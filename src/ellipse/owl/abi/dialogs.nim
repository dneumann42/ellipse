import std/[json, jsonutils, monotimes, options, tables, times]
import ./state
import ./builders
import ../../ui/widgets
import ../../fileDialogs
import ../../drivers
import niftree
import nifkit

proc ellipse_popover*(app: pointer; key: cstring; anchor: cstring;
                      content: pointer; offsetY: cfloat; z: cint;
                      padding: cfloat; passThrough: cint): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    defer: h.detachNode(content)
    h.ui.popover(widgetId(cs(key)), widgetId(cs(anchor)), h.nodeOf(content),
      offsetY = float32(offsetY), z = int(z), padding = float32(padding),
      passThrough = passThrough != 0)
    result = 1

proc ellipse_popover_external*(app: pointer; key: cstring; anchor: cstring;
                               content: pointer; title: cstring; padding: cfloat;
                               passThrough: cint; monitor: cstring; x: cint; y: cint;
                               requireExact: cint): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    defer: h.detachNode(content)
    h.ui.popover(widgetId(cs(key)), widgetId(cs(anchor)), h.nodeOf(content),
      padding = float32(padding), passThrough = passThrough != 0, title = cs(title),
      presentation = externalOverlay(cs(monitor), x, y, requireExact != 0))
    result = 1

proc ellipse_overlay_monitors_json*(app: pointer): cstring {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    result = retText(if h.headless: "[]" else: $jsonutils.toJson(overlayMonitors()))

proc ellipse_overlay_status*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    result = cint(ord(hostOf(app).ui.overlayStatus(cs(key)).placement))

proc ellipse_overlay_detail*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(hostOf(app).ui.overlayStatus(cs(key)).detail)

proc ellipse_tooltip*(app: pointer; key: cstring; text: cstring;
                      shortcut: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.ui.tooltip(widgetId(cs(key)), cs(text), cs(shortcut))
    result = 1

proc ellipse_tooltip_rows*(app: pointer; key: cstring; title: cstring;
                           rowsB: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let flat = h.listOf(rowsB)
    var rows: seq[tuple[key, val: string]]
    var i = 0
    while i + 1 < flat.len:
      rows.add (flat[i], flat[i + 1])
      i += 2
    let bodyNode = tooltipRows(h.ui, rows)
    let captured = bodyNode
    let anchor = widgetId(cs(key))
    discard title
    h.ui.tooltipBody(anchor, proc(u: var WidgetUi): WidgetNode =
      captured)
    result = 1

proc ellipse_tip_begin*(app: pointer; key: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let id = widgetId(cs(key))
    h.ui.flushReads()
    let entry = h.ui.gui.enterRegion(id, onChange(), Hash(0), false)
    h.pushFrame(Frame(kind: FrameKind.Capture, key: cs(key), entry: entry,
      entryRun: entry.run, hasEntry: true))
    result = 1

proc ellipse_tip_end*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let f = h.popFrame()
    if f.entryRun:
      h.ui.gui.leaveRegion(f.entry, h.singleOrColumn(f.nodes))
    else:
      h.ui.gui.abortRegion(f.entry)
    let bodyNode = h.ui.gui.placeholder(f.entry)
    let captured = bodyNode
    h.ui.tooltipBody(widgetId(f.key), proc(u: var WidgetUi): WidgetNode =
      captured)
    result = 1

proc ellipse_toast*(app: pointer; message: cstring; seconds: cfloat): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let born = getMonoTime()
    let until = born + initDuration(milliseconds = int(float32(seconds) * 1000))
    h.ui.toasts.add ToastNote(message: cs(message), until: until, born: born)
    h.ui.gui.wakeAt(until)
    result = 1

proc queueMessage(h: OwlHost; message: cstring; buttonsB: pointer;
                  title, detail: cstring; defaultIdx, cancelIdx: int64;
                  input: cint; text, placeholder: cstring;
                  presentation = OverlayPresentation()): int64 =
  let s = stateOf(h)
  checkBuild(h)
  let serial = h.ui.messageSerial + 1
  let done = proc(index: int; text: string) {.closure.} =
    s.msgAnswers[serial] = (int64(index), text)
  h.ui.messageBox(cs(message), h.listOf(buttonsB), title = cs(title),
    detail = cs(detail), default = int(defaultIdx),
    cancelIndex = int(cancelIdx), input = input != 0, text = cs(text),
    placeholder = cs(placeholder), onDone = done, presentation = presentation)
  serial

proc ellipse_message_box*(app: pointer; message: cstring; buttonsB: pointer;
                          title: cstring; detail: cstring;
                          defaultIdx: int64; cancelIdx: int64;
                          input: cint; text: cstring;
                          placeholder: cstring): int64 {.exportc, dynlib.} =
  guarded(app):
    result = queueMessage(hostOf(app), message, buttonsB, title, detail,
      defaultIdx, cancelIdx, input, text, placeholder)

proc ellipse_message_box_external*(app: pointer; message: cstring; buttonsB: pointer;
                                   title: cstring; detail: cstring;
                                   defaultIdx: int64; cancelIdx: int64;
                                   input: cint; text: cstring; placeholder: cstring;
                                   monitor: cstring; x: cint; y: cint;
                                   requireExact: cint): int64 {.exportc, dynlib.} =
  guarded(app):
    result = queueMessage(hostOf(app), message, buttonsB, title, detail,
      defaultIdx, cancelIdx, input, text, placeholder,
      externalOverlay(cs(monitor), x, y, requireExact != 0))

proc ellipse_message_poll*(app: pointer; serial: int64): cint {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    if serial in s.msgAnswers:
      let ans = s.msgAnswers[serial]
      s.msgIndex = ans.index
      s.msgText = ans.text
      s.msgAnswers.del(serial)
      result = 1

proc ellipse_message_answer*(app: pointer): int64 {.exportc, dynlib.} =
  guarded(app):
    result = stateOf(hostOf(app)).msgIndex

proc ellipse_message_text*(app: pointer): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).msgText)

proc filtersOf(h: OwlHost; b: pointer): seq[FileFilter] =
  let flat = h.listOf(b)
  var i = 0
  while i + 1 < flat.len:
    result.add FileFilter(name: flat[i], pattern: flat[i + 1])
    i += 2

proc ellipse_open_file*(app: pointer; filtersB: pointer;
                        defaultLocation: cstring;
                        allowMany: cint): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    if h.headless:
      raise newException(ValueError, "ellipse: file dialogs need a windowed app")
    result = if openFileDialog(h.app.window, filtersOf(h, filtersB),
      cs(defaultLocation), allowMany = allowMany != 0): 1 else: 0

proc ellipse_save_file*(app: pointer; filtersB: pointer;
                        defaultLocation: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    if h.headless:
      raise newException(ValueError, "ellipse: file dialogs need a windowed app")
    result = if saveFileDialog(h.app.window, filtersOf(h, filtersB),
      cs(defaultLocation)): 1 else: 0

proc ellipse_open_folder*(app: pointer; defaultLocation: cstring): cint {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    if h.headless:
      raise newException(ValueError, "ellipse: file dialogs need a windowed app")
    result = if openFolderDialog(h.app.window, cs(defaultLocation)): 1 else: 0

proc ellipse_file_dialog_poll*(app: pointer): cint {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let r = takeFileDialogResult()
    if r.isSome:
      s.fdPaths = r.get.paths
      s.fdFilter = int64(r.get.filter)
      s.fdMessage = r.get.message
      s.fdOutcome = case r.get.outcome
        of fdPicked: 1
        of fdCancelled: 2
        of fdFailed: 3
      result = 1

proc ellipse_file_dialog_count*(app: pointer): int64 {.exportc, dynlib.} =
  guarded(app):
    result = int64(stateOf(hostOf(app)).fdPaths.len)

proc ellipse_file_dialog_path*(app: pointer; index: int64): cstring {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    result = if index >= 0 and index < s.fdPaths.len:
               retText(s.fdPaths[int(index)])
             else:
               retText("")

proc ellipse_file_dialog_filter*(app: pointer): int64 {.exportc, dynlib.} =
  guarded(app):
    result = stateOf(hostOf(app)).fdFilter

proc ellipse_file_dialog_outcome*(app: pointer): int64 {.exportc, dynlib.} =
  guarded(app):
    result = stateOf(hostOf(app)).fdOutcome

proc ellipse_file_dialog_message*(app: pointer): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).fdMessage)

proc ellipse_tree_editor_new*(app: pointer; path: cstring;
                              source: cstring): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    registerVendoredDrivers()
    let drv = driverForPath(cs(path))
    let r = tryTreeEditor(drv, cs(path), cs(source), defaultCodecLimits())
    if not r.ok:
      abiLastError = r.message
      result = nil
    else:
      inc s.nextEditor
      s.editors[s.nextEditor] = r.state
      result = cast[pointer](s.nextEditor)

proc ellipse_tree_editor_text*(app: pointer; handle: pointer): cstring {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let st = s.editors.getOrDefault(cast[int](handle))
    result = retText(if st.isNil: "" else: st.editorText())

proc ellipse_tree_editor_set_text*(app: pointer; handle: pointer;
                                   text: cstring) {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let id = cast[int](handle)
    let st = s.editors.getOrDefault(id)
    if st.isNil:
      raise newException(ValueError, "ellipse: bad tree editor handle")
    let r = tryTreeEditor(st.driver, st.path, cs(text), st.limits)
    if not r.ok:
      abiLastError = r.message
    else:
      s.editors[id] = r.state

proc ellipse_tree_editor_free*(app: pointer; handle: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).editors.del(cast[int](handle))

proc ellipse_tree_editor*(app: pointer; key: cstring; handle: pointer;
                          width: cfloat; height: cfloat;
                          minRows: cint; grow: cfloat): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    checkBuild(h)
    let k = cs(key)
    var st = s.editors.getOrDefault(cast[int](handle))
    if st.isNil:
      raise newException(ValueError, "ellipse: bad tree editor handle")
    s.editRejected[k] = ""
    var node: WidgetNode
    handleEvents:
      event EditRejected(e):
        s.editRejected[k] = e.message
      node = TreeEditor(widgetId(k), h.ui, st, width = float32(width),
        height = float32(height), minRows = int(minRows),
        grow = float32(grow))
    result = h.addNode(node)

proc ellipse_tree_editor_rejected*(app: pointer; key: cstring): cstring {.exportc, dynlib.} =
  guarded(app):
    result = retText(stateOf(hostOf(app)).editRejected.getOrDefault(cs(key), ""))
