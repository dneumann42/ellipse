import std/[algorithm, math, os, strutils, times, unittest]
import ellipse/appdata/applicationData
import ellipse/profiles/gameProfiles

type
  Settings = object
    volume: int
    muted: bool

  Player = object
    hp: int
    name: string

var counter: int
var createdDirs: seq[string]

proc uniqueAppId(): string =
  inc counter
  "ellipse-appdata-tests-" & $getCurrentProcessId() & "-" & $counter

proc registerBattery(registry: SchemaRegistry) =
  discard registerSchema[Settings](registry, "settings", 1)
  discard registerSchema[Settings](registry, "window", 1)
  discard registerSchema[Player](registry, "player", 1)
  discard registerSchema[int](registry, "zeta", 1)
  discard registerSchema[int](registry, "Alice", 1)
  discard registerSchema[int](registry, "alice", 1)
  discard registerSchema[seq[int]](registry, "alpha", 1)
  discard registerSchema[seq[int]](registry, "scores", 1)
  discard registerSchema[float64](registry, "ratio", 1)
  discard registerSchema[string](registry, "label", 1)
  for section in @["Alice/Bob", "a\\b", "..", ".", "CON", "Alice ", "café", "日本語"]:
    discard registerSchema[Settings](registry, section, 1)

proc managerFor(appId: string, format: SerializationFormat): ApplicationDataManager =
  result = ApplicationDataManager.init(appId, format)
  registerBattery(result.schemas())
  if applicationDirectory(result.applicationId()) notin createdDirs:
    createdDirs.add(applicationDirectory(result.applicationId()))

proc newManager(format: SerializationFormat): ApplicationDataManager =
  managerFor(uniqueAppId(), format)

proc cleanupDirs() =
  for dir in createdDirs:
    if dirExists(dir):
      removeDir(dir)
  createdDirs = @[]

proc hexOf(value: string): string =
  const digits = "0123456789abcdef"
  result = newString(value.len * 2)
  for i, ch in value:
    let b = ord(ch)
    result[i * 2] = digits[b shr 4]
    result[i * 2 + 1] = digits[b and 15]

suite "application data":
  setup:
    createdDirs = @[]

  teardown:
    cleanupDirs()

  test "paths, default format and on-disk layout":
    for format in [Nif, Bif]:
      let ext = if format == Nif: ".nif" else: ".bif"
      var data = newManager(format)
      let appId = data.applicationId
      check data.format == format
      check applicationDirectory(data.applicationId()) == getDataDir() / hexOf(appId)
      check data.stateDirectory() == getDataDir() / hexOf(appId) / "state"
      check dirExists(data.stateDirectory())
      data.saveSection("settings", Settings(volume: 7, muted: true))
      check fileExists(data.stateDirectory() / (hexOf("settings") & ext))
      if format == Nif:
        check readFile(data.stateDirectory() / (hexOf("settings") & ext)).startsWith("(nifkit\\2Ddata 2 ")
      for kind, path in walkDir(data.stateDirectory()):
        discard kind
        check not path.endsWith(".tmp")

  test "managers default to Nif":
    let appId = uniqueAppId()
    var data = ApplicationDataManager.init(appId)
    createdDirs.add(applicationDirectory(data.applicationId()))
    check data.format == Nif
    check data.applicationId == appId

  test "save load overwrite has delete and sorted sections":
    for format in [Nif, Bif]:
      var data = newManager(format)
      check data.sections().len == 0
      check not data.hasSection("settings")
      data.saveSection("zeta", 1)
      data.saveSection("settings", Settings(volume: 1, muted: false))
      data.saveSection("alpha", @[3, 1])
      check data.sections() == @["alpha", "settings", "zeta"]
      check data.loadSection("settings", Settings) == Settings(volume: 1, muted: false)
      check data.loadSection("alpha", seq[int]) == @[3, 1]
      data.saveSection("settings", Settings(volume: 2, muted: true))
      check data.loadSection("settings", Settings) == Settings(volume: 2, muted: true)
      data.deleteSection("settings")
      check not data.hasSection("settings")
      check data.sections() == @["alpha", "zeta"]
      expect SerializationError:
        data.deleteSection("settings")
      expect SerializationError:
        discard data.loadSection("settings", Settings)
      expect SerializationError:
        discard data.loadSection("alpha", Settings)

  test "data persists across manager instances":
    for format in [Nif, Bif]:
      let appId = uniqueAppId()
      var first = managerFor(appId, format)
      first.saveSection("player", Player(hp: 12, name: "dot"))
      var second = managerFor(appId, format)
      check second.loadSection("player", Player) == Player(hp: 12, name: "dot")
      second.saveSection("player", Player(hp: 9, name: "dot"))
      check first.loadSection("player", Player) == Player(hp: 9, name: "dot")

  test "a failed encode leaves the previous section untouched":
    for format in [Nif, Bif]:
      var data = newManager(format)
      data.saveSection("ratio", 1.5)
      expect SerializationError:
        data.saveSection("ratio", NaN)
      check data.loadSection("ratio", float64) == 1.5
      expect SerializationError:
        data.saveSection("when", now())
      check not data.hasSection("when")

  test "manager codec limits bound encoding and decoding":
    for format in [Nif, Bif]:
      var limits = defaultCodecLimits()
      limits.maxStringBytes = 16
      let appId = uniqueAppId()
      var data = ApplicationDataManager.init(appId, format, limits)
      createdDirs.add(applicationDirectory(data.applicationId()))
      registerBattery(data.schemas())
      data.saveSection("label", "abc")
      check data.loadSection("label", string) == "abc"
      expect SerializationError:
        data.saveSection("label", repeat("x", 17))
      check data.loadSection("label", string) == "abc"
      var generous = managerFor(appId, format)
      generous.saveSection("label", repeat("x", 17))
      expect SerializationError:
        discard data.loadSection("label", string)

  test "loadAll and saveAll round-trip through SerializedBundle":
    for format in [Nif, Bif]:
      var data = newManager(format)
      data.saveSection("settings", Settings(volume: 5, muted: false))
      data.saveSection("scores", @[3, 1, 4])
      var bundle = data.loadAll()
      check bundle.format() == format
      check bundle.sectionNames() == @["scores", "settings"]
      check bundle.hasSection("settings")
      check not bundle.hasSection("player")
      check bundle.get("settings", Settings) == Settings(volume: 5, muted: false)
      check bundle.get("scores", seq[int]) == @[3, 1, 4]
      expect SerializationError:
        discard bundle.get("player", Player)
      bundle.add("player", Player(hp: 4, name: "ivy"))
      bundle.add("settings", Settings(volume: 2, muted: true))
      bundle.removeSection("scores")
      check not bundle.hasSection("scores")
      data.saveAll(bundle)
      check data.loadSection("player", Player) == Player(hp: 4, name: "ivy")
      check data.loadSection("settings", Settings) == Settings(volume: 2, muted: true)
      check data.hasSection("scores")
      check data.sections() == @["player", "scores", "settings"]

  test "saveAll rejects a bundle with a different format":
    for format in [Nif, Bif]:
      var data = newManager(format)
      var bundle = SerializedBundle.init(if format == Nif: Bif else: Nif)
      discard registerSchema[Settings](bundle.schemas(), "settings", 1)
      bundle.add("settings", Settings(volume: 1, muted: false))
      expect SerializationError:
        data.saveAll(bundle)
      check not data.hasSection("settings")

  test "loadAll copies corrupt sections without decoding them":
    for format in [Nif, Bif]:
      let ext = if format == Nif: ".nif" else: ".bif"
      var data = newManager(format)
      data.saveSection("settings", Settings(volume: 5, muted: false))
      writeFile(data.stateDirectory() / (hexOf("settings") & ext), "garbage-truncated")
      let bundle = data.loadAll()
      check bundle.hasSection("settings")
      expect SerializationError:
        discard bundle.get("settings", Settings)
      expect SerializationError:
        discard data.loadSection("settings", Settings)

  test "awkward section names round-trip and invalid ones raise":
    for format in [Nif, Bif]:
      var data = newManager(format)
      for section in @["Alice/Bob", "a\\b", "..", ".", "CON", "Alice ", "café", "日本語"]:
        data.saveSection(section, Settings(volume: 3, muted: false))
        check data.loadSection(section, Settings) == Settings(volume: 3, muted: false)
        check section in data.sections()
      data.saveSection("Alice", 1)
      data.saveSection("alice", 2)
      check data.loadSection("Alice", int) == 1
      check data.loadSection("alice", int) == 2
      expect SerializationError:
        data.saveSection("", 1)
      expect SerializationError:
        data.saveSection(repeat("a", 126), 1)
      expect SerializationError:
        data.saveSection("\xFF\xFE", 1)
      expect SerializationError:
        discard ApplicationDataManager.init("")
      expect SerializationError:
        discard ApplicationDataManager.init(repeat("a", 126))
      expect SerializationError:
        discard ApplicationDataManager.init("\xFF\xFE")

  test "foreign entries in the state directory are ignored":
    for format in [Nif, Bif]:
      let ext = if format == Nif: ".nif" else: ".bif"
      let otherExt = if format == Nif: ".bif" else: ".nif"
      var data = newManager(format)
      data.saveSection("settings", Settings(volume: 6, muted: true))
      let dir = data.stateDirectory()
      createDir(dir / "foreign-dir")
      writeFile(dir / "notes.txt", "hello")
      writeFile(dir / ("nothex" & ext), "x")
      writeFile(dir / ("ABCD" & ext), "x")
      writeFile(dir / (hexOf("other") & otherExt), "x")
      writeFile(dir / (hexOf("ghost") & ext & ".tmp"), "x")
      check data.sections() == @["settings"]
      check data.loadAll().sectionNames() == @["settings"]

  test "application state is isolated from game profiles":
    for format in [Nif, Bif]:
      let appId = uniqueAppId()
      var profiles = GameProfileManager.init(appId, format)
      createdDirs.add(applicationDirectory(profiles.applicationId()))
      registerBattery(profiles.schemas())
      var data = managerFor(appId, format)
      check applicationDirectory(profiles.applicationId()) / "profiles" == profiles.profilesDirectory()
      check applicationDirectory(profiles.applicationId()) / "state" == data.stateDirectory()
      let profile = profiles.createProfile("Alice")
      discard profiles.saveSection(profile, "settings", Settings(volume: 1, muted: false))
      data.saveSection("settings", Settings(volume: 9, muted: true))
      data.saveSection("window", Settings(volume: 3, muted: false))
      check profiles.gameProfiles.len == 1
      check profiles.gameProfiles[0].name == "Alice"
      check profiles.sections(profile) == @["settings"]
      check profiles.loadSection(profile, "settings", Settings) == Settings(volume: 1, muted: false)
      check data.sections() == @["settings", "window"]
      check data.loadSection("settings", Settings) == Settings(volume: 9, muted: true)
      var freshProfiles = GameProfileManager.init(appId, format)
      check freshProfiles.gameProfiles.len == 1
      check freshProfiles.gameProfiles[0].name == "Alice"
      var freshData = managerFor(appId, format)
      check freshData.sections() == @["settings", "window"]
      profiles.deleteProfile("Alice")
      check not profiles.profileExists("Alice")
      check data.loadSection("settings", Settings) == Settings(volume: 9, muted: true)
      check data.sections() == @["settings", "window"]
      data.deleteSection("settings")
      check not profiles.profileExists("Alice")
      check data.loadSection("window", Settings) == Settings(volume: 3, muted: false)
