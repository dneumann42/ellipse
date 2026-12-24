
import plugnim

export plugnim

defineOrder(EllipseLoadInit, hook: "load", value: -200, reservedLow: true)
defineOrder(EllipseGuiLoad, hook: "load", after: EllipseLoadInit, reservedLow: true)
defineOrder(EllipseEcsRestore, hook: "load", value: 200, reservedHigh: true)
defineOrder(EllipseGuiUpdate, hook: "update", value: -100, reservedLow: true)
defineOrder(EllipseGuiDraw, hook: "draw", value: 100, reservedLow: true)
defineOrder(EllipseGuiUnload, hook: "unload", value: 100, reservedLow: true)
defineOrder(EllipseBuildUi, hook: "buildUi", value: 100, reservedLow: true)
