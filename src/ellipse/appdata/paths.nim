import std/os
import ../serialization/errors
import ../serialization/files
import ../serialization/names
import ../serialization/paths as serializationPaths
import ./types

export serializationPaths.applicationDirectory

const
  StateDirectoryName* = "state"

proc stateDirectory*(self: ApplicationDataManager): string {.raises: [SerializationError].} =
  try:
    result = serializationPaths.applicationDirectory(self.applicationId()) /
      StateDirectoryName
  except SerializationError:
    raise
  except CatchableError as error:
    var wrapped = newSerializationError(SerializationErrorKind.IoFailed,
      "Failed to derive state directory for application '" &
        self.applicationId() & "': " & error.msg)
    wrapped.cause = error.msg
    raise wrapped

proc sectionPath*(self: ApplicationDataManager, section: string): string {.raises: [SerializationError].} =
  self.stateDirectory() / (encodeSegment(section) & extension(self.format()))

proc sectionFiles*(self: ApplicationDataManager): seq[tuple[section: string, path: string]] {.raises: [SerializationError].} =
  listSectionFiles(self.stateDirectory(), self.format())
