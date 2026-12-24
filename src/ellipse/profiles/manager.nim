import std/os
import nifkit
import ../serialization/[files, names]
import ./[errors, metadata, paths, types]

proc loadProfiles*(self: var GameProfileManager) {.raises: [GameProfileError].} =
  let dir = self.profilesDirectory()
  var profiles: seq[GameProfile] = @[]
  if dirExists(dir):
    let metadataName = ProfileBasename & extension(self.format())
    try:
      for kind, path in walkDir(dir):
        if kind notin {pcDir, pcLinkToDir}:
          continue
        let metadata = path / metadataName
        if not fileExists(metadata):
          continue
        let encoded = extractFileName(path)
        var decoded: string
        try:
          decoded = decodeSegment(encoded)
        except SerializationError as error:
          var wrapped = newSerializationError(SerializationErrorKind.InvalidName,
            "Invalid profile directory '" & path & "': " & error.msg)
          wrapped.filePath = path
          wrapped.cause = error.msg
          raise wrapped
        let profile = self.readMetadata(decoded)
        if profile.name != decoded:
          var error = newSerializationError(SerializationErrorKind.DecodeFailed,
            "Stored profile name '" & profile.name &
              "' does not match profile directory '" & path & "'")
          error.profileName = decoded
          error.filePath = path
          raise error
        profiles.add(profile)
    except GameProfileError:
      raise
    except CatchableError as error:
      var wrapped = newSerializationError(SerializationErrorKind.IoFailed,
        "Failed to list profiles in '" & dir & "': " & error.msg)
      wrapped.filePath = dir
      wrapped.cause = error.msg
      raise wrapped
  sortProfiles(profiles)
  self.replaceCachedProfiles(profiles)

proc init*(T: typedesc[GameProfileManager], applicationId: string,
           format = Nif, limits = defaultCodecLimits(),
           options = defaultTypedCodecOptions(),
           schemas: SchemaRegistry = nil): GameProfileManager {.raises: [GameProfileError].} =
  discard encodeSegment(applicationId)
  result = newGameProfileManager(applicationId, format, limits, options, schemas)
  ensureDirectory(result.profilesDirectory())
  result.loadProfiles()

proc profileExists*(self: GameProfileManager, profileName: string): bool {.raises: [].} =
  try:
    result = fileExists(self.metadataPath(profileName))
  except CatchableError:
    result = false

proc createProfile*(self: var GameProfileManager, name: string): GameProfile {.raises: [GameProfileError].} =
  let dir = self.profileDir(name)
  let metadata = self.metadataPath(name)
  if fileExists(metadata):
    var error = newSerializationError(SerializationErrorKind.AlreadyExists,
      "Profile '" & name & "' already exists: '" & metadata & "'")
    error.profileName = name
    error.filePath = metadata
    raise error
  let stamp = nowUtc()
  result = GameProfile(name: name, createdAt: stamp, savedAt: stamp, lastLoadedAt: stamp)
  ensureDirectory(self.profilesDirectory())
  ensureDirectory(dir)
  self.writeMetadata(result)
  self.syncCache(result)

proc loadProfile*(self: var GameProfileManager, name: string): GameProfile {.raises: [GameProfileError].} =
  result = self.readMetadata(name)
  result.lastLoadedAt = nowUtc()
  self.writeMetadata(result)
  self.syncCache(result)

proc deleteProfile*(self: var GameProfileManager, name: string) {.raises: [GameProfileError].} =
  let metadata = self.metadataPath(name)
  if not fileExists(metadata):
    var error = newSerializationError(SerializationErrorKind.SectionNotFound,
      "Profile '" & name & "' does not exist: '" & metadata & "'")
    error.profileName = name
    error.filePath = metadata
    raise error
  let dir = self.profileDir(name)
  try:
    removeDir(dir)
  except CatchableError as error:
    var wrapped = newSerializationError(SerializationErrorKind.IoFailed,
      "Failed to delete profile '" & name & "' at '" & dir & "': " & error.msg)
    wrapped.profileName = name
    wrapped.filePath = dir
    wrapped.cause = error.msg
    raise wrapped
  self.removeCached(name)
