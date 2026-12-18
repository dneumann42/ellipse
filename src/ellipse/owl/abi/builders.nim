import std/[tables]
import chroma
import ./state
import ../../ui/widgets

proc ellipse_string_list_new*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    inc s.nextStringList
    s.stringLists[s.nextStringList] = @[]
    result = cast[pointer](s.nextStringList)

proc ellipse_string_list_add*(app: pointer; b: pointer; text: cstring) {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let id = cast[int](b)
    if id in s.stringLists:
      s.stringLists[id].add(cs(text))

proc ellipse_string_list_count*(app: pointer; b: pointer): int64 {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let id = cast[int](b)
    if id in s.stringLists:
      result = int64(s.stringLists[id].len)

proc ellipse_string_list_get*(app: pointer; b: pointer; index: int64): cstring {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let id = cast[int](b)
    if id in s.stringLists and index >= 0 and index < s.stringLists[id].len:
      result = retText(s.stringLists[id][int(index)])
    else:
      result = retText("")

proc ellipse_string_list_free*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).stringLists.del(cast[int](b))

proc listOf*(h: OwlHost; b: pointer): seq[string] =
  if b.isNil: return @[]
  stateOf(h).stringLists.getOrDefault(cast[int](b), @[])

proc ellipse_color_list_new*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    inc s.nextColorList
    s.colorLists[s.nextColorList] = @[]
    result = cast[pointer](s.nextColorList)

proc ellipse_color_list_add*(app: pointer; b: pointer; packed: uint32) {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let id = cast[int](b)
    if id in s.colorLists:
      s.colorLists[id].add(packedColor(packed))

proc ellipse_color_list_free*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).colorLists.del(cast[int](b))

proc colorsOf*(h: OwlHost; b: pointer): seq[Color] =
  if b.isNil: return @[]
  stateOf(h).colorLists.getOrDefault(cast[int](b), @[])

proc ellipse_points_new*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    inc s.nextPoints
    s.points[s.nextPoints] = @[]
    result = cast[pointer](s.nextPoints)

proc ellipse_points_add*(app: pointer; b: pointer; x: cfloat; y: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let id = cast[int](b)
    if id in s.points:
      s.points[id].add(vec2(float32(x), float32(y)))

proc ellipse_points_free*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).points.del(cast[int](b))

proc pointsOf*(h: OwlHost; b: pointer): seq[Vec2] =
  if b.isNil: return @[]
  stateOf(h).points.getOrDefault(cast[int](b), @[])

proc ellipse_menu_builder_new*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    inc s.nextMenu
    s.menus[s.nextMenu] = MenuBuilder()
    result = cast[pointer](s.nextMenu)

proc menuBuilderOf*(h: OwlHost; b: pointer): MenuBuilder =
  if b.isNil: return MenuBuilder()
  stateOf(h).menus.getOrDefault(cast[int](b), MenuBuilder())

proc menuAppend(h: OwlHost; b: pointer; item: MenuItem) =
  let mb = h.menuBuilderOf(b)
  if mb.stack.len > 0:
    mb.stack[^1].add(item)
  else:
    mb.items.add(item)

proc ellipse_menu_add*(app: pointer; b: pointer; label: cstring;
                       shortcut: cstring; enabled: cint) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.menuAppend(b, MenuItem(label: cs(label), shortcut: cs(shortcut),
      enabled: enabled != 0))

proc ellipse_menu_add_separator*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).menuAppend(b, menuSeparator())

proc ellipse_menu_submenu_begin*(app: pointer; b: pointer; label: cstring;
                                 shortcut: cstring; enabled: cint) {.exportc, dynlib.} =
  guarded(app):
    let mb = hostOf(app).menuBuilderOf(b)
    mb.headers.add (cs(label), cs(shortcut), enabled != 0)
    mb.stack.add @[]

proc ellipse_menu_submenu_end*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let mb = h.menuBuilderOf(b)
    if mb.stack.len == 0 or mb.headers.len == 0:
      raise newException(ValueError, "ellipse: submenu_end without begin")
    let children = mb.stack[^1]
    let head = mb.headers[^1]
    mb.stack.setLen(mb.stack.len - 1)
    mb.headers.setLen(mb.headers.len - 1)
    h.menuAppend(b, MenuItem(label: head.label, shortcut: head.shortcut,
      enabled: head.enabled, children: children))

proc ellipse_menu_builder_free*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).menus.del(cast[int](b))

proc ellipse_tree_builder_new*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    inc s.nextTreeBuilder
    s.treeBuilders[s.nextTreeBuilder] = TreeBuilder()
    result = cast[pointer](s.nextTreeBuilder)

proc ellipse_tree_add*(app: pointer; b: pointer; id: cstring; label: cstring;
                       tip: cstring; depth: int64) {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    let bid = cast[int](b)
    if bid in s.treeBuilders:
      s.treeBuilders[bid].rows.add (cs(id), cs(label), cs(tip), int(depth))

proc ellipse_tree_builder_free*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).treeBuilders.del(cast[int](b))

proc treeItemsOf*(h: OwlHost; b: pointer): seq[TreeNode] =
  if b.isNil: return @[]
  let tb = stateOf(h).treeBuilders.getOrDefault(cast[int](b), TreeBuilder())
  proc build(rows: seq[tuple[id, label, tip: string; depth: int]];
             idx: var int; depth: int): seq[TreeNode] =
    while idx < rows.len:
      if rows[idx].depth < depth: break
      if rows[idx].depth > depth:
        inc idx
        continue
      let r = rows[idx]
      inc idx
      let children = build(rows, idx, depth + 1)
      result.add TreeNode(label: r.label, id: r.id, tip: r.tip,
                          children: children)
  var idx = 0
  result = build(tb.rows, idx, 0)

proc ellipse_table_builder_new*(app: pointer): pointer {.exportc, dynlib.} =
  guarded(app):
    let s = stateOf(hostOf(app))
    inc s.nextTableBuilder
    s.tableBuilders[s.nextTableBuilder] = TableBuilder()
    result = cast[pointer](s.nextTableBuilder)

proc tableBuilderOf*(h: OwlHost; b: pointer): TableBuilder =
  if b.isNil: return TableBuilder()
  stateOf(h).tableBuilders.getOrDefault(cast[int](b), TableBuilder())

proc ellipse_table_add_column*(app: pointer; b: pointer; title: cstring;
                               width: cfloat; sortable: cint) {.exportc, dynlib.} =
  guarded(app):
    hostOf(app).tableBuilderOf(b).cols.add TableColumn(title: cs(title),
      width: float32(width), sortable: sortable != 0)

proc ellipse_table_begin_row*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    let tb = hostOf(app).tableBuilderOf(b)
    tb.cur = @[]
    tb.inRow = true

proc ellipse_table_set_cell*(app: pointer; b: pointer; col: int64;
                             text: cstring) {.exportc, dynlib.} =
  guarded(app):
    let tb = hostOf(app).tableBuilderOf(b)
    while tb.cur.len <= int(col):
      tb.cur.add ""
    tb.cur[int(col)] = cs(text)

proc ellipse_table_end_row*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    let tb = hostOf(app).tableBuilderOf(b)
    tb.rows.add tb.cur
    tb.cur = @[]
    tb.inRow = false

proc ellipse_table_builder_free*(app: pointer; b: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).tableBuilders.del(cast[int](b))
