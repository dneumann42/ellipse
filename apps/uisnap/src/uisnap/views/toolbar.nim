## project toolbar: sits above the dock (not a dock pane). Emits
## semantic events; EditorApp (controller) handles them.

import ellipse/ui/widgets
import ../model/types
import ../controller/runtime

widget Toolbar(m: var EditorModel,
               rt: HotloadRuntime) -> WidgetNode {.Region.}:
  emits SaveRequested()
  emits NewProjectToggled()
  emits DockResetRequested()
  watches m.version
  var doNew, doReset, doSave: bool
  let newBtn = Button(widgetId("uisnap/newproj"), "File", flat = true):
    event Pressed:
      doNew = true
  let resetBtn = Button(widgetId("uisnap/resetdock"), "Reset layout", flat = true):
    event Pressed:
      doReset = true
  let saveLabel = if m.isScratch: "Save project…"
                 elif m.dirty: "Save *"
                 else: "Save"
  let saveBtn = Button(widgetId("uisnap/save"), saveLabel):
    event Pressed:
      doSave = true
  if doNew:
    emit NewProjectToggled()
  if doReset:
    emit DockResetRequested()
  if doSave:
    emit SaveRequested()
  let title = if m.isScratch:
      m.projectName & (if m.dirty: " (unsaved changes)" else: " (scratch)")
    elif m.projectName.len > 0:
      m.projectName & "  -  " & m.projectRoot
    else:
      "No project open"
  let build = if rt.supervisor != nil: rt.supervisor.statusText() else: ""
  Row([newBtn, resetBtn, saveBtn,
       Label(title, size = 14, height = 26).withSizing(
         grow = 1, shrink = 1, limits = SizeLimits(min: px(0))),
       Label(build, size = 13, muted = true, height = 26).withSizing(
         shrink = 1, limits = SizeLimits(min: px(0))),
       Label(m.status, size = 13, muted = true, height = 26).withSizing(
         grow = 1, shrink = 1, limits = SizeLimits(min: px(0)))],
      gap = 6'px, padding = (3'px, 6'px), align = AlignCenter)
