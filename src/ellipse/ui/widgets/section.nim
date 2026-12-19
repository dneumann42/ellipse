import std/macros
import ./context

macro Section*(args: varargs[untyped]): untyped =
  ## macro, not a widget, so the fill can replay under the children:
  ## container children are built before the container body runs, and
  ## a fill painted there would cover them. block form, or pass a seq.
  if args.len < 1:
    error("Section needs a title: `Section(\"Title\")`", args)
  let uiArg = newCall(newIdentNode("currentUi"))
  let titleArg = args[0]
  var blockChildren: seq[NimNode] = @[]
  var seqArg: NimNode = nil
  if args.len > 2:
    error("Section takes a title, and children or a trailing block",
      args[2])
  if args.len == 2:
    if args[1].kind == nnkStmtList:
      for stmt in args[1]:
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
      seqArg = args[1]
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
