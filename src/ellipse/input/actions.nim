## Application-level action input: the client defines an enum of
## actions, registers bindings for them (keyboard keys, mouse
## buttons, gamepad buttons and axes), and queries live state
## (``PlayerJump.pressed``, ``PlayerJump.down``) from any system.
##
##   type PlayerAction* = enum
##     PlayerJump, PlayerAttack, PlayerHeavyAttack, PlayerMoveLeft
##   defineActions(PlayerAction)
##   bindAction(PlayerJump, Z, Space, PadSouth)
##   bindAction(PlayerMoveLeft, A, PadDpadLeft, (PadAxisLeftX, -1))
##
## bindAction is a varargs macro: each argument binds by its own
## type (Key, MouseButton, PadButton, or an axis tuple), replacing
## the action's previous bindings. A single bracketed key list
## (bindAction(PlayerJump, [Z, Space])) also works.
##
## Events are applied immediately in the SDL event handler
## (sdlWidgetInput.applySdlEvent, called per-event by the guiPlugin
## drain before update hooks run): a key/mouse/gamepad event updates
## every bound action's down/pressed/released state in that same
## frame. This is deliberately separate from the UI WidgetInput
## path, whose routed KeyEvents carry a frame offset and are lossy
## for plain keys.
##
## Action down is the OR of its bound sources' states (tracked per
## source and, for gamepads, per device), so releasing one of two
## held sources does not drop the action. Axis bindings are digital:
## an axis source is active past ActionAxisThreshold in its bound
## direction.
##
## Queries are pure (non-consuming): pressed/released stay pending
## until consumeActionEdges is called for the type (frame glue does
## this after systems ran on a stepped frame) or until they expire
## ActionEdgeTtlFrames app frames after the edge frame
## (beginActionFrame advances the counter once per drained frame).
## Unconsumed edges therefore survive frames in which no fixed step
## ran, but never fire arbitrarily late. Systems that run several
## fixed steps per frame capture pressed edges once at entry and
## clear their local copies after step 0.

import std/[macros, tables]
import sdl3
import ./keyboard
export keyboard

type
  MouseButton* = enum
    MouseLeft, MouseMiddle, MouseRight, MouseX1, MouseX2

  PadButton* = enum
    PadSouth, PadEast, PadWest, PadNorth, PadBack, PadGuide, PadStart,
    PadLeftStick, PadRightStick, PadLeftShoulder, PadRightShoulder,
    PadDpadUp, PadDpadDown, PadDpadLeft, PadDpadRight,
    PadMisc1, PadRightPaddle1, PadLeftPaddle1, PadRightPaddle2,
    PadLeftPaddle2, PadTouchpad, PadMisc2, PadMisc3, PadMisc4,
    PadMisc5, PadMisc6

  PadAxis* = enum
    PadAxisLeftX, PadAxisLeftY, PadAxisRightX, PadAxisRightY,
    PadAxisLeftTrigger, PadAxisRightTrigger

  InputSource* = tuple[kind: int, code: int, dir: int]
    ## kind: 0 = keyboard Key (ord), 1 = MouseButton (ord),
    ## 2 = PadButton (ord), 3 = PadAxis (ord, dir +-1).

  ActionBinding* = tuple[action: int, sources: seq[InputSource]]

  ActionKey* = tuple[typeName: string, ord: int]

  ActionState = object
    down, pressed, released: bool
    pressedFrame, releasedFrame: int

  SourceKey = tuple[action: ActionKey, source: InputSource, device: int]

const
  ActionEdgeTtlFrames* = 30
  ActionAxisThreshold* = 0.5'f32

proc srcKey(k: Key): InputSource = (0, ord(k), 0)
proc srcMouse(b: MouseButton): InputSource = (1, ord(b), 0)
proc srcPad(b: PadButton): InputSource = (2, ord(b), 0)
proc srcAxis(a: PadAxis, dir: int): InputSource =
  (3, ord(a), if dir >= 0: 1 else: -1)

var
  actionStates {.threadvar.}: Table[ActionKey, ActionState]
  actionBindings {.threadvar.}: Table[ActionKey, seq[InputSource]]
  actionKeys {.threadvar.}: seq[ActionKey]
  sourceDown {.threadvar.}: Table[SourceKey, bool]
  padDevices {.threadvar.}: Table[int, Gamepad]
  actionFrame {.threadvar.}: int

proc ensureAction(key: ActionKey) =
  if key notin actionBindings:
    actionBindings[key] = @[]
    actionKeys.add key
  if key notin actionStates:
    actionStates[key] = ActionState()

proc registerAction*(typeName: string, ord: int,
                     sources: openArray[InputSource]) =
  ## Replace the sources bound to one action.
  let key = (typeName, ord)
  ensureAction(key)
  actionBindings[key] = @sources

proc registerAction*(typeName: string, ord: int, keys: openArray[Key]) =
  var sources: seq[InputSource]
  for k in keys:
    sources.add srcKey(k)
  registerAction(typeName, ord, sources)

proc addActionSource*(typeName: string, ord: int, src: InputSource) =
  let k = (typeName, ord)
  ensureAction(k)
  if src notin actionBindings[k]:
    actionBindings[k].add src

proc addActionInput*(typeName: string, ord: int, k: Key) =
  addActionSource(typeName, ord, srcKey(k))

proc addActionInput*(typeName: string, ord: int, b: MouseButton) =
  addActionSource(typeName, ord, srcMouse(b))

proc addActionInput*(typeName: string, ord: int, b: PadButton) =
  addActionSource(typeName, ord, srcPad(b))

proc addActionInput*(typeName: string, ord: int,
                     ab: tuple[axis: PadAxis, dir: int]) =
  addActionSource(typeName, ord, srcAxis(ab.axis, ab.dir))

proc clearActionBinding*(typeName: string, ord: int) =
  let k = (typeName, ord)
  ensureAction(k)
  actionBindings[k].setLen(0)

macro bindAction*(a: untyped, inputs: varargs[untyped]): untyped =
  ## bindAction(PlayerJump, Z, Space, PadSouth, (PadAxisLeftY, 1))
  ## Replaces the action's bindings with the listed inputs, each by
  ## its own type. bindAction(PlayerJump, [Z, Space]) binds a key
  ## list. The action's enum type name is taken from typeof(a), so
  ## this works for any enum passed to defineActions.
  if inputs.len == 0:
    error("bindAction needs at least one input", a)
  let tn = quote do: $typeof(`a`)
  if inputs.len == 1 and inputs[0].kind == nnkBracket:
    result = quote do:
      registerAction(`tn`, ord(`a`), `inputs[0]`)
  else:
    result = newStmtList()
    result.add quote do:
      clearActionBinding(`tn`, ord(`a`))
    for inp in inputs:
      result.add quote do:
        addActionInput(`tn`, ord(`a`), `inp`)

proc beginActionFrame*() =
  ## Advance the app-frame counter. Called once per drained frame
  ## (next to clearGuiEdges in guiPlugin).
  inc actionFrame

proc refreshAction(k: ActionKey) =
  var st = actionStates[k]
  let wasDown = st.down
  var nowDown = false
  for sk, down in sourceDown:
    if down and sk.action == k:
      nowDown = true
      break
  st.down = nowDown
  if nowDown and not wasDown:
    st.pressed = true
    st.pressedFrame = actionFrame
  if wasDown and not nowDown:
    st.released = true
    st.releasedFrame = actionFrame
  actionStates[k] = st

proc setSourceDown(k: ActionKey, src: InputSource, device: int, down: bool) =
  let sk = (k, src, device)
  if sourceDown.getOrDefault(sk) == down:
    return
  sourceDown[sk] = down
  refreshAction(k)

proc handleActionKey*(key: Key, isDown: bool, repeat = false) =
  ## Apply one key transition to every bound action. Called from the
  ## SDL event handler the moment the event is translated.
  let src = srcKey(key)
  for k in actionKeys:
    if src in actionBindings[k]:
      setSourceDown(k, src, 0, isDown)

proc mouseButtonOfSdl*(button: uint8): tuple[button: MouseButton, found: bool] =
  case button
  of 1: (MouseLeft, true)
  of 2: (MouseMiddle, true)
  of 3: (MouseRight, true)
  of 4: (MouseX1, true)
  of 5: (MouseX2, true)
  else: (MouseLeft, false)

proc handleActionMouse*(button: MouseButton, isDown: bool) =
  let src = srcMouse(button)
  for k in actionKeys:
    if src in actionBindings[k]:
      setSourceDown(k, src, 0, isDown)

proc handleActionMouseSdl*(button: uint8, isDown: bool) =
  let (mb, found) = mouseButtonOfSdl(button)
  if found:
    handleActionMouse(mb, isDown)

proc handleActionPadButton*(button: PadButton, isDown: bool, device: int) =
  let src = srcPad(button)
  for k in actionKeys:
    if src in actionBindings[k]:
      setSourceDown(k, src, device, isDown)

proc handleActionPadButtonSdl*(button: uint8, isDown: bool, device: int) =
  if button.uint8 <= ord(PadMisc6).uint8:
    handleActionPadButton(PadButton(button.int), isDown, device)

proc handleActionPadAxis*(axis: PadAxis, value: int16, device: int) =
  let norm = clamp(value.float32 / 32767'f32, -1'f32, 1'f32)
  for k in actionKeys:
    for src in actionBindings[k]:
      if src.kind == 3 and src.code == ord(axis):
        let active = if src.dir >= 0: norm > ActionAxisThreshold
                     else: norm < -ActionAxisThreshold
        setSourceDown(k, src, device, active)

proc handleActionPadAxisSdl*(axis: uint8, value: int16, device: int) =
  if axis <= ord(PadAxisRightTrigger).uint8:
    handleActionPadAxis(PadAxis(axis.int), value, device)

proc handlePadAdded*(device: int) =
  if device notin padDevices:
    let pad = openGamepad(JoystickID(device.uint32))
    if pad != nil:
      padDevices[device] = pad

proc handlePadRemoved*(device: int) =
  if device in padDevices:
    closeGamepad(padDevices[device])
    padDevices.del(device)
  var touched: seq[ActionKey]
  for sk in sourceDown.keys:
    if sk.device == device:
      sourceDown[sk] = false
      if sk.action notin touched:
        touched.add sk.action
  for k in touched:
    refreshAction(k)

proc actionDown*(typeName: string, ord: int): bool =
  actionStates.getOrDefault((typeName, ord)).down

proc actionPressed*(typeName: string, ord: int): bool =
  let st = actionStates.getOrDefault((typeName, ord))
  st.pressed and actionFrame - st.pressedFrame <= ActionEdgeTtlFrames

proc actionReleased*(typeName: string, ord: int): bool =
  let st = actionStates.getOrDefault((typeName, ord))
  st.released and actionFrame - st.releasedFrame <= ActionEdgeTtlFrames

proc consumeActionEdges*(typeName: string) =
  ## Clear pending pressed/released edges for every action of a type
  ## (down state untouched). Call once a stepped frame has taken its
  ## snapshot, so edges deliver exactly once.
  for k in actionKeys:
    if k.typeName != typeName:
      continue
    var st = actionStates[k]
    st.pressed = false
    st.released = false
    actionStates[k] = st

proc resetActionType*(typeName: string) =
  for k in actionKeys:
    if k.typeName == typeName:
      actionStates[k] = ActionState()
  for sk in sourceDown.keys:
    if sk.action.typeName == typeName:
      sourceDown[sk] = false

proc exportActionBindings*(typeName: string): seq[ActionBinding] =
  for k in actionKeys:
    if k.typeName == typeName:
      result.add (k.ord, actionBindings[k])

proc importActionBindings*(typeName: string,
                           bindings: openArray[ActionBinding]) =
  for b in bindings:
    registerAction(typeName, b.action, b.sources)

macro defineActions*(typ: untyped): untyped =
  ## Generate the per-enum query API for a client action enum:
  ##
  ##   type PlayerAction* = enum
  ##     PlayerJump, PlayerAttack, PlayerHeavyAttack
  ##   defineActions(PlayerAction)
  ##
  ## then ``PlayerJump.pressed`` / ``.down`` / ``.released`` read live
  ## application input state (see module doc). Bindings are set with
  ## the bindAction macro. State is keyed by enum type name + ord in
  ## ellipse's runtime tables, so several action enums can coexist.
  let nameNode = if typ.kind == nnkPostfix: typ[1] else: typ
  if nameNode.kind != nnkIdent:
    error("defineActions needs an enum type name", typ)
  let typeName = nameNode.strVal
  result = quote do:
    proc pressed*(a: `typ`): bool =
      actionPressed(`typeName`, ord(a))
    proc down*(a: `typ`): bool =
      actionDown(`typeName`, ord(a))
    proc released*(a: `typ`): bool =
      actionReleased(`typeName`, ord(a))
    proc clearActionBinding*(a: `typ`) =
      clearActionBinding(`typeName`, ord(a))
    proc consumeActionEdges*(t: typedesc[`typ`]) =
      consumeActionEdges(`typeName`)
    proc resetActions*(t: typedesc[`typ`]) =
      resetActionType(`typeName`)
