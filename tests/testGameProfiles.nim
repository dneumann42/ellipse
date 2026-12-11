import std/[algorithm, math, options, os, sets, strutils, tables, times, unittest]
import ellipse/profiles/gameProfiles
import ellipse/serialization/[codec, names]

type
  Mood = enum moodCalm, moodCurious, moodBold

  Companion = object
    name: string
    level: int

  Player = object
    hp: int
    level: int
    companion: Companion
    mood: Mood
    note: Option[string]
    inventory: seq[string]

  Settings = object
    volume: int
    muted: bool

  ChoiceKind = enum ckText, ckCount

  Choice = object
    id: string
    case kind: ChoiceKind
    of ckText:
      text: string
    of ckCount:
      count: int

  UserId = distinct uint64

  Node = ref object
    name: string
    child: Node

var counter: int
var createdDirs: seq[string]

proc uniqueAppId(): string =
  inc counter
  "ellipse-profile-tests-" & $getCurrentProcessId() & "-" & $getTime().toUnix & "-" & $counter

proc registerBattery(registry: SchemaRegistry) =
  discard registerSchema[Player](registry, "player", 1)
  discard registerSchema[Player](registry, "pal", 1)
  discard registerSchema[Player](registry, "profile", 1)
  discard registerSchema[Settings](registry, "settings", 1)
  discard registerSchema[seq[int]](registry, "scores", 1)
  discard registerSchema[string](registry, "label", 1)
  discard registerSchema[int](registry, "zeta", 1)
  discard registerSchema[int](registry, "alpha", 1)
  discard registerSchema[int](registry, "mid", 1)
  discard registerSchema[Table[string, int]](registry, "table", 1)
  discard registerSchema[HashSet[string]](registry, "set", 1)
  discard registerSchema[array[3, int]](registry, "array", 1)
  discard registerSchema[tuple[name: string, count: int]](registry, "tuple", 1)
  discard registerSchema[Choice](registry, "choice", 1)
  discard registerSchema[Choice](registry, "textChoice", 1)
  discard registerSchema[NifBytes](registry, "bytes", 1)
  discard registerSchema[UserId](registry, "userId", 1)
  discard registerSchema[Node](registry, "tree", 1)
  discard registerSchema[int](registry, repeat("a", 125), 1)
  for section in @["Alice/Bob", "a\\b", "..", ".", "CON", "Alice ", "café", "日本語"]:
    discard registerSchema[Settings](registry, section, 1)

proc managerFor(appId: string, format: ProfileFormat): GameProfileManager =
  result = GameProfileManager.init(appId, format)
  registerBattery(result.schemas())
  createdDirs.add(applicationDirectory(result.applicationId()))

proc newManager(format: ProfileFormat): GameProfileManager =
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

proc waitNextSecond() =
  sleep(1100)

proc samplePlayer(): Player =
  Player(hp: 12, level: 3, companion: Companion(name: "dot", level: 2),
    mood: moodBold, note: some("ready"), inventory: @["key", "map"])

suite "profile names":
  test "segment encoding is lowercase hex and round-trips":
    check encodeSegment("Alice") == "416c696365"
    check encodeSegment("alice") == "616c696365"
    check encodeSegment("Alice") != encodeSegment("alice")
    check encodeSegment("café") == hexOf("café")
    check decodeSegment("416c696365") == "Alice"
    check decodeSegment("2e2e") == ".."
    check decodeSegment("2e") == "."
    for name in @["Alice/Bob", "a\\b", "..", ".", "CON", "Alice ", " leading", "café", "日本語", "🎮", "\0inside"]:
      check decodeSegment(encodeSegment(name)) == name
    check encodeSegment(repeat("a", 125)).len == 250
    check encodeSegment(repeat("é", 62)).len == 248

  test "segment encoding rejects empty overlong and invalid names":
    expect GameProfileError:
      discard encodeSegment("")
    expect GameProfileError:
      discard encodeSegment(repeat("a", 126))
    expect GameProfileError:
      discard encodeSegment(repeat("é", 63))
    expect GameProfileError:
      discard encodeSegment("\xFF")
    expect GameProfileError:
      discard encodeSegment("ok\xFFbad")

  test "segment decoding rejects non-canonical input":
    for bad in @["", "4", "416", "416C", "4g", "41 6", "ff", "c3", repeat("61", 126)]:
      expect GameProfileError:
        discard decodeSegment(bad)
    check decodeSegment(repeat("61", 125)) == repeat("a", 125)

suite "profile codec":
  test "payload codec round-trips in both formats and rejects the other format":
    for format in [Nif, Bif]:
      let payload = encodePayload(format, defaultCodecLimits(), samplePlayer(), "test encode")
      check decodePayload(format, defaultCodecLimits(), defaultTypedCodecOptions(),
        payload, Player, "test decode") == samplePlayer()
      let other = if format == Nif: Bif else: Nif
      expect GameProfileError:
        discard decodePayload(other, defaultCodecLimits(), defaultTypedCodecOptions(),
          payload, Player, "test decode")
      expect GameProfileError:
        discard decodePayload(format, defaultCodecLimits(), defaultTypedCodecOptions(),
          payload, Settings, "test decode")

  test "payload codec respects string limits":
    var limits = defaultCodecLimits()
    limits.maxStringBytes = 16
    expect GameProfileError:
      discard encodePayload(Nif, limits, repeat("x", 20), "test encode")
    let payload = encodePayload(Nif, defaultCodecLimits(), repeat("x", 20), "test encode")
    expect GameProfileError:
      discard decodePayload(Nif, limits, defaultTypedCodecOptions(), payload, string, "test decode")
    check decodePayload(Nif, limits, defaultTypedCodecOptions(),
      encodePayload(Nif, defaultCodecLimits(), "abc", "test encode"), string, "test decode") == "abc"

suite "game profiles":
  setup:
    createdDirs = @[]

  teardown:
    cleanupDirs()

  test "profile lifecycle creates lists loads and deletes metadata":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      check profiles.format == format
      check profiles.applicationId.len > 0
      check profiles.gameProfiles.len == 0
      check not profiles.profileExists("Alice")
      let created = profiles.createProfile("Alice")
      check created.name == "Alice"
      check profiles.profileExists("Alice")
      check profiles.gameProfiles == @[created]
      var snapshot = profiles.gameProfiles
      snapshot.add(GameProfile(name: "Mallory"))
      check profiles.gameProfiles.len == 1
      expect GameProfileError:
        discard profiles.createProfile("Alice")
      expect GameProfileError:
        discard profiles.loadProfile("Bob")
      discard profiles.createProfile("bob")
      check profiles.profileExists("bob")
      var names: seq[string]
      for profile in profiles.gameProfiles:
        names.add(profile.name)
      check names == @["Alice", "bob"]
      profiles.loadProfiles()
      check profiles.gameProfiles.len == 2
      profiles.deleteProfile("bob")
      check not profiles.profileExists("bob")
      check profiles.gameProfiles == @[created]
      expect GameProfileError:
        profiles.deleteProfile("bob")

  test "managers default to Nif and write readable NIF sections":
    let appId = uniqueAppId()
    var profiles = GameProfileManager.init(appId)
    createdDirs.add(applicationDirectory(profiles.applicationId()))
    registerBattery(profiles.schemas())
    check profiles.format == Nif
    check profiles.applicationId == appId
    check profiles.profilesDirectory() == getDataDir() / hexOf(appId) / "profiles"
    var active = profiles.createProfile("Alice")
    active = profiles.saveSection(active, "player", samplePlayer())
    let aliceDir = profiles.profilesDirectory() / hexOf("Alice")
    check fileExists(aliceDir / "profile.nif")
    check fileExists(aliceDir / (hexOf("player") & ".nif"))
    check readFile(aliceDir / (hexOf("player") & ".nif")).startsWith("(nifkit\\2Ddata 2 ")
    for kind, path in walkDir(aliceDir):
      discard kind
      check not path.endsWith(".tmp")

  test "on-disk layout uses hex segments and the literal metadata name":
    for format in [Nif, Bif]:
      let ext = if format == Nif: ".nif" else: ".bif"
      var profiles = newManager(format)
      let appId = profiles.applicationId
      check profiles.profilesDirectory() == getDataDir() / hexOf(appId) / "profiles"
      var active = profiles.createProfile("Alice")
      check dirExists(getDataDir() / hexOf(appId) / "profiles")
      active = profiles.saveSection(active, "player", samplePlayer())
      let aliceDir = profiles.profilesDirectory() / "416c696365"
      check aliceDir == profiles.profilesDirectory() / hexOf("Alice")
      check fileExists(aliceDir / ("profile" & ext))
      check fileExists(aliceDir / (hexOf("player") & ext))
      for kind, path in walkDir(aliceDir):
        discard kind
        check not path.endsWith(".tmp")

  test "existence and creation consult disk instead of the cache":
    for format in [Nif, Bif]:
      let appId = uniqueAppId()
      var first = managerFor(appId, format)
      var second = managerFor(appId, format)
      discard second.createProfile("Alice")
      check first.profileExists("Alice")
      check first.gameProfiles.len == 0
      expect GameProfileError:
        discard first.createProfile("Alice")
      first.loadProfiles()
      check first.gameProfiles.len == 1
      removeDir(first.profilesDirectory() / hexOf("Alice"))
      check not first.profileExists("Alice")
      check first.gameProfiles.len == 1
      first.loadProfiles()
      check first.gameProfiles.len == 0

  test "timestamps survive a fresh manager and only loadProfile moves lastLoadedAt":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      let appId = profiles.applicationId
      var active = profiles.createProfile("Alice")
      check active.createdAt == active.savedAt
      check active.createdAt == active.lastLoadedAt
      waitNextSecond()
      active = profiles.saveSection(active, "settings", Settings(volume: 7, muted: false))
      check active.savedAt > active.createdAt
      check active.lastLoadedAt == active.createdAt
      waitNextSecond()
      let loaded = profiles.loadProfile("Alice")
      check loaded.lastLoadedAt > active.lastLoadedAt
      check loaded.savedAt == active.savedAt
      check loaded.createdAt == active.createdAt
      check profiles.gameProfiles[0] == loaded
      var fresh = managerFor(appId, format)
      check fresh.gameProfiles == profiles.gameProfiles
      check fresh.gameProfiles[0].createdAt == active.createdAt
      check fresh.loadSection(loaded, "settings", Settings) == Settings(volume: 7, muted: false)

  test "savedAt advances on save and delete":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      var active = profiles.createProfile("Alice")
      active = profiles.saveSection(active, "settings", Settings(volume: 1, muted: false))
      let afterSave = active.savedAt
      waitNextSecond()
      active = profiles.saveSection(active, "settings", Settings(volume: 2, muted: false))
      check active.savedAt > afterSave
      let afterSecondSave = active.savedAt
      waitNextSecond()
      active = profiles.deleteSection(active, "settings")
      check active.savedAt > afterSecondSave
      check not profiles.hasSection(active, "settings")

  test "loadSection does not change stored timestamps":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      let appId = profiles.applicationId
      var active = profiles.createProfile("Alice")
      active = profiles.saveSection(active, "settings", Settings(volume: 6, muted: true))
      var observer = managerFor(appId, format)
      let before = observer.gameProfiles[0]
      check profiles.loadSection(active, "settings", Settings) == Settings(volume: 6, muted: true)
      check profiles.hasSection(active, "settings")
      check profiles.sections(active) == @["settings"]
      var after = managerFor(appId, format)
      check after.gameProfiles[0] == before

  test "a failed encode leaves the previous section and metadata untouched":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      let appId = profiles.applicationId
      var active = profiles.createProfile("Alice")
      active = profiles.saveSection(active, "settings", Settings(volume: 4, muted: false))
      let before = active
      expect GameProfileError:
        discard profiles.saveSection(active, "settings", NaN)
      check profiles.loadSection(active, "settings", Settings) == Settings(volume: 4, muted: false)
      expect GameProfileError:
        discard profiles.saveSection(active, "when", now())
      check not profiles.hasSection(active, "when")
      var observer = managerFor(appId, format)
      check observer.gameProfiles[0].savedAt == before.savedAt
      check observer.gameProfiles[0].lastLoadedAt == before.lastLoadedAt

  test "operations on a missing profile raise":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      let ghost = GameProfile(name: "Ghost")
      var data = ProfileData.init(format)
      registerBattery(data.schemas())
      data.add("player", samplePlayer())
      expect GameProfileError:
        discard profiles.saveSection(ghost, "player", samplePlayer())
      expect GameProfileError:
        discard profiles.loadSection(ghost, "player", Player)
      expect GameProfileError:
        discard profiles.deleteSection(ghost, "player")
      expect GameProfileError:
        discard profiles.sections(ghost)
      expect GameProfileError:
        discard profiles.loadAll(ghost)
      expect GameProfileError:
        discard profiles.saveAll(ghost, data)
      check not profiles.hasSection(ghost, "player")
      check not profiles.profileExists("Ghost")
      check profiles.gameProfiles.len == 0

  test "manager codec limits bound encoding and decoding":
    for format in [Nif, Bif]:
      var limits = defaultCodecLimits()
      limits.maxStringBytes = 16
      let appId = uniqueAppId()
      var profiles = GameProfileManager.init(appId, format, limits)
      createdDirs.add(applicationDirectory(profiles.applicationId()))
      registerBattery(profiles.schemas())
      var active = profiles.createProfile("Alice")
      active = profiles.saveSection(active, "label", "abc")
      check profiles.loadSection(active, "label", string) == "abc"
      expect GameProfileError:
        discard profiles.saveSection(active, "label", repeat("x", 17))
      check profiles.loadSection(active, "label", string) == "abc"
      var generous = managerFor(appId, format)
      let generousActive = generous.loadProfile("Alice")
      discard generous.saveSection(generousActive, "label", repeat("x", 17))
      expect GameProfileError:
        discard profiles.loadSection(generousActive, "label", string)
      var options = defaultTypedCodecOptions()
      options.allowUnknownFields = true
      var relaxed = GameProfileManager.init(appId, format, defaultCodecLimits(), options)
      createdDirs.add(applicationDirectory(relaxed.applicationId()))
      registerBattery(relaxed.schemas())
      check relaxed.loadSection(generousActive, "label", string) == repeat("x", 17)

  test "sections round-trip overwrite and reject wrong types":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      var active = profiles.createProfile("Alice")
      let player = samplePlayer()
      active = profiles.saveSection(active, "player", player)
      check profiles.hasSection(active, "player")
      check not profiles.hasSection(active, "settings")
      check profiles.loadSection(active, "player", Player) == player
      check profiles.sections(active) == @["player"]
      let updated = Player(hp: 9, level: 4, companion: Companion(name: "dot", level: 3),
        mood: moodCalm, note: none(string), inventory: @["rope"])
      active = profiles.saveSection(active, "player", updated)
      check profiles.loadSection(active, "player", Player) == updated
      expect GameProfileError:
        discard profiles.loadSection(active, "player", Settings)
      expect GameProfileError:
        discard profiles.loadSection(active, "missing", Player)
      if profiles.hasSection(active, "player"):
        check profiles.loadSection(active, "player", Player) == updated
      active = profiles.deleteSection(active, "player")
      check not profiles.hasSection(active, "player")
      check profiles.sections(active).len == 0
      expect GameProfileError:
        discard profiles.deleteSection(active, "player")

  test "supported section types round-trip":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      var active = profiles.createProfile("Alice")
      let tableValue = {"a": 1, "b": 2}.toTable
      let setValue = ["x", "y"].toHashSet
      let arrayValue = [1, 2, 3]
      let tupleValue = (name: "n", count: 2)
      let choiceValue = Choice(id: "c1", kind: ckCount, count: 12)
      let textChoice = Choice(id: "c2", kind: ckText, text: "hello")
      let bytesValue = initNifBytes("\x00\xFFabc")
      let treeValue = Node(name: "root", child: Node(name: "leaf"))
      active = profiles.saveSection(active, "table", tableValue)
      active = profiles.saveSection(active, "set", setValue)
      active = profiles.saveSection(active, "array", arrayValue)
      active = profiles.saveSection(active, "tuple", tupleValue)
      active = profiles.saveSection(active, "choice", choiceValue)
      active = profiles.saveSection(active, "textChoice", textChoice)
      active = profiles.saveSection(active, "bytes", bytesValue)
      active = profiles.saveSection(active, "userId", UserId(42'u64))
      active = profiles.saveSection(active, "tree", treeValue)
      active = profiles.saveSection(active, "pal", samplePlayer())
      check profiles.loadSection(active, "table", Table[string, int]) == tableValue
      check profiles.loadSection(active, "set", HashSet[string]) == setValue
      check profiles.loadSection(active, "array", array[3, int]) == arrayValue
      check profiles.loadSection(active, "tuple", type(tupleValue)) == tupleValue
      let loadedChoice = profiles.loadSection(active, "choice", Choice)
      check loadedChoice.id == "c1"
      check loadedChoice.kind == ckCount
      check loadedChoice.count == 12
      let loadedText = profiles.loadSection(active, "textChoice", Choice)
      check loadedText.id == "c2"
      check loadedText.kind == ckText
      check loadedText.text == "hello"
      check profiles.loadSection(active, "bytes", NifBytes).data == bytesValue.data
      check uint64(profiles.loadSection(active, "userId", UserId)) == 42'u64
      let tree = profiles.loadSection(active, "tree", Node)
      check tree.name == "root"
      check tree.child.name == "leaf"
      check tree.child.child.isNil
      check profiles.loadSection(active, "pal", Player) == samplePlayer()
      check profiles.sections(active).len == 10

  test "listings are sorted by name":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      let zeta = profiles.createProfile("zeta")
      var alice = profiles.createProfile("Alice")
      discard profiles.createProfile("bob")
      check zeta.name == "zeta"
      var names: seq[string]
      for profile in profiles.gameProfiles:
        names.add(profile.name)
      check names == @["Alice", "bob", "zeta"]
      alice = profiles.saveSection(alice, "zeta", 1)
      alice = profiles.saveSection(alice, "alpha", 2)
      alice = profiles.saveSection(alice, "mid", 3)
      check profiles.sections(alice) == @["alpha", "mid", "zeta"]

  test "loadAll and saveAll round-trip through ProfileData":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      var active = profiles.createProfile("Alice")
      discard profiles.saveSection(active, "settings", Settings(volume: 5, muted: false))
      active = profiles.loadProfile("Alice")
      discard profiles.saveSection(active, "scores", @[3, 1, 4])
      active = profiles.loadProfile("Alice")
      var data = profiles.loadAll(active)
      check data.format == format
      check data.sectionNames == @["scores", "settings"]
      check data.hasSection("settings")
      check not data.hasSection("player")
      check data.get("settings", Settings) == Settings(volume: 5, muted: false)
      check data.get("scores", seq[int]) == @[3, 1, 4]
      expect GameProfileError:
        discard data.get("player", Player)
      data.add("player", samplePlayer())
      data.add("settings", Settings(volume: 2, muted: true))
      check data.get("settings", Settings) == Settings(volume: 2, muted: true)
      data.removeSection("scores")
      check not data.hasSection("scores")
      active = profiles.saveAll(active, data)
      check profiles.loadSection(active, "player", Player) == samplePlayer()
      check profiles.loadSection(active, "settings", Settings) == Settings(volume: 2, muted: true)
      check profiles.loadSection(active, "scores", seq[int]) == @[3, 1, 4]
      check profiles.sections(active) == @["player", "scores", "settings"]
      let emptyProfile = profiles.createProfile("Empty")
      let emptyData = profiles.loadAll(emptyProfile)
      check emptyData.sectionNames.len == 0
      check profiles.saveAll(emptyProfile, emptyData).name == "Empty"

  test "ProfileData replaces removes and sorts sections":
    for format in [Nif, Bif]:
      var data = ProfileData.init(format)
      registerBattery(data.schemas())
      check data.format == format
      data.add("zeta", 1)
      data.add("alpha", 2)
      data.add("mid", 3)
      check data.sectionNames == @["alpha", "mid", "zeta"]
      data.add("alpha", 20)
      check data.get("alpha", int) == 20
      expect GameProfileError:
        discard data.get("alpha", string)
      check data.get("alpha", int) == 20
      data.removeSection("missing")
      check data.sectionNames == @["alpha", "mid", "zeta"]
      data.removeSection("mid")
      check not data.hasSection("mid")
      check data.sectionNames == @["alpha", "zeta"]
      expect GameProfileError:
        discard data.get("mid", int)
      expect GameProfileError:
        data.add("", 1)
      expect GameProfileError:
        data.add(repeat("a", 126), 1)
      expect GameProfileError:
        data.add("ratio", NaN)
      check not data.hasSection("ratio")

  test "loadAll copies corrupt sections without decoding them":
    for format in [Nif, Bif]:
      let ext = if format == Nif: ".nif" else: ".bif"
      var profiles = newManager(format)
      var active = profiles.createProfile("Alice")
      discard profiles.saveSection(active, "player", samplePlayer())
      let aliceDir = profiles.profilesDirectory() / hexOf("Alice")
      writeFile(aliceDir / (hexOf("player") & ext), "garbage-truncated")
      let data = profiles.loadAll(active)
      check data.format == format
      check data.hasSection("player")
      expect GameProfileError:
        discard data.get("player", Player)

  test "saveAll rejects a bag with a different format":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      let active = profiles.createProfile("Alice")
      var data = ProfileData.init(if format == Nif: Bif else: Nif)
      registerBattery(data.schemas())
      data.add("player", samplePlayer())
      expect GameProfileError:
        discard profiles.saveAll(active, data)
      check not profiles.hasSection(active, "player")

  test "encoding round-trips awkward names":
    let names = @["Alice/Bob", "a\\b", "..", ".", "CON", "Alice ", "café", "日本語"]
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      for name in names:
        var profile = profiles.createProfile(name)
        check profiles.profileExists(name)
        profile = profiles.saveSection(profile, name, Settings(volume: 3, muted: false))
        check profiles.loadSection(profile, name, Settings) == Settings(volume: 3, muted: false)
        check name in profiles.sections(profile)
      var listed: seq[string]
      for profile in profiles.gameProfiles:
        listed.add(profile.name)
      var expected = names
      sort(expected)
      check listed == expected
      let carol = profiles.createProfile("Carol")
      let profileSectioned = profiles.saveSection(carol, "profile", samplePlayer())
      check profiles.loadSection(profileSectioned, "profile", Player) == samplePlayer()
      check "profile" in profiles.sections(profileSectioned)
      check profiles.loadProfile("Carol").name == "Carol"
      let okName = repeat("a", 125)
      let okProfile = profiles.createProfile(okName)
      check profiles.profileExists(okName)
      check profiles.loadSection(profiles.saveSection(okProfile, okName, 42), okName, int) == 42
      expect GameProfileError:
        discard profiles.createProfile(repeat("a", 126))
      expect GameProfileError:
        discard profiles.saveSection(okProfile, repeat("a", 126), 42)
      expect GameProfileError:
        discard profiles.createProfile("")
      expect GameProfileError:
        discard profiles.createProfile("\xFF")
      check not profiles.profileExists("\xFF")
      check not profiles.profileExists("")
      expect GameProfileError:
        discard profiles.saveSection(okProfile, "", 42)
      expect GameProfileError:
        discard GameProfileManager.init("", format)
      expect GameProfileError:
        discard GameProfileManager.init(repeat("a", 126), format)
      expect GameProfileError:
        discard GameProfileManager.init("\xFF", format)

  test "names differing only by case coexist":
    for format in [Nif, Bif]:
      var profiles = newManager(format)
      let upper = profiles.createProfile("Alice")
      let lower = profiles.createProfile("alice")
      check upper.name != lower.name
      check profiles.profileExists("Alice")
      check profiles.profileExists("alice")
      discard profiles.saveSection(upper, "settings", Settings(volume: 1, muted: false))
      discard profiles.saveSection(lower, "settings", Settings(volume: 9, muted: true))
      check profiles.loadSection(upper, "settings", Settings) == Settings(volume: 1, muted: false)
      check profiles.loadSection(lower, "settings", Settings) == Settings(volume: 9, muted: true)
      var names: seq[string]
      for profile in profiles.gameProfiles:
        names.add(profile.name)
      check names == @["Alice", "alice"]

  test "foreign entries are ignored and corruption raises":
    for format in [Nif, Bif]:
      let ext = if format == Nif: ".nif" else: ".bif"
      let otherExt = if format == Nif: ".bif" else: ".nif"
      var profiles = newManager(format)
      var active = profiles.createProfile("Alice")
      discard profiles.saveSection(active, "player", samplePlayer())
      active = profiles.loadProfile("Alice")
      let baseDir = profiles.profilesDirectory()
      createDir(baseDir / "foreign-dir")
      writeFile(baseDir / "notes.txt", "hello")
      profiles.loadProfiles()
      check profiles.gameProfiles.len == 1
      var otherFormat = managerFor(profiles.applicationId, if format == Nif: Bif else: Nif)
      check otherFormat.gameProfiles.len == 0
      let aliceDir = baseDir / hexOf("Alice")
      writeFile(aliceDir / "foreign.txt", "x")
      writeFile(aliceDir / ("nothex" & ext), "x")
      writeFile(aliceDir / ("ABCD" & ext), "x")
      writeFile(aliceDir / (hexOf("other") & otherExt), "x")
      writeFile(aliceDir / (hexOf("ghost") & ext & ".tmp"), "x")
      check profiles.sections(active) == @["player"]
      check profiles.loadAll(active).sectionNames == @["player"]
      writeFile(aliceDir / (hexOf("player") & ext), "garbage-truncated")
      expect GameProfileError:
        discard profiles.loadSection(active, "player", Player)
      discard profiles.createProfile("Bob")
      writeFile(aliceDir / ("profile" & ext), readFile(baseDir / hexOf("Bob") / ("profile" & ext)))
      expect GameProfileError:
        discard profiles.loadProfile("Alice")
      moveDir(baseDir / hexOf("Bob"), baseDir / hexOf("Carol"))
      expect GameProfileError:
        profiles.loadProfiles()
      var corrupt = newManager(format)
      discard corrupt.createProfile("Alice")
      writeFile(corrupt.profilesDirectory() / hexOf("Alice") / ("profile" & ext), "truncated")
      expect GameProfileError:
        corrupt.loadProfiles()
      expect GameProfileError:
        discard corrupt.loadProfile("Alice")