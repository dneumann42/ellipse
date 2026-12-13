import std/macros
import ./context

macro Section*(args: varargs[untyped]): untyped =
  ## A titled panel: a heading strip over a padded body column, the
  ## whole section filled with opaque panel colour. Call it with a
  ## trailing block of child expressions, one per line, or with a
  ## pre-built seq of children as the third argument:
  ##
  ##   Section(ui, "Properties"):
  ##     inspector
  ##
  ##   Section(ui, "Activity", lines)
  ##
  ## This is a macro, not a widget, on purpose. The panel fill extends
  ## over the body, so it must replay UNDER the body's content — but
  ## container-widget children are built (and their regions entered
  ## in the caller's segment) before the container's own body runs,
  ## so a fill painted there replays after them and covers them with
  ## panel colour. Inlined here, the fill is inserted at the start
  ## of the caller's segment (paintAt below) once the body height is
  ## measured; its rect is exactly this section's area, disjoint
  ## from sibling sections, so painting it first cannot cover
  ## anything that should stay visible.
  if args.len < 2:
    error("Section needs a ui and a title: `Section(ui, \"Title\")`", args)
  let uiArg = args[0]
  let titleArg = args[1]
  var blockChildren: seq[NimNode] = @[]
  var seqArg: NimNode = nil
  if args.len > 3:
    error("Section takes a ui, a title, and children or a trailing block",
      args[3])
  if args.len == 3:
    if args[2].kind == nnkStmtList:
      for stmt in args[2]:
        case stmt.kind
        of nnkCommentStmt:
          discard
        of nnkLetSection, nnkVarSection, nnkConstSection, nnkForStmt,
           nnkWhileStmt, nnkIfStmt, nnkWhenStmt, nnkDiscardStmt:
          error("Section block holds one child expression per line; " &
            "build a seq above the call and pass it as the third " &
            "argument for dynamic children", stmt)
        else:
          blockChildren.add stmt
    else:
      seqArg = args[2]
  let childrenVar = genSym(nskVar, "sectionChildren")
  let titleVar = genSym(nskLet, "sectionTitle")
  let headingIdVar = genSym(nskLet, "sectionHeadingId")
  let headingVar = genSym(nskLet, "sectionHeading")
  let bodyVar = genSym(nskLet, "sectionBody")
  let bodyHeightVar = genSym(nskLet, "sectionBodyHeight")
  result = newStmtList()
  var build = newStmtList()
  build.add quote do:
    let `titleVar` = `titleArg`
    let `headingIdVar` = `uiArg`.gui.freshId("section/" & `titleVar`)
    let `headingVar` = box(WidgetId(), height = 30'px, id = `headingIdVar`)
    var `childrenVar`: seq[WidgetNode] = @[]
  if seqArg != nil:
    let childVar = genSym(nskForVar, "sectionChild")
    build.add quote do:
      for `childVar` in `seqArg`:
        `childrenVar`.add `childVar`
  else:
    for child in blockChildren:
      build.add quote do:
        `childrenVar`.add `child`
  build.add quote do:
    let `bodyVar` = column(`childrenVar`, gap = 6'px,
      padding = Insets(left: 8'px, right: 8'px, bottom: 8'px))
    let `bodyHeightVar` = contentSize(`bodyVar`, `uiArg`.viewport(),
      `uiArg`.gui.runtime.layout.fontSize).height
    `uiArg`.gui.paintAt(0, `headingIdVar`,
      fill(`uiArg`.theme.panel, 6'f32,
        DrawArea(offsetHeight: `bodyHeightVar` + 6'f32)))
    `uiArg`.gui.paint(`headingIdVar`,
      `uiArg`.textPaint(`titleVar`, 16'f32, `uiArg`.theme.text))
    column([`headingVar`, `bodyVar`], gap = 6'px)
  result.add newTree(nnkBlockStmt, newEmptyNode(), build)
