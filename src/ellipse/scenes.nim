import std/[hashes, macros]
import plugnim

type
  EllipseScene* = distinct string

const InvalidScene*: EllipseScene = EllipseScene("")

proc `$`*(scene: EllipseScene): string = string(scene)

proc `==`*(a, b: EllipseScene): bool = string(a) == string(b)

proc hash*(scene: EllipseScene): Hash = hash(string(scene))

type
  SceneOpKind = enum Push, Pop

  SceneOp = object
    kind: SceneOpKind
    scene: EllipseScene

  SceneStack* = object
    stack: seq[EllipseScene]
    pending: seq[SceneOp]
    loadQueue: seq[EllipseScene]
    unloadQueue: seq[EllipseScene]

proc init*(T: typedesc[SceneStack]): SceneStack =
  SceneStack()

proc currentScene*(scenes: SceneStack): EllipseScene =
  if scenes.stack.len > 0:
    result = scenes.stack[^1]
  else:
    result = InvalidScene

proc isSceneActive*(scenes: SceneStack, scene: EllipseScene): bool =
  scene != InvalidScene and scenes.currentScene() == scene

proc shouldLoad*(scenes: SceneStack, scene: EllipseScene): bool =
  scenes.loadQueue.contains(scene)

proc shouldUnload*(scenes: SceneStack, scene: EllipseScene): bool =
  scenes.unloadQueue.contains(scene)

proc pushingScene*(scenes: SceneStack): bool =
  for op in scenes.pending:
    if op.kind == SceneOpKind.Push:
      result = true
      return

proc hasPreviousScene*(scenes: SceneStack): bool =
  scenes.stack.len > 1

proc pushScene*(scenes: var SceneStack, scene: EllipseScene) =
  if scene == InvalidScene:
    return
  scenes.pending.add SceneOp(kind: SceneOpKind.Push, scene: scene)

proc popScene*(scenes: var SceneStack): EllipseScene {.discardable.} =
  var effective = scenes.stack
  for op in scenes.pending:
    case op.kind
    of Push: effective.add op.scene
    of Pop:
      if effective.len > 0:
        effective.setLen(effective.len - 1)
  if effective.len > 0:
    result = effective[^1]
  else:
    result = InvalidScene
  scenes.pending.add SceneOp(kind: SceneOpKind.Pop)

proc gotoScene*(scenes: var SceneStack, scene: EllipseScene) =
  discard scenes.popScene()
  scenes.pushScene(scene)

proc removeLastScene(scenes: var seq[EllipseScene], scene: EllipseScene) =
  for i in countdown(scenes.len - 1, 0):
    if scenes[i] == scene:
      scenes.delete(i)
      return

proc resolve*(scenes: var SceneStack) =
  var addedThisResolve: seq[EllipseScene]
  for op in scenes.pending:
    case op.kind
    of Push:
      scenes.stack.add op.scene
      scenes.loadQueue.add op.scene
      addedThisResolve.add op.scene
    of Pop:
      if scenes.stack.len == 0:
        continue
      let removed = scenes.stack[^1]
      scenes.stack.setLen(scenes.stack.len - 1)
      if removed in addedThisResolve:
        scenes.loadQueue.removeLastScene(removed)
        addedThisResolve.removeLastScene(removed)
      else:
        scenes.unloadQueue.add removed
  scenes.pending.setLen(0)

proc handleLoad*(scenes: var SceneStack): bool {.discardable.} =
  result = scenes.loadQueue.len > 0
  scenes.loadQueue.setLen(0)

proc handleUnload*(scenes: var SceneStack): bool {.discardable.} =
  result = scenes.unloadQueue.len > 0
  scenes.unloadQueue.setLen(0)

proc procNameOf(def: NimNode): string =
  if def.kind == nnkPostfix:
    def[1].strVal
  else:
    def.strVal

proc renameSceneStackIdents(node: NimNode) =
  for i in 0 ..< node.len:
    if node[i].kind == nnkIdent and node[i].eqIdent("sceneStack"):
      node[i] = ident"scenes"
    else:
      renameSceneStackIdents(node[i])

macro scene*(args: varargs[untyped]): untyped =
  if args.len < 2:
    error "scene expects a name and an indented block of proc definitions, " &
      "e.g. `scene MainMenu:`", args
  let body = args[^1]
  let head = args[0 ..< ^1]
  if body.kind != nnkStmtList:
    error "a scene body must be an indented block of proc definitions.", body
  let sceneName = procNameOf(head[0])
  let tag = ident sceneName
  let stackTy = nnkVarTy.newTree(ident"SceneStack")

  var transformed = newStmtList()
  var generatedExports: seq[string] = @["plugnimPluginControls"]
  for item in body:
    if item.kind in {nnkVarSection, nnkLetSection}:
      for def in item:
        for i in 0 ..< def.len - 2:
          generatedExports.add def[i].strVal & sceneName & "State"
    if item.kind != nnkProcDef:
      transformed.add copyNimTree(item)
      continue
    generatedExports.add procNameOf(item.name) & sceneName
    var procDef = copyNimTree(item)
    let name = procNameOf(procDef.name)
    var renamedFromSceneStack = false
    var hasScenesParam = false
    for i in 1 ..< procDef.params.len:
      let defs = procDef.params[i]
      var paramNames: seq[string]
      for j in 0 ..< defs.len - 2:
        paramNames.add defs[j].strVal
      if "scenes" in paramNames or "sceneStack" in paramNames:
        hasScenesParam = true
        renamedFromSceneStack = "sceneStack" in paramNames
        var newDefs = nnkIdentDefs.newTree()
        for paramName in paramNames:
          newDefs.add ident(if paramName == "sceneStack": "scenes" else: paramName)
        newDefs.add copyNimTree(stackTy)
        newDefs.add copyNimTree(defs[^1])
        procDef.params[i] = newDefs
    if not hasScenesParam:
      procDef.params.add newIdentDefs(ident"scenes", copyNimTree(stackTy))
    elif renamedFromSceneStack:
      renameSceneStackIdents(procDef.body)

    var newBody = newStmtList()
    case name
    of "load":
      discard
    of "loadScene":
      newBody.add quote do:
        if not shouldLoad(scenes, `tag`):
          return
    of "unloadScene":
      newBody.add quote do:
        if not shouldUnload(scenes, `tag`):
          return
    else:
      newBody.add quote do:
        if not isSceneActive(scenes, `tag`):
          return
    newBody.add procDef.body
    procDef.body = newBody
    transformed.add procDef

  var call = newCall(bindSym"plugin")
  for arg in head:
    call.add copyNimTree(arg)
  call.add transformed

  let exportedTag = newTree(nnkPostfix, ident"*", copyNimTree(tag))
  let nameLit = newLit(sceneName)
  result = newStmtList(
    quote do:
      const `exportedTag`: EllipseScene = EllipseScene(`nameLit`),
    call,
  )
  for generatedName in generatedExports:
    result.add nnkExportStmt.newTree(ident generatedName)
