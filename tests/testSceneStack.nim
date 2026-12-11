import std/unittest
import ellipse/scenes

scene TestScene:
  proc loadScene(count: var int) =
    inc count
  proc unloadScene(count: var int) =
    inc count
  proc update(count: var int) =
    inc count
  proc draw(count: var int) =
    inc count

suite "scene stack":
  test "tags are typed distinct scenes with InvalidScene as the empty value":
    check $TestScene == "TestScene"
    check $InvalidScene == ""
    var scenes = SceneStack.init()
    check scenes.currentScene() == InvalidScene
    check scenes.popScene() == InvalidScene
    scenes.pushScene(InvalidScene)
    scenes.resolve()
    check scenes.currentScene() == InvalidScene
    check not scenes.pushingScene()
    check not scenes.hasPreviousScene()

  test "push is queued until resolve, then the scene is active and shouldLoad":
    var scenes = SceneStack.init()
    scenes.pushScene(TestScene)
    check scenes.pushingScene()
    check scenes.currentScene() == InvalidScene
    check not scenes.isSceneActive(TestScene)
    check not scenes.shouldLoad(TestScene)
    scenes.resolve()
    check scenes.currentScene() == TestScene
    check scenes.isSceneActive(TestScene)
    check scenes.shouldLoad(TestScene)
    check not scenes.pushingScene()
    check scenes.handleLoad()
    check not scenes.shouldLoad(TestScene)
    check not scenes.handleLoad()

  test "pop is deferred until resolve and queues an unload":
    var scenes = SceneStack.init()
    scenes.pushScene(TestScene)
    scenes.resolve()
    discard scenes.handleLoad()
    check scenes.popScene() == TestScene
    check scenes.currentScene() == TestScene
    check not scenes.shouldUnload(TestScene)
    scenes.resolve()
    check scenes.currentScene() == InvalidScene
    check scenes.shouldUnload(TestScene)
    check scenes.handleUnload()
    check not scenes.shouldUnload(TestScene)

  test "gotoScene pops the top and pushes in one resolution":
    let other = EllipseScene("OtherScene")
    var scenes = SceneStack.init()
    scenes.pushScene(TestScene)
    scenes.resolve()
    discard scenes.handleLoad()
    scenes.gotoScene(other)
    check scenes.currentScene() == TestScene
    scenes.resolve()
    check scenes.currentScene() == other
    check scenes.shouldUnload(TestScene)
    check scenes.shouldLoad(other)
    check not scenes.hasPreviousScene()

  test "pushed scenes suspend the ones below until popped":
    let other = EllipseScene("OtherScene")
    var scenes = SceneStack.init()
    scenes.pushScene(TestScene)
    scenes.resolve()
    discard scenes.handleLoad()
    scenes.pushScene(other)
    scenes.resolve()
    check scenes.currentScene() == other
    check scenes.hasPreviousScene()
    check not scenes.shouldUnload(TestScene)
    discard scenes.popScene()
    scenes.resolve()
    check scenes.currentScene() == TestScene

  test "a scene pushed and popped in the same frame never loads or unloads":
    let other = EllipseScene("OtherScene")
    var scenes = SceneStack.init()
    scenes.pushScene(other)
    scenes.resolve()
    discard scenes.handleLoad()
    scenes.pushScene(TestScene)
    check scenes.popScene() == TestScene
    scenes.resolve()
    check scenes.currentScene() == other
    check not scenes.shouldLoad(TestScene)
    check not scenes.shouldUnload(TestScene)

  test "popScene predicts through already-queued ops":
    let other = EllipseScene("OtherScene")
    var scenes = SceneStack.init()
    scenes.pushScene(TestScene)
    scenes.resolve()
    scenes.pushScene(other)
    check scenes.popScene() == other
    check scenes.popScene() == TestScene
    check scenes.popScene() == InvalidScene
    scenes.resolve()
    check scenes.currentScene() == InvalidScene

suite "scene macro guards":
  test "update/draw run only while the scene is active":
    var scenes = SceneStack.init()
    var count = 0
    updateTestScene(count, scenes)
    drawTestScene(count, scenes)
    check count == 0
    scenes.pushScene(TestScene)
    scenes.resolve()
    discard scenes.handleLoad()
    updateTestScene(count, scenes)
    drawTestScene(count, scenes)
    check count == 2
    discard scenes.popScene()
    scenes.resolve()
    discard scenes.handleUnload()
    updateTestScene(count, scenes)
    drawTestScene(count, scenes)
    check count == 2

  test "loadScene runs only while a load is pending, unloadScene likewise":
    var scenes = SceneStack.init()
    var count = 0
    loadSceneTestScene(count, scenes)
    check count == 0
    scenes.pushScene(TestScene)
    scenes.resolve()
    loadSceneTestScene(count, scenes)
    check count == 1
    discard scenes.handleLoad()
    loadSceneTestScene(count, scenes)
    check count == 1
    unloadSceneTestScene(count, scenes)
    check count == 1
    discard scenes.popScene()
    scenes.resolve()
    unloadSceneTestScene(count, scenes)
    check count == 2
    discard scenes.handleUnload()
    unloadSceneTestScene(count, scenes)
    check count == 2