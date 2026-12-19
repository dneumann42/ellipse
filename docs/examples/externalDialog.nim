## External dialog/popover example. See docs/external-windows.md.
##
## Build (from the repository root, helper first):
##   nimble overlayHelper
##   nim c -r -d:release -o:bin/external-dialog docs/examples/externalDialog.nim
##
## The helper (bin/ellipse-overlay) must sit beside this executable, or set
## ELLIPSE_OVERLAY_HELPER to its absolute path. Set
## ELLIPSE_EXAMPLE_OPEN_DIALOG=1 to open the external dialog at startup
## (handy for smoke tests: the helper process appears beside this one).

import std/[os, strformat]
import ellipse/applications
import ellipse/ui/widgets

var
  monitors: seq[OverlayMonitor]
  monitorIndex = 0
  posX = 100
  posY = 90
  showDialog, showPopover: bool
  dialogChoice = 0
  dialogName = watched("")
  answer: string
  dialogStatus, alertStatus: ref OverlayStatus

proc hint*(ui: var WidgetUi; text: string): WidgetNode =
  Label(ui, text, size = 14, muted = true, height = 22)

proc placementText(status: OverlayStatus): string =
  case status.placement
  of overlayInactive: ""
  of overlayPending: "Opening external window..."
  of overlayPositioned: "Positioned on the requested monitor"
  of overlayLayerAnchored: "Anchored with Wayland layer-shell"
  of overlayCompositorPlaced: "Placed by the compositor: " & status.detail
  of overlayFailed: "Failed: " & status.detail
  of overlayClosed: "Window closed"

proc statusCallback(target: ref OverlayStatus): proc(status: OverlayStatus) {.closure.} =
  result = proc(status: OverlayStatus) {.closure.} =
    target[] = status
    if status.detail.len > 0: answer = status.detail

widget ExternalDialogBody(ui: var WidgetUi) -> WidgetNode:
  if dialogStatus == nil: new(dialogStatus)
  if alertStatus == nil: new(alertStatus)
  let monitor = if monitors.len > 0:
                  monitors[clamp(monitorIndex, 0, monitors.high)]
                else: OverlayMonitor(width: 1280, height: 720)
  posX = clamp(posX, 0, max(0, monitor.width - 1))
  posY = clamp(posY, 0, max(0, monitor.height - 1))

  var dialogPressed, alertPressed, popoverPressed, popoverDone, dialogOk: bool
  let dialogButton = Button(widgetId("ext/open-dialog"), ui, "External dialog (centered)"):
    event Pressed: dialogPressed = true
  let alertButton = Button(widgetId("ext/open-alert"), ui, "External alert at X/Y"):
    event Pressed: alertPressed = true
  let popoverButton = Button(widgetId("ext/open-popover"), ui, "Anchored popover"):
    event Pressed: popoverPressed = true

  if dialogPressed: showDialog = true
  if popoverPressed: showPopover = true

  ## One-shot helpers: messageBox/alert/confirm/ask/prompt queue a request on
  ## every call, so call them only on the frame the button was pressed.
  ## Modal and popover below are the opposite: declare them every frame
  ## while open, and stop when they close.
  if alertPressed:
    ui.alert("This alert runs in the ellipse-overlay helper process, " &
             "placed at the requested offset on the selected monitor.",
      title = "External alert",
      presentation = externalOverlay(monitor.id, int32(posX), int32(posY),
        onStatus = statusCallback(alertStatus)),
      onDone = proc() {.closure.} =
        answer = "Alert dismissed")

  if showDialog:
    var dismissed = ""
    let okButton = Button(widgetId("ext/dialog/ok"), ui, "OK"):
      event Pressed: dialogOk = true
    # The ComboBox dropdown is a popover anchored inside this external
    # dialog; it opens as its own helper window over the dialog.
    # ELLIPSE_EXAMPLE_OPEN_COMBO=1 forces it open (smoke tests).
    if getEnv("ELLIPSE_EXAMPLE_OPEN_COMBO") == "1":
      ui.popup = widgetId("ext/dialog/combo")
    let combo = ComboBox(widgetId("ext/dialog/combo"), ui, "ext/dialog/combo",
      ["Alpha", "Beta", "Gamma"], dialogChoice, width = 220)
    # Form state lives in this (parent) process: typing in the helper
    # window updates dialogName here, and OK below yields both values.
    let nameField = dialogName.bound(v): TextField(
      widgetId("ext/dialog/name"), ui, v, "Your name", width = 220)
    let body = @[Label(ui, "This dialog is a separate native window. " &
      "Widget state and callbacks still live in this process; only draw " &
      "commands and input cross to the helper. OK yields the form values."),
      nameField, combo]
    handleEvents:
      event DialogDismissed(e):
        dismissed = e.reason
      discard Modal(ui, "ext/dialog", "External dialog", body, [okButton],
        presentation = externalOverlay(
          onStatus = statusCallback(dialogStatus)))
    if dialogOk:
      showDialog = false
      answer = "Submitted: name=\"" & dialogName.value & "\", choice=" &
        ["Alpha", "Beta", "Gamma"][dialogChoice]
    elif dismissed.len > 0:
      showDialog = false
      answer = "Dialog dismissed (" & dismissed & ")" &
        (if dismissed == "external-error":
           ": " & ui.overlayStatus("ext/dialog").detail else: "")

  let popoverStatus = ui.overlayStatus("ext/popover")
  if showPopover and ui.pressedOutside(widgetId("ext/popover"),
        widgetId("ext/open-popover")) and
      popoverStatus.placement != overlayFailed:
    showPopover = false
  if showPopover:
    let closeButton = Button(widgetId("ext/popover/close"), ui, "Close popover"):
      event Pressed: popoverDone = true
    ui.popover(widgetId("ext/popover"), widgetId("ext/open-popover"), closeButton,
      title = "External popover", presentation = externalOverlay())
    if popoverDone: showPopover = false

  var monitorLabels: seq[string]
  for entry in monitors: monitorLabels.add entry.id
  let monitorPicker = if monitors.len > 0:
                        ComboBox(widgetId("ext/monitor"), ui, "ext/monitor",
                          monitorLabels, monitorIndex, width = 220)
                      else: ui.hint("No monitors reported.")
  let xField = IntNumberField(ui, "ext/x", posX, minimum = 0,
    maximum = max(0, monitor.width - 1))
  let yField = IntNumberField(ui, "ext/y", posY, minimum = 0,
    maximum = max(0, monitor.height - 1))

  var lines = @[
    Label(ui, "External dialogs and popovers", size = 24, height = 36),
    ui.hint("Dialogs open in the ellipse-overlay helper process. " &
      "Offsets below are measured from the selected monitor's top-left."),
    row([dialogButton, alertButton, popoverButton], gap = 8'px),
    Labeled(ui, "Monitor", monitorPicker),
    row([Labeled(ui, "X", xField), Labeled(ui, "Y", yField)], gap = 8'px),
    ui.hint(&"Monitor: {monitor.id} at ({monitor.x}, {monitor.y}), " &
      &"{monitor.width}x{monitor.height} at scale {monitor.scale}, " &
      (if monitor.units == overlayLogicalCoordinates: "logical coordinates"
       else: "physical pixels"))]
  for entry in monitors:
    lines.add ui.hint(&"{entry.id}: origin ({entry.x}, {entry.y}), " &
      &"{entry.width}x{entry.height}, scale {entry.scale}")
  if placementText(dialogStatus[]).len > 0:
    lines.add ui.hint("Dialog: " & placementText(dialogStatus[]))
  if placementText(alertStatus[]).len > 0:
    lines.add ui.hint("Alert: " & placementText(alertStatus[]))
  if placementText(popoverStatus).len > 0:
    lines.add ui.hint("Popover: " & placementText(popoverStatus))
  if answer.len > 0:
    lines.add Label(ui, answer, height = 24)
  lines.add ui.hint("Escape, the window close button, or a click in this " &
    "window counts as a backdrop click for the dialog. " &
    "The gallery's Dialogs page has the same demo built in.")

  ui.gui.build:
    column(lines, gap = 8'px, padding = 24'px)

plugin ExternalDialog:
  proc load(app: Application) =
    ## Runs on the video thread after the window exists: the one place
    ## overlayMonitors() may be called to fill a picker up front. (The
    ## overlay renderer also enumerates lazily when a window opens.)
    monitors = overlayMonitors()
    if getEnv("ELLIPSE_EXAMPLE_OPEN_DIALOG") == "1":
      showDialog = true

  proc draw(ui: var WidgetUi, root: var WidgetNode) =
    root = ui.gui.build:
      ExternalDialogBody(ui)

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "ellipse-external-dialog",
    title: "External Dialog Example", size: vec2(760, 560)))
