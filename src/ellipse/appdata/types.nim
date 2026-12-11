import nifkit
import ../serialization/types as serializationTypes

export serializationTypes.SerializationFormat, serializationTypes.SerializedBundle,
  serializationTypes.format, serializationTypes.extension,
  serializationTypes.storeSectionPayload, serializationTypes.hasSectionPayload,
  serializationTypes.sectionPayload, serializationTypes.sectionPayloads,
  serializationTypes.deleteSectionPayload, serializationTypes.storedSectionNames,
  serializationTypes.SchemaDef, serializationTypes.SchemaRegistry,
  serializationTypes.SchemaKey, serializationTypes.Migration,
  serializationTypes.MigrationStep, serializationTypes.schemas,
  serializationTypes.codecLimits, serializationTypes.codecOptions,
  serializationTypes.newSchemaRegistry, serializationTypes.newSerializedBundle

type
  ApplicationDataManager* = object
    applicationId: string
    dataFormat: SerializationFormat
    codecLimits: CodecLimits
    codecOptions: TypedCodecOptions
    schemas: SchemaRegistry

proc applicationId*(self: ApplicationDataManager): string {.raises: [].} =
  self.applicationId

proc format*(self: ApplicationDataManager): SerializationFormat {.raises: [].} =
  self.dataFormat

proc codecLimits*(self: ApplicationDataManager): CodecLimits {.raises: [].} =
  self.codecLimits

proc codecOptions*(self: ApplicationDataManager): TypedCodecOptions {.raises: [].} =
  self.codecOptions

proc schemas*(self: ApplicationDataManager): SchemaRegistry {.raises: [].} =
  self.schemas

proc newApplicationDataManager*(applicationId: string, format: SerializationFormat,
                                limits: CodecLimits,
                                options: TypedCodecOptions,
                                schemas: SchemaRegistry = nil): ApplicationDataManager {.raises: [].} =
  ApplicationDataManager(applicationId: applicationId, dataFormat: format,
    codecLimits: limits, codecOptions: options,
    schemas: if schemas.isNil: newSchemaRegistry() else: schemas)
