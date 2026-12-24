import std/[algorithm, os, tables]
import ../serialization/[codec, files, names, schema]
import ./[errors, metadata, paths, types]

proc sectionNotFound(profileName: string, section: string, path: string): ref SerializationError =
  result = newSerializationError(SerializationErrorKind.SectionNotFound,
    "Section '" & section & "' does not exist for profile '" & profileName & "': '" & path & "'")
  result.section = section
  result.profileName = profileName
  result.filePath = path

proc registerSchema*[T](self: GameProfileManager, section: string,
                        currentVersion: int,
                        migrations: openArray[Migration] = @[]): SchemaDef {.raises: [SerializationError].} =
  schema.registerSchema[T](self.schemas(), section, currentVersion, migrations)

proc registerSchema*[T](self: GameProfileManager, currentVersion: int,
                        migrations: openArray[Migration] = @[]): SchemaDef {.raises: [SerializationError].} =
  schema.registerSchema[T](self.schemas(), currentVersion, migrations)

proc saveSection*[T](self: var GameProfileManager, profile: GameProfile,
                     section: string, value: T): GameProfile {.discardable, raises: [GameProfileError].} =
  let path = self.sectionPath(profile.name, section)
  let schema = findSchema[T](self.schemas(), section)
  var payload: string
  try:
    payload = encodeVersioned(self.format(), self.codecLimits(), value,
      schema.currentVersion, section, schema.typeName,
      "Failed to encode section '" & section & "' for profile '" & profile.name & "'")
  except SerializationError as error:
    raise annotate(error, profileName = profile.name, filePath = path)
  result = self.readMetadata(profile.name)
  writeFileAtomic(path, payload)
  result.savedAt = nowUtc()
  self.writeMetadata(result)
  self.syncCache(result)

proc loadSection*[T](self: GameProfileManager, profile: GameProfile,
                     section: string, _: typedesc[T]): T {.raises: [GameProfileError].} =
  let path = self.sectionPath(profile.name, section)
  if not fileExists(path):
    raise sectionNotFound(profile.name, section, path)
  let schema = findSchema[T](self.schemas(), section)
  var source: string
  try:
    source = readWrapped(path, "Failed to read section '" & section &
      "' for profile '" & profile.name & "'")
  except SerializationError as error:
    raise annotate(error, section = section, profileName = profile.name)
  try:
    result = decodeVersioned[T](self.format(), self.codecLimits(),
      self.codecOptions(), source, T,
      "Failed to decode section '" & section & "' for profile '" & profile.name &
      "' at '" & path & "'", section, schema)
  except SerializationError as error:
    raise annotate(error, section = section, profileName = profile.name, filePath = path)

proc hasSection*(self: GameProfileManager, profile: GameProfile, section: string): bool {.raises: [GameProfileError].} =
  try:
    result = fileExists(self.sectionPath(profile.name, section))
  except GameProfileError:
    raise
  except CatchableError as error:
    var wrapped = newSerializationError(SerializationErrorKind.IoFailed,
      "Failed to check section '" & section & "' for profile '" &
        profile.name & "': " & error.msg)
    wrapped.section = section
    wrapped.profileName = profile.name
    wrapped.cause = error.msg
    raise wrapped

proc deleteSection*(self: var GameProfileManager, profile: GameProfile,
                    section: string): GameProfile {.discardable, raises: [GameProfileError].} =
  let path = self.sectionPath(profile.name, section)
  if not fileExists(path):
    raise sectionNotFound(profile.name, section, path)
  result = self.readMetadata(profile.name)
  try:
    removeFile(path)
  except CatchableError as error:
    var wrapped = newSerializationError(SerializationErrorKind.IoFailed,
      "Failed to delete section '" & section & "' for profile '" &
        profile.name & "' at '" & path & "': " & error.msg)
    wrapped.section = section
    wrapped.profileName = profile.name
    wrapped.filePath = path
    wrapped.cause = error.msg
    raise wrapped
  result.savedAt = nowUtc()
  self.writeMetadata(result)
  self.syncCache(result)

proc sections*(self: GameProfileManager, profile: GameProfile): seq[string] {.raises: [GameProfileError].} =
  for entry in self.sectionFiles(profile.name):
    result.add(entry.section)
  sort(result)

proc loadAll*(self: GameProfileManager, profile: GameProfile): ProfileData {.raises: [GameProfileError].} =
  result = newSerializedBundle(self.format(), self.schemas(),
    self.codecLimits(), self.codecOptions())
  for entry in self.sectionFiles(profile.name):
    var source: string
    try:
      source = readWrapped(entry.path,
        "Failed to read section '" & entry.section & "' for profile '" & profile.name & "'")
    except SerializationError as error:
      raise annotate(error, section = entry.section, profileName = profile.name)
    result.storeSectionPayload(entry.section, source)

proc saveAll*(self: var GameProfileManager, profile: GameProfile,
              data: ProfileData): GameProfile {.discardable, raises: [GameProfileError].} =
  if data.format() != self.format():
    var error = newSerializationError(SerializationErrorKind.FormatMismatch,
      "Profile data format does not match manager format for profile '" &
        profile.name & "'")
    error.profileName = profile.name
    raise error
  let payloads = data.sectionPayloads()
  for section in payloads.keys:
    discard encodeSegment(section)
  result = self.readMetadata(profile.name)
  for section, payload in payloads.pairs:
    try:
      writeFileAtomic(self.sectionPath(profile.name, section), payload)
    except SerializationError as error:
      raise annotate(error, section = section, profileName = profile.name)
  result.savedAt = nowUtc()
  self.writeMetadata(result)
  self.syncCache(result)
