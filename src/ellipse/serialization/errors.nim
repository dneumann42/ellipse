import std/strutils
import nifkit

type
  SerializationErrorKind* = enum
    seUnknown
    seInvalidName
    seInvalidSchema
    seUnregisteredSchema
    seMissingVersion
    seInvalidEnvelope
    seUnsupportedVersion
    seMissingMigration
    seMigrationFailed
    seSectionNotFound
    seFormatMismatch
    seAlreadyExists
    seEncodeFailed
    seDecodeFailed
    seIoFailed

  SerializationError* = object of CatchableError
    section*: string
    profileName*: string
    filePath*: string
    schemaType*: string
    storedVersion*: int
    currentVersion*: int
    migrationFrom*: int
    codecKind*: NifKitErrorKind
    hasCodecKind*: bool
    codecPath*: string
    codecOffset*: int
    cause*: string
    case
    of Unknown:
      discard
    of InvalidName:
      discard
    of InvalidSchema:
      discard
    of UnregisteredSchema:
      discard
    of MissingVersion:
      discard
    of InvalidEnvelope:
      discard
    of UnsupportedVersion:
      discard
    of MissingMigration:
      discard
    of MigrationFailed:
      discard
    of SectionNotFound:
      discard
    of FormatMismatch:
      discard
    of AlreadyExists:
      discard
    of EncodeFailed:
      discard
    of DecodeFailed:
      discard
    of IoFailed:
      discard

proc newSerializationError*(kind: SerializationErrorKind, message: string): ref SerializationError =
  case kind:
  of seUnknown:
    new(result)
    result[] = Unknown()
  of seInvalidName:
    new(result)
    result[] = InvalidName()
  of seInvalidSchema:
    new(result)
    result[] = InvalidSchema()
  of seUnregisteredSchema:
    new(result)
    result[] = UnregisteredSchema()
  of seMissingVersion:
    new(result)
    result[] = MissingVersion()
  of seInvalidEnvelope:
    new(result)
    result[] = InvalidEnvelope()
  of seUnsupportedVersion:
    new(result)
    result[] = UnsupportedVersion()
  of seMissingMigration:
    new(result)
    result[] = MissingMigration()
  of seMigrationFailed:
    new(result)
    result[] = MigrationFailed()
  of seSectionNotFound:
    new(result)
    result[] = SectionNotFound()
  of seFormatMismatch:
    new(result)
    result[] = FormatMismatch()
  of seAlreadyExists:
    new(result)
    result[] = AlreadyExists()
  of seEncodeFailed:
    new(result)
    result[] = EncodeFailed()
  of seDecodeFailed:
    new(result)
    result[] = DecodeFailed()
  of seIoFailed:
    new(result)
    result[] = IoFailed()
  result.msg = message
  result.cause = message

proc kindOf*(e: ref SerializationError): SerializationErrorKind =
  case e:
  of Unknown: result = seUnknown
  of InvalidName: result = seInvalidName
  of InvalidSchema: result = seInvalidSchema
  of UnregisteredSchema: result = seUnregisteredSchema
  of MissingVersion: result = seMissingVersion
  of InvalidEnvelope: result = seInvalidEnvelope
  of UnsupportedVersion: result = seUnsupportedVersion
  of MissingMigration: result = seMissingMigration
  of MigrationFailed: result = seMigrationFailed
  of SectionNotFound: result = seSectionNotFound
  of FormatMismatch: result = seFormatMismatch
  of AlreadyExists: result = seAlreadyExists
  of EncodeFailed: result = seEncodeFailed
  of DecodeFailed: result = seDecodeFailed
  of IoFailed: result = seIoFailed

proc failSerialization*(kind: SerializationErrorKind, message: string) {.noreturn, raises: [SerializationError].} =
  raise newSerializationError(kind, message)

proc failSerialization*(message: string) {.noreturn, raises: [SerializationError].} =
  failSerialization(seUnknown, message)

proc serializationErrorFromCodec*(kind: SerializationErrorKind, message: string, cause: ref NifKitError): ref SerializationError =
  result = newSerializationError(kind, message)
  result.cause = cause.msg
  result.codecKind = cause.kind
  result.hasCodecKind = true
  result.codecPath = cause.path
  result.codecOffset = cause.offset

proc serializationErrorFromCodec*(kind: SerializationErrorKind, message: string, cause: ref Exception): ref SerializationError =
  result = newSerializationError(kind, message)
  result.cause = cause.msg

proc annotate*(e: ref SerializationError, section = "", profileName = "", filePath = "",
               schemaType = "", storedVersion = 0, currentVersion = 0,
               migrationFrom = 0): ref SerializationError =
  result = e
  if result.section.len == 0:
    result.section = section
  if result.profileName.len == 0:
    result.profileName = profileName
  if result.filePath.len == 0:
    result.filePath = filePath
  if result.schemaType.len == 0:
    result.schemaType = schemaType
  if result.storedVersion == 0 and storedVersion != 0:
    result.storedVersion = storedVersion
  if result.currentVersion == 0 and currentVersion != 0:
    result.currentVersion = currentVersion
  if result.migrationFrom == 0 and migrationFrom != 0:
    result.migrationFrom = migrationFrom

proc formatSerializationError*(e: ref SerializationError): string =
  var parts: seq[string] = @[]
  if e.section.len > 0:
    parts.add("section '" & e.section & "'")
  if e.profileName.len > 0:
    parts.add("for profile '" & e.profileName & "'")
  if e.filePath.len > 0:
    parts.add("at '" & e.filePath & "'")
  if parts.len > 0:
    result = parts.join(" ") & ": " & e.msg
  else:
    result = e.msg
  var detail: seq[string] = @[]
  if e.schemaType.len > 0:
    detail.add("schema " & e.schemaType)
  if e.storedVersion > 0 and e.currentVersion > 0:
    detail.add("stored version " & $e.storedVersion)
    detail.add("current version " & $e.currentVersion)
  elif e.storedVersion > 0:
    detail.add("stored version " & $e.storedVersion)
  elif e.currentVersion > 0:
    detail.add("current version " & $e.currentVersion)
  if detail.len > 0:
    result.add("\n  " & detail.join(", "))
  case e:
  of MigrationFailed:
    if e.migrationFrom > 0:
      result.add("\n  migration " & $e.migrationFrom & "->" & $(e.migrationFrom + 1) & " failed")
  of MissingMigration:
    if e.migrationFrom > 0:
      result.add("\n  missing migration " & $e.migrationFrom & "->" & $(e.migrationFrom + 1))
  else:
    discard
  if e.hasCodecKind:
    result.add("\n  codec: " & $e.codecKind & " at " & e.codecPath & " (offset " & $e.codecOffset & ")")
    if e.cause.len > 0 and e.cause != e.msg:
      result.add(": " & e.cause)
