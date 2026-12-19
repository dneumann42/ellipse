## Read the native Wayland view's content geometry through Sway's IPC.
## Generic XDG shell deliberately exposes no desktop-relative window origin.
import std/[json, net, os]
import sdl3

type SwayGeometry* = object
  monitor*: string
  x*, y*, width*, height*: int32
  frameX*, frameY*: int32 ## frame (rect) origin; x/y are content origin

proc swayGeometryOf*(tree: JsonNode; pid: int; title: string): SwayGeometry =
  var matches: seq[SwayGeometry]
  proc visit(node: JsonNode; output: string) =
    let monitor = if node{"type"}.getStr == "output": node{"name"}.getStr else: output
    if node{"pid"}.getInt == pid and node{"name"}.getStr == title and
        node{"shell"}.getStr == "xdg_shell" and node{"visible"}.getBool:
      let frame = node{"rect"}
      let content = node{"window_rect"}
      let w = content{"width"}.getInt
      let h = content{"height"}.getInt
      if monitor.len > 0 and w > 0 and h > 0:
        matches.add SwayGeometry(monitor: monitor,
          x: int32(frame{"x"}.getInt + content{"x"}.getInt),
          y: int32(frame{"y"}.getInt + content{"y"}.getInt),
          width: int32(w), height: int32(h),
          frameX: int32(frame{"x"}.getInt), frameY: int32(frame{"y"}.getInt))
    for group in ["nodes", "floating_nodes"]:
      let children = node{group}
      if children != nil and children.kind == JArray:
        for child in children: visit(child, monitor)
  visit(tree, "")
  if matches.len == 1: return matches[0]

proc ipcRequest(kind: uint32; payload: string; maxPayload: int): tuple[ok: bool, kind: uint32, payload: string] =
  let path = getEnv("SWAYSOCK")
  if path.len == 0: return
  try:
    let socket = newSocket(AF_UNIX, SOCK_STREAM, IPPROTO_IP)
    defer: socket.close()
    socket.connectUnix(path)
    var header = newString(14)
    for i, letter in "i3-ipc": header[i] = letter
    var requestKind = kind
    copyMem(addr header[10], addr requestKind, sizeof(requestKind))
    var payloadSize = uint32(payload.len)
    copyMem(addr header[6], addr payloadSize, sizeof(payloadSize))
    socket.send(header)
    if payload.len > 0: socket.send(payload)
    let reply = socket.recv(14, 50)
    if reply.len != 14 or reply[0 .. 5] != "i3-ipc": return
    var size: uint32
    copyMem(addr size, unsafeAddr reply[6], sizeof(size))
    copyMem(addr result.kind, unsafeAddr reply[10], sizeof(result.kind))
    if result.kind != kind or size == 0 or int(size) > maxPayload: return
    result.payload = socket.recv(int(size), 50)
    result.ok = result.payload.len == int(size)
  except CatchableError:
    discard

proc swayTreeJson*(): JsonNode =
  ## the whole Sway tree (one IPC round-trip; cache per frame)
  let reply = ipcRequest(4'u32, "", 8 * 1024 * 1024)
  if reply.ok:
    try:
      return parseJson(reply.payload)
    except CatchableError:
      discard

proc swayWindowGeometry*(window: Window): SwayGeometry =
  if window == nil or $getCurrentVideoDriver() != "wayland": return
  let reply = ipcRequest(4'u32, "", 8 * 1024 * 1024)
  if reply.ok:
    try:
      return swayGeometryOf(parseJson(reply.payload), getCurrentProcessId(),
        $getWindowTitle(window))
    except CatchableError:
      discard

var swayCompositorCache = -1

proc swayCompositorAvailable*(): bool =
  ## True when SWAYSOCK answers GET_VERSION as Sway. Cached: compositor
  ## identity does not change during a session. Other wlroots compositors
  ## speak the same IPC but report a different variant.
  if swayCompositorCache >= 0: return swayCompositorCache == 1
  let reply = ipcRequest(7'u32, "", 65536)
  if reply.ok:
    try:
      result = parseJson(reply.payload){"variant"}.getStr == "sway"
    except CatchableError:
      result = false
  swayCompositorCache = if result: 1 else: 0

proc swayMoveToScratchpad*(pid: int): bool =
  ## Send the window owned by pid to Sway's scratchpad workspace
  ## (the minimize gesture on Sway: hidden until `scratchpad show`).
  let reply = ipcRequest(0'u32, "[pid=" & $pid & "] move scratchpad", 65536)
  if not reply.ok: return false
  try:
    let answer = parseJson(reply.payload)
    if answer.kind == JArray and answer.len > 0:
      return answer[0]{"success"}.getBool
  except CatchableError:
    discard

proc swayMoveWindow*(pid: int; x, y: int32): bool =
  ## Move the window owned by pid to an absolute desktop position. The
  ## position is the window frame's; callers needing a content origin
  ## correct by the measured offset (see swayWindowGeometry).
  let reply = ipcRequest(0'u32, "[pid=" & $pid & "] move absolute position " &
    $x & " " & $y, 65536)
  if not reply.ok: return false
  try:
    let answer = parseJson(reply.payload)
    if answer.kind == JArray and answer.len > 0:
      return answer[0]{"success"}.getBool
  except CatchableError:
    discard
