import std/[options, unittest]
import ellipse/wayland/protocol/[xdgShell, xdgDialog, xdgActivation,
                                fractionalScale, viewporter, xdgOutput,
                                xdgForeign]
import ellipse/platform/wayland/protocols
import ellipse/overlays/waylandShm

suite "wayland protocol tables":
  test "generated tables init with names and methods":
    xdgShell.ensureTables()
    check xdgShell.xdgWmBaseInterface.name == "xdg_wm_base"
    check xdgShell.xdgWmBaseInterface.methodCount == 4
    xdgDialog.ensureTables()
    check xdgDialog.xdgWmDialogV1Interface.name == "xdg_wm_dialog_v1"
    check xdgDialog.xdgDialogV1Interface.methodCount == 3
    xdgActivation.ensureTables()
    check xdgActivation.xdgActivationV1Interface.name == "xdg_activation_v1"
    check xdgActivation.xdgActivationV1Interface.methodCount == 3
    fractionalScale.ensureTables()
    check fractionalScale.wpFractionalScaleManagerV1Interface.name ==
      "wp_fractional_scale_manager_v1"
    viewporter.ensureTables()
    check viewporter.wpViewporterInterface.name == "wp_viewporter"
    check viewporter.wpViewportInterface.eventCount == 0
    xdgOutput.ensureTables()
    check xdgOutput.zxdgOutputManagerV1Interface.name ==
      "zxdg_output_manager_v1"
    check xdgOutput.zxdgOutputV1Interface.eventCount == 5
    xdgForeign.ensureTables()
    check xdgForeign.zxdgExporterV2Interface.name == "zxdg_exporter_v2"
    check xdgForeign.zxdgImporterV2Interface.name == "zxdg_importer_v2"

  test "helpers refuse nil display/surface without crashing":
    check attachDialogParent(nil, nil, nil, "", true) == false
    check newActivationClient(nil) == nil
    check newSurfaceScale(nil, nil) == nil
    check newForeignExport(nil, nil) == nil
    check preferredScale(nil) == 1'f32
    check handle(nil) == ""
    check presentArgb(nil, nil, [], 0, 0) == false
