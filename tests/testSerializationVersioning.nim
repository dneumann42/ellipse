import std/[os, strutils, unittest]
import ellipse/appdata/applicationData
import ellipse/profiles/gameProfiles
import ellipse/serialization/serialization

type
  SettingsV3 = object
    health: string
    muted: bool

  Simple = object
    volume: int

  AccountId = distinct uint64

var counter: int
var createdDirs: seq[string]

proc uniqueAppId(): string =
  inc counter
  "ellipse-versioning-tests-" & $getCurrentProcessId() & "-" & $counter

proc track(managerApplicationId: string) =
  let dir = applicationDirectory(managerApplicationId)
  if dir notin createdDirs:
    createdDirs.add(dir)

proc newDataManager(format: SerializationFormat): ApplicationDataManager =
  result = ApplicationDataManager.init(uniqueAppId(), format)
  track(result.applicationId())

proc cleanupDirs() =
  for dir in createdDirs:
    if dirExists(dir):
      removeDir(dir)
  createdDirs = @[]

proc hexOf(value: string): string =
  const Digits = "0123456789abcdef"
  result = newString(value.len * 2)
  for i, ch in value:
    let b = ord(ch)
    result[i * 2] = Digits[b shr 4]
    result[i * 2 + 1] = Digits[b and 15]

proc wrapEnvelope(versionNode: DataNode, payloadNode: DataNode): DataNode =
  dataCompound("object", dataString("VersionedEnvelope[Settings]"),
    dataCompound("field", dataString("version"), versionNode),
    dataCompound("field", dataString("payload"), payloadNode))

proc encodeEnvelope(format: SerializationFormat, versionNode: DataNode,
                    payloadNode: DataNode): string =
  let envelope = wrapEnvelope(versionNode, payloadNode)
  if format == Nif:
    result = encodeDataNodeNif(envelope)
  else:
    result = encodeDataNodeBif(envelope)

proc oldSettingsPayload(format: SerializationFormat, version: int): string =
  let payload = dataCompound("object", dataString("Settings"),
    dataCompound("field", dataString("hp"), dataAtom("12")),
    dataCompound("field", dataString("legacy"), dataString("old-note")))
  encodeEnvelope(format, dataAtom($version), payload)

proc settingsV2Payload(format: SerializationFormat): string =
  let payload = dataCompound("object", dataString("Settings"),
    dataCompound("field", dataString("health"), dataString("5")),
    dataCompound("field", dataString("muted"), dataAtom("true")))
  encodeEnvelope(format, dataAtom("2"), payload)

proc step1to2(payload: DataNode): DataNode =
  discard expectObject(payload, "Settings")
  let hp = findField(payload, "hp")
  discard removeField(payload, "hp")
  discard removeField(payload, "legacy")
  discard addField(payload, "health", dataString(hp.text))
  discard addField(payload, "muted", dataAtom("false"))
  result = payload

proc step2to3(payload: DataNode): DataNode =
  discard expectObject(payload, "Settings")
  discard setObjectTypeName(payload, "SettingsV3")
  result = payload

proc stepBad(payload: DataNode): DataNode =
  raise newException(ValueError, "boom")

proc stepNil(payload: DataNode): DataNode =
  nil

proc registerSettingsV3(registry: SchemaRegistry) =
  discard registerSchema[SettingsV3](registry, "settings", 3, [
    migration(1, step1to2),
    migration(2, step2to3)])

proc bundleWithPayload(format: SerializationFormat, payload: string): SerializedBundle =
  result = SerializedBundle.init(format)
  result.storeSectionPayload("settings", payload)

suite "serialization versioning":
  setup:
    createdDirs = @[]

  teardown:
    cleanupDirs()

  test "golden envelope encoding is stable":
    var bundle = SerializedBundle.init(Nif)
    discard registerSchema[Simple](bundle.schemas(), "simple", 1)
    bundle.add("simple", Simple(volume: 7))
    check bundle.sectionPayload("simple") == "(nifkit\\2Ddata 2 (object \"VersionedEnvelope\\5BtestSerializationVersioning.Simple\\5D\" (field \"version\" 1) (field \"payload\" (object \"Simple\" (field \"volume\" 7)))))"

  test "migrates v1 and v2 payloads to v3 in both formats":
    for format in [Nif, Bif]:
      var bundle = bundleWithPayload(format, oldSettingsPayload(format, 1))
      registerSettingsV3(bundle.schemas())
      check bundle.get("settings", SettingsV3) == SettingsV3(health: "12", muted: false)
      var bundle2 = bundleWithPayload(format, settingsV2Payload(format))
      registerSettingsV3(bundle2.schemas())
      check bundle2.get("settings", SettingsV3) == SettingsV3(health: "5", muted: true)

  test "current payloads round trip through managers in enveloped form":
    for format in [Nif, Bif]:
      var data = newDataManager(format)
      discard registerSchema[Simple](data.schemas(), "simple", 1)
      data.saveSection("simple", Simple(volume: 3))
      check data.loadSection("simple", Simple) == Simple(volume: 3)
      let path = data.stateDirectory() / (hexOf("simple") & extension(format))
      if format == Nif:
        check readFile(path).startsWith("(nifkit\\2Ddata 2 (object \"VersionedEnvelope\\5B")

  test "legacy unenveloped payloads are rejected":
    for format in [Nif, Bif]:
      let raw = encodePayload(format, defaultCodecLimits(),
        SettingsV3(health: "12", muted: false), "test encode")
      var bundle = bundleWithPayload(format, raw)
      discard registerSchema[SettingsV3](bundle.schemas(), "settings", 1)
      try:
        discard bundle.get("settings", SettingsV3)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.MissingVersion
        check error.section == "settings"
        check error.schemaType == "SettingsV3"

  test "newer versions are rejected with stored and current versions":
    for format in [Nif, Bif]:
      var bundle = bundleWithPayload(format, oldSettingsPayload(format, 99))
      registerSettingsV3(bundle.schemas())
      try:
        discard bundle.get("settings", SettingsV3)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.UnsupportedVersion
        check error.storedVersion == 99
        check error.currentVersion == 3
        check formatSerializationError(error).contains("stored version 99")
        check formatSerializationError(error).contains("current version 3")

  test "registration is strict":
    let registry = newSchemaRegistry()
    try:
      discard registerSchema[Simple](registry, "simple", 0)
      fail()
    except SerializationError as error:
      check error.kindOf == SerializationErrorKind.InvalidSchema
    try:
      discard registerSchema[Simple](registry, "simple", 2, [migration(2, step1to2)])
      fail()
    except SerializationError as error:
      check error.kindOf == SerializationErrorKind.InvalidSchema
    try:
      discard registerSchema[Simple](registry, "simple", 3,
        [migration(1, step1to2), migration(1, step1to2)])
      fail()
    except SerializationError as error:
      check error.kindOf == SerializationErrorKind.InvalidSchema
    discard registerSchema[Simple](registry, "simple", 1)
    try:
      discard registerSchema[Simple](registry, "simple", 1)
      fail()
    except SerializationError as error:
      check error.kindOf == SerializationErrorKind.InvalidSchema
    let gapped = newSchemaRegistry()
    discard registerSchema[SettingsV3](gapped, "settings", 3,
      [migration(1, step1to2)])
    try:
      discard findSchema[SettingsV3](gapped, "settings")
      fail()
    except SerializationError as error:
      check error.kindOf == SerializationErrorKind.MissingMigration
      check error.migrationFrom == 2

  test "registration overloads derive section names":
    check derivedSectionName[Simple]() == "simple"
    check derivedSectionName[AccountId]() == "accountId"
    check derivedSectionName[SettingsV3]() == "settingsV3"
    for format in [Nif, Bif]:
      var data = newDataManager(format)
      discard registerSchema[Simple](data, 1)
      check hasSchema[Simple](data.schemas(), "simple")
      data.saveSection("simple", Simple(volume: 9))
      check data.loadSection("simple", Simple) == Simple(volume: 9)
      var bundle = SerializedBundle.init(format)
      discard registerSchema[Simple](bundle, 1)
      bundle.add("simple", Simple(volume: 4))
      check bundle.get("simple", Simple) == Simple(volume: 4)
      var explicit = newDataManager(format)
      discard registerSchema[Simple](explicit, "custom", 1)
      explicit.saveSection("custom", Simple(volume: 5))
      check explicit.loadSection("custom", Simple).volume == 5
    let registry = newSchemaRegistry()
    discard registerSchema[Simple](registry, 1)
    check hasSchema[Simple](registry, "simple")
    var profiles = GameProfileManager.init(uniqueAppId(), Nif)
    track(profiles.applicationId())
    discard registerSchema[Simple](profiles, 1)
    let profile = profiles.createProfile("Alice")
    discard profiles.saveSection(profile, "simple", Simple(volume: 6))
    check profiles.loadSection(profile, "simple", Simple).volume == 6

  test "unregistered sections cannot be saved loaded or bundled":
    for format in [Nif, Bif]:
      var data = newDataManager(format)
      try:
        data.saveSection("simple", Simple(volume: 1))
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.UnregisteredSchema
        check error.section == "simple"
      var bundle = SerializedBundle.init(format)
      try:
        bundle.add("simple", Simple(volume: 1))
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.UnregisteredSchema
      discard registerSchema[Simple](data.schemas(), "simple", 1)
      data.saveSection("simple", Simple(volume: 1))
      var fresh = newDataManager(format)
      discard fresh.schemas()
      try:
        discard data.loadSection("missing", Simple)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.SectionNotFound

  test "migration failures carry step context":
    for format in [Nif, Bif]:
      var bundle = bundleWithPayload(format, oldSettingsPayload(format, 1))
      discard registerSchema[SettingsV3](bundle.schemas(), "settings", 2,
        [migration(1, stepBad)])
      try:
        discard bundle.get("settings", SettingsV3)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.MigrationFailed
        check error.migrationFrom == 1
        check error.storedVersion == 1
        check error.currentVersion == 2
        check error.section == "settings"
        check error.msg.contains("boom")
        check formatSerializationError(error).contains("migration 1->2 failed")
      var bundle2 = bundleWithPayload(format, oldSettingsPayload(format, 1))
      discard registerSchema[SettingsV3](bundle2.schemas(), "settings", 2,
        [migration(1, stepNil)])
      try:
        discard bundle2.get("settings", SettingsV3)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.MigrationFailed
        check error.migrationFrom == 1

  test "malformed envelopes are rejected":
    for format in [Nif, Bif]:
      let payload = dataCompound("object", dataString("Settings"),
        dataCompound("field", dataString("hp"), dataAtom("12")))
      var bundle = bundleWithPayload(format,
        encodeEnvelope(format, dataString("one"), payload))
      registerSettingsV3(bundle.schemas())
      try:
        discard bundle.get("settings", SettingsV3)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.InvalidEnvelope
      var bundle2 = bundleWithPayload(format,
        encodeEnvelope(format, dataAtom("0"), payload))
      registerSettingsV3(bundle2.schemas())
      try:
        discard bundle2.get("settings", SettingsV3)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.InvalidEnvelope
      let noPayload = dataCompound("object", dataString("VersionedEnvelope[Settings]"),
        dataCompound("field", dataString("version"), dataAtom("1")))
      var bundle3 = SerializedBundle.init(format)
      bundle3.storeSectionPayload("settings",
        if format == Nif: encodeDataNodeNif(noPayload) else: encodeDataNodeBif(noPayload))
      registerSettingsV3(bundle3.schemas())
      try:
        discard bundle3.get("settings", SettingsV3)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.InvalidEnvelope

  test "managers migrate old sections in memory without rewriting files":
    for format in [Nif, Bif]:
      var data = newDataManager(format)
      registerSettingsV3(data.schemas())
      let path = data.stateDirectory() / (hexOf("settings") & extension(format))
      writeFile(path, oldSettingsPayload(format, 1))
      let before = readFile(path)
      check data.loadSection("settings", SettingsV3) ==
        SettingsV3(health: "12", muted: false)
      check readFile(path) == before
      let bundle = data.loadAll()
      check bundle.get("settings", SettingsV3) ==
        SettingsV3(health: "12", muted: false)
      check readFile(path) == before

  test "profile sections migrate and legacy metadata is rejected":
    for format in [Nif, Bif]:
      var profiles = GameProfileManager.init(uniqueAppId(), format)
      track(profiles.applicationId())
      registerSettingsV3(profiles.schemas())
      let profile = profiles.createProfile("Alice")
      let sectionFile = profiles.profilesDirectory() / hexOf("Alice") /
        (hexOf("settings") & extension(format))
      writeFile(sectionFile, oldSettingsPayload(format, 1))
      check profiles.loadSection(profile, "settings", SettingsV3) ==
        SettingsV3(health: "12", muted: false)
      let metadataFile = profiles.profilesDirectory() / hexOf("Alice") /
        ("profile" & extension(format))
      writeFile(metadataFile, encodePayload(format, defaultCodecLimits(),
        ("legacy", 1), "test encode"))
      try:
        discard profiles.loadProfile("Alice")
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.MissingVersion
        check error.profileName == "Alice"

  test "decode failures keep codec details and context":
    for format in [Nif, Bif]:
      var data = newDataManager(format)
      discard registerSchema[Simple](data.schemas(), "simple", 1)
      data.saveSection("simple", Simple(volume: 1))
      let path = data.stateDirectory() / (hexOf("simple") & extension(format))
      writeFile(path, "garbage-truncated")
      try:
        discard data.loadSection("simple", Simple)
        fail()
      except SerializationError as error:
        check error.kindOf == SerializationErrorKind.DecodeFailed
        check error.section == "simple"
        check error.filePath == path
        check error.hasCodecKind
        check error.codecKind == nkeMalformedInput
        check formatSerializationError(error).contains("section 'simple'")
        check formatSerializationError(error).contains("codec: nkeMalformedInput")
