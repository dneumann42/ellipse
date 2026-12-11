import std/os
import ../serialization/files
import ../serialization/names
import ../serialization/paths as serializationPaths
import ./[errors, types]

export serializationPaths.applicationDirectory

const
  profilesDirectoryName* = "profiles"
  profileBasename* = "profile"

proc profilesDirectory*(self: GameProfileManager): string {.raises: [GameProfileError].} =
  try:
    result = serializationPaths.applicationDirectory(self.applicationId()) /
      profilesDirectoryName
  except GameProfileError:
    raise
  except CatchableError as error:
    var wrapped = newSerializationError(seIoFailed,
      "Failed to derive profiles directory for application '" &
        self.applicationId() & "': " & error.msg)
    wrapped.cause = error.msg
    raise wrapped

proc profileDir*(self: GameProfileManager, profileName: string): string {.raises: [GameProfileError].} =
  self.profilesDirectory() / encodeSegment(profileName)

proc metadataPath*(self: GameProfileManager, profileName: string): string {.raises: [GameProfileError].} =
  self.profileDir(profileName) / (profileBasename & extension(self.format()))

proc sectionPath*(self: GameProfileManager, profileName: string, section: string): string {.raises: [GameProfileError].} =
  self.profileDir(profileName) / (encodeSegment(section) & extension(self.format()))

proc sectionFiles*(self: GameProfileManager, profileName: string): seq[tuple[section: string, path: string]] {.raises: [GameProfileError].} =
  let dir = self.profileDir(profileName)
  if not dirExists(dir):
    var error = newSerializationError(seSectionNotFound,
      "Profile '" & profileName & "' does not exist: '" & dir & "'")
    error.profileName = profileName
    error.filePath = dir
    raise error
  result = listSectionFiles(dir, self.format(),
    profileBasename & extension(self.format()))
