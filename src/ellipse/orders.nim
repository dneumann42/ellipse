
import plugnim

export plugnim

defineOrder(ellipseLoadInit, hook: "load", value: -200, reservedLow: true)
defineOrder(ellipseGuiLoad, hook: "load", after: ellipseLoadInit, reservedLow: true)
defineOrder(ellipseEcsRestore, hook: "load", value: 200, reservedHigh: true)
defineOrder(ellipseGuiUpdate, hook: "update", value: -100, reservedLow: true)
defineOrder(ellipseGuiDraw, hook: "draw", value: 100, reservedLow: true)
defineOrder(ellipseGuiUnload, hook: "unload", value: 100, reservedLow: true)
defineOrder(ellipseBuildUi, hook: "buildUi", value: 100, reservedLow: true)
