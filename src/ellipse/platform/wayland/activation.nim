## xdg-activation-v1 client: ask the compositor to activate (raise)
## one of our surfaces with a token minted from the last seat serial.
## Binds its own wl_seat/wl_keyboard pair purely to track serials --
## SDL seat objects are not ours to listen on. Serials arrive on
## keyboard enter/key events dispatched by whoever roundtrips this
## display; our extra keyboard object gets its own enter/key copies
## on the same dispatch.

import ../../wayland/protocol/xdgActivation

type
  ActivationClient* = ref object
    display: ptr WlDisplay
    registry: ptr WlProxy
    activation: ptr WlProxy
    seat: ptr WlProxy
    keyboard: ptr WlProxy
    lastSerial: uint32
    tokenText: string
    seatListener: WlSeatListener
    keyboardListener: WlKeyboardListener
    tokenListener: XdgActivationTokenV1Listener

proc onTokenDone(data: pointer; proxy: ptr WlProxy; token: cstring) {.cdecl.} =
  let c = cast[ActivationClient](data)
  if c != nil and token != nil: c.tokenText = $token

proc onSeatCaps(data: pointer; seat: ptr WlProxy; caps: uint32) {.cdecl.} =
  let c = cast[ActivationClient](data)
  if c == nil or (caps and 1'u32) == 0 or c.keyboard != nil: return
  ensureCoreTables()
  c.keyboard = marshalConstructor(seat, 0, addr wlKeyboardInterface, [argNewId()])
  if c.keyboard != nil:
    discard addListener(c.keyboard, addr c.keyboardListener, data)

proc onSeatName(data: pointer; seat: ptr WlProxy; name: cstring) {.cdecl.} =
  discard

proc onKbEnter(data: pointer; keyboard: ptr WlProxy; serial: uint32;
               surface: ptr WlProxy; keys: ptr WlArray) {.cdecl.} =
  let c = cast[ActivationClient](data)
  if c != nil: c.lastSerial = serial

proc onKbKey(data: pointer; keyboard: ptr WlProxy; serial, time, key,
             state: uint32) {.cdecl.} =
  let c = cast[ActivationClient](data)
  if c != nil: c.lastSerial = serial

type Stage = object
  activation: ptr WlProxy
  seat: ptr WlProxy

proc onGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
              iface: cstring; version: uint32) {.cdecl.} =
  let s = cast[ptr Stage](data)
  if iface == nil or s == nil: return
  if $iface == "xdg_activation_v1" and s.activation == nil:
    s.activation = bindGlobal(registry, name, addr xdgActivationV1Interface,
                            min(version, 1'u32))
  elif $iface == "wl_seat" and s.seat == nil:
    s.seat = bindGlobal(registry, name, addr wlSeatInterface,
                        min(version, 5'u32))

proc onGlobalRemove(data: pointer; registry: ptr WlProxy;
                    name: uint32) {.cdecl.} =
  discard

proc newActivationClient*(display: ptr WlDisplay): ActivationClient =
  if display == nil: return nil
  ensureCoreTables()
  xdgActivation.ensureTables()
  result = ActivationClient(display: display)
  let c = result
  c.seatListener = WlSeatListener(capabilities: onSeatCaps, name: onSeatName)
  c.keyboardListener = WlKeyboardListener(enter: onKbEnter, key: onKbKey)
  c.tokenListener = XdgActivationTokenV1Listener(done: onTokenDone)
  var st: Stage
  var listener = WlRegistryListener(global: onGlobal, globalRemove: onGlobalRemove)
  c.registry = displayRegistry(display)
  if c.registry == nil: return nil
  if not addListener(c.registry, addr listener, addr st):
    destroyProxy(c.registry)
    return nil
  discard displayRoundtrip(display)
  discard displayRoundtrip(display)
  c.activation = st.activation
  c.seat = st.seat
  if c.activation == nil: return nil
  if c.seat != nil:
    discard addListener(c.seat, addr c.seatListener, cast[pointer](c))
    discard displayRoundtrip(display)

proc requestToken*(c: ActivationClient; appId: string;
                   surface: ptr WlProxy = nil): string =
  ## Mint a token (roundtrips this display so the done event lands).
  ## Empty when there is no activation global or no token arrives.
  if c == nil or c.activation == nil: return ""
  c.tokenText = ""
  let token = xdgActivationV1GetActivationToken(c.activation)
  if token == nil: return ""
  discard addListener(token, addr c.tokenListener, cast[pointer](c))
  if c.lastSerial != 0 and c.seat != nil:
    xdgActivationTokenV1SetSerial(token, c.lastSerial, c.seat)
  if appId.len > 0:
    xdgActivationTokenV1SetAppId(token, appId.cstring)
  if surface != nil:
    xdgActivationTokenV1SetSurface(token, surface)
  xdgActivationTokenV1Commit(token)
  discard displayRoundtrip(c.display)
  xdgActivationTokenV1Destroy(token)
  destroyProxy(token)
  result = c.tokenText

proc activate*(c: ActivationClient; surface: ptr WlProxy; token: string) =
  if c == nil or c.activation == nil or surface == nil or token.len == 0: return
  xdgActivationV1Activate(c.activation, token.cstring, surface)
  discard flushDisplay(c.display)

proc close*(c: ActivationClient) =
  if c == nil: return
  if c.keyboard != nil:
    marshal(c.keyboard, 0, [])
    destroyProxy(c.keyboard)
    c.keyboard = nil
  if c.seat != nil:
    destroyProxy(c.seat)
    c.seat = nil
  if c.activation != nil:
    xdgActivationV1Destroy(c.activation)
    destroyProxy(c.activation)
    c.activation = nil
  if c.registry != nil:
    destroyProxy(c.registry)
    c.registry = nil
