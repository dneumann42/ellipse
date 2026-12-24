import std/[algorithm, os, tables]
import ../serialization/[codec, errors, files, names, schema]
import ./[paths, types]

proc sectionNotFound(section: string, path: string): ref SerializationError =
  result = newSerializationError(SerializationErrorKind.SectionNotFound,
    "Section '" & section & "' does not exist: '" & path & "'")
  result.section = section
  result.filePath = path

proc registerSchema*[T](self: ApplicationDataManager, section: string,
                        currentVersion: int,
                        migrations: openArray[Migration] = @[]): SchemaDef {.raises: [SerializationError].} =
  schema.registerSchema[T](self.schemas(), section, currentVersion, migrations)

proc registerSchema*[T](self: ApplicationDataManager, currentVersion: int,
                        migrations: openArray[Migration] = @[]): SchemaDef {.raises: [SerializationError].} =
  schema.registerSchema[T](self.schemas(), currentVersion, migrations)

proc saveSection*[T](self: ApplicationDataManager, section: string, value: T) {.raises: [SerializationError].} =
  let path = self.sectionPath(section)
  let schema = findSchema[T](self.schemas(), section)
  var payload: string
  try:
    payload = encodeVersioned(self.format(), self.codecLimits(), value,
      schema.currentVersion, section, schema.typeName,
      "Failed to encode section '" & section & "'")
  except SerializationError as error:
    raise annotate(error, filePath = path)
  writeFileAtomic(path, payload)

proc loadSection*[T](self: ApplicationDataManager, section: string,
                     _: typedesc[T]): T {.raises: [SerializationError].} =
  let path = self.sectionPath(section)
  if not fileExists(path):
    raise sectionNotFound(section, path)
  let schema = findSchema[T](self.schemas(), section)
  var source: string
  try:
    source = readWrapped(path, "Failed to read section '" & section & "'")
  except SerializationError as error:
    raise annotate(error, section = section)
  try:
    result = decodeVersioned[T](self.format(), self.codecLimits(),
      self.codecOptions(), source, T,
      "Failed to decode section '" & section & "' at '" & path & "'",
      section, schema)
  except SerializationError as error:
    raise annotate(error, section = section, filePath = path)

proc hasSection*(self: ApplicationDataManager, section: string): bool {.raises: [SerializationError].} =
  try:
    result = fileExists(self.sectionPath(section))
  except SerializationError:
    raise
  except CatchableError as error:
    var wrapped = newSerializationError(SerializationErrorKind.IoFailed,
      "Failed to check section '" & section & "': " & error.msg)
    wrapped.section = section
    wrapped.cause = error.msg
    raise wrapped

proc deleteSection*(self: ApplicationDataManager, section: string) {.raises: [SerializationError].} =
  let path = self.sectionPath(section)
  if not fileExists(path):
    raise sectionNotFound(section, path)
  try:
    removeFile(path)
  except CatchableError as error:
    var wrapped = newSerializationError(SerializationErrorKind.IoFailed,
      "Failed to delete section '" & section & "' at '" & path & "': " & error.msg)
    wrapped.section = section
    wrapped.filePath = path
    wrapped.cause = error.msg
    raise wrapped

proc sections*(self: ApplicationDataManager): seq[string] {.raises: [SerializationError].} =
  for entry in self.sectionFiles():
    result.add(entry.section)
  sort(result)

proc loadAll*(self: ApplicationDataManager): SerializedBundle {.raises: [SerializationError].} =
  result = newSerializedBundle(self.format(), self.schemas(),
    self.codecLimits(), self.codecOptions())
  for entry in self.sectionFiles():
    var source: string
    try:
      source = readWrapped(entry.path,
        "Failed to read section '" & entry.section & "'")
    except SerializationError as error:
      raise annotate(error, section = entry.section)
    result.storeSectionPayload(entry.section, source)

proc saveAll*(self: ApplicationDataManager, data: SerializedBundle) {.raises: [SerializationError].} =
  if data.format() != self.format():
    raise newSerializationError(SerializationErrorKind.FormatMismatch,
      "Bundle format does not match application data format")
  let payloads = data.sectionPayloads()
  for section in payloads.keys:
    discard encodeSegment(section)
  for section, payload in payloads.pairs:
    try:
      writeFileAtomic(self.sectionPath(section), payload)
    except SerializationError as error:
      raise annotate(error, section = section)
