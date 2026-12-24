import std/os
import ./[errors, names]

proc applicationDirectory*(applicationId: string): string {.raises: [SerializationError].} =
  try:
    result = getDataDir() / encodeSegment(applicationId)
  except SerializationError:
    raise
  except CatchableError as error:
    var wrapped = newSerializationError(SerializationErrorKind.IoFailed,
      "Failed to derive application directory for application '" & applicationId & "': " & error.msg)
    wrapped.cause = error.msg
    raise wrapped
