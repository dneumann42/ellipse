import typetraits
import ./[codec, errors, names, schema, types]

proc init*(T: typedesc[SerializedBundle], format = Nif): SerializedBundle {.raises: [].} =
  newSerializedBundle(format)

proc registerSchema*[T](data: SerializedBundle, section: string,
                        currentVersion: int,
                        migrations: openArray[Migration] = @[]): SchemaDef {.raises: [SerializationError].} =
  schema.registerSchema[T](data.schemas(), section, currentVersion, migrations)

proc registerSchema*[T](data: SerializedBundle, currentVersion: int,
                        migrations: openArray[Migration] = @[]): SchemaDef {.raises: [SerializationError].} =
  schema.registerSchema[T](data.schemas(), currentVersion, migrations)

proc add*[T](data: var SerializedBundle, section: string, value: T) {.raises: [SerializationError].} =
  discard encodeSegment(section)
  let schema = findSchema[T](data.schemas(), section)
  let payload = encodeVersioned(data.format(), data.codecLimits(), value,
    schema.currentVersion, section, schema.typeName,
    "Failed to encode section '" & section & "'")
  data.storeSectionPayload(section, payload)

proc get*[T](data: SerializedBundle, section: string, _: typedesc[T]): T {.raises: [SerializationError].} =
  if not data.hasSectionPayload(section):
    var error = newSerializationError(SerializationErrorKind.SectionNotFound,
      "Section '" & section & "' does not exist")
    error.section = section
    error.schemaType = name(T)
    raise error
  let schema = findSchema[T](data.schemas(), section)
  result = decodeVersioned[T](data.format(), data.codecLimits(), data.codecOptions(),
    data.sectionPayload(section), T, "Failed to decode section '" & section & "'",
    section, schema)

proc hasSection*(data: SerializedBundle, section: string): bool {.raises: [].} =
  data.hasSectionPayload(section)

proc sectionNames*(data: SerializedBundle): seq[string] {.raises: [].} =
  data.storedSectionNames()

proc removeSection*(data: var SerializedBundle, section: string) {.raises: [].} =
  data.deleteSectionPayload(section)
