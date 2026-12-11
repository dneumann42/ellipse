import std/[algorithm, tables]
import nifkit

type
  SerializationFormat* = enum
    Nif, Bif

  MigrationStep* = proc(payload: DataNode): DataNode

  Migration* = object
    fromVersion*: int
    step*: MigrationStep

  SchemaKey* = tuple[section: string, typeName: string]

  SchemaDef* = object
    section*: string
    typeName*: string
    currentVersion*: int
    steps*: Table[int, MigrationStep]

  SchemaRegistry* = ref object
    schemas*: Table[SchemaKey, SchemaDef]

  SerializedBundle* = object
    payloadFormat: SerializationFormat
    sections: Table[string, string]
    schemas: SchemaRegistry
    limits: CodecLimits
    options: TypedCodecOptions

proc newSchemaRegistry*(): SchemaRegistry =
  SchemaRegistry(schemas: initTable[SchemaKey, SchemaDef]())

proc schemas*(data: SerializedBundle): SchemaRegistry {.raises: [].} =
  data.schemas

proc codecLimits*(data: SerializedBundle): CodecLimits {.raises: [].} =
  data.limits

proc codecOptions*(data: SerializedBundle): TypedCodecOptions {.raises: [].} =
  data.options

func extension*(format: SerializationFormat): string =
  case format
  of Nif: ".nif"
  of Bif: ".bif"

proc format*(data: SerializedBundle): SerializationFormat {.raises: [].} =
  data.payloadFormat

proc newSerializedBundle*(format: SerializationFormat,
                          schemas: SchemaRegistry = nil,
                          limits = defaultCodecLimits(),
                          options = defaultTypedCodecOptions()): SerializedBundle =
  result = SerializedBundle(payloadFormat: format,
    sections: initTable[string, string](), schemas: schemas,
    limits: limits, options: options)
  if result.schemas.isNil:
    result.schemas = newSchemaRegistry()

proc storeSectionPayload*(data: var SerializedBundle, section: string,
                          payload: string) {.raises: [].} =
  data.sections[section] = payload

proc hasSectionPayload*(data: SerializedBundle, section: string): bool {.raises: [].} =
  section in data.sections

proc sectionPayload*(data: SerializedBundle, section: string): string {.raises: [].} =
  data.sections.getOrDefault(section)

proc sectionPayloads*(data: SerializedBundle): Table[string, string] {.raises: [].} =
  data.sections

proc deleteSectionPayload*(data: var SerializedBundle, section: string) {.raises: [].} =
  if section in data.sections:
    data.sections.del(section)

proc storedSectionNames*(data: SerializedBundle): seq[string] {.raises: [].} =
  for section in data.sections.keys:
    result.add(section)
  sort(result)
