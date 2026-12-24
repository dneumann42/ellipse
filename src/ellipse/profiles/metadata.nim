import std/[os, times]
import ../serialization/[codec, files, schema]
import ./[errors, paths, types]

type
  StoredProfile = object
    name: string
    createdAt, savedAt, lastLoadedAt: int64

const
  MetadataSection = "profile"

proc ensureMetadataSchema(registry: SchemaRegistry) {.raises: [SerializationError].} =
  if not hasSchema[StoredProfile](registry, MetadataSection):
    discard registerSchema[StoredProfile](registry, MetadataSection, 1)

proc toStored(profile: GameProfile): StoredProfile {.raises: [].} =
  StoredProfile(name: profile.name,
    createdAt: profile.createdAt.toTime.toUnix,
    savedAt: profile.savedAt.toTime.toUnix,
    lastLoadedAt: profile.lastLoadedAt.toTime.toUnix)

proc fromStored(stored: StoredProfile): GameProfile {.raises: [].} =
  GameProfile(name: stored.name,
    createdAt: fromUnix(stored.createdAt).utc,
    savedAt: fromUnix(stored.savedAt).utc,
    lastLoadedAt: fromUnix(stored.lastLoadedAt).utc)

proc writeMetadata*(self: GameProfileManager, profile: GameProfile) {.raises: [GameProfileError].} =
  ensureMetadataSchema(self.schemas())
  let schema = findSchema[StoredProfile](self.schemas(), MetadataSection)
  let path = self.metadataPath(profile.name)
  var encoded: string
  try:
    encoded = encodeVersioned(self.format(), self.codecLimits(),
      toStored(profile), schema.currentVersion, MetadataSection, schema.typeName,
      "Failed to encode metadata for profile '" & profile.name & "'")
  except SerializationError as error:
    raise annotate(error, section = MetadataSection,
      profileName = profile.name, filePath = path)
  try:
    writeFileAtomic(path, encoded)
  except SerializationError as error:
    raise annotate(error, section = MetadataSection, profileName = profile.name)

proc readMetadata*(self: GameProfileManager, profileName: string): GameProfile {.raises: [GameProfileError].} =
  let path = self.metadataPath(profileName)
  if not fileExists(path):
    var error = newSerializationError(SerializationErrorKind.SectionNotFound,
      "Profile '" & profileName & "' does not exist: '" & path & "'")
    error.section = MetadataSection
    error.profileName = profileName
    error.filePath = path
    raise error
  ensureMetadataSchema(self.schemas())
  let schema = findSchema[StoredProfile](self.schemas(), MetadataSection)
  var source: string
  try:
    source = readWrapped(path, "Failed to read metadata for profile '" & profileName & "'")
  except SerializationError as error:
    raise annotate(error, section = MetadataSection, profileName = profileName)
  var stored: StoredProfile
  try:
    stored = decodeVersioned(self.format(), self.codecLimits(),
      self.codecOptions(), source, StoredProfile,
      "Failed to decode metadata for profile '" & profileName & "' at '" & path & "'",
      MetadataSection, schema)
  except SerializationError as error:
    raise annotate(error, section = MetadataSection,
      profileName = profileName, filePath = path)
  if stored.name != profileName:
    var error = newSerializationError(SerializationErrorKind.DecodeFailed,
      "Stored profile name '" & stored.name &
        "' does not match profile '" & profileName & "' at '" & path & "'")
    error.section = MetadataSection
    error.profileName = profileName
    error.filePath = path
    error.schemaType = schema.typeName
    raise error
  result = fromStored(stored)
