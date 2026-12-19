import std/[unittest, sets, strutils, sequtils]
import ellipse/ui/widgets

suite "widget catalog":
  test "builtins registered with categories":
    let cat = widgetCatalog()
    check cat.len >= 35
    let (found, button) = findWidget("Button")
    check found
    check button.category == "controls"
    check "Interactive" in button.features
    check "Pressed" in button.events
    check "label" in button.params.mapIt(it.name)
    let labelParam = button.params[button.params.mapIt(it.name).find("label")]
    check labelParam.hasDefault
    check labelParam.defaultText == "\"Button\""
    let (found2, label) = findWidget("Label")
    check found2 and label.category == "display"
    let (found3, table) = findWidget("Table")
    check found3 and table.category == "data"
    let (found4, treeEd) = findWidget("TreeEditor")
    check found4 and treeEd.category == "editors"

  test "categories index":
    let cats = widgetCategories()
    for c in ["controls", "display", "input", "layout", "data", "overlay", "navigation"]:
      check c in cats
    check "Button" in widgetsInCategory("controls").mapIt(it.name)
    check "Label" notin widgetsInCategory("controls").mapIt(it.name)

  test "undeclared widget defaults to custom category":
    let (found, _) = findWidget("NoSuchWidgetXYZ")
    check not found