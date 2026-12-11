import nifkit
import ../serialization/bundle as serializationBundle

export nifkit
import ../serialization/errors as serializationErrors
import ../serialization/schema as serializationSchema
import ./[manager, paths, sections, types]

export serializationErrors.SerializationError, serializationErrors.SerializationErrorKind,
  serializationErrors.formatSerializationError, serializationErrors.newSerializationError
export types.ApplicationDataManager, types.applicationId, types.format,
  types.codecLimits, types.codecOptions, types.schemas,
  types.SchemaDef, types.SchemaRegistry, types.SchemaKey,
  types.Migration, types.MigrationStep, types.newSchemaRegistry,
  types.newSerializedBundle,
  types.SerializationFormat, types.SerializedBundle
export paths.applicationDirectory, paths.stateDirectory,
  paths.stateDirectoryName
export manager.init
export sections.registerSchema
export sections.saveSection, sections.loadSection,
  sections.hasSection, sections.deleteSection,
  sections.sections, sections.loadAll, sections.saveAll
export serializationBundle.init, serializationBundle.add,
  serializationBundle.get, serializationBundle.hasSection,
  serializationBundle.sectionNames, serializationBundle.removeSection
export serializationSchema.registerSchema, serializationSchema.migration,
  serializationSchema.findSchema, serializationSchema.hasSchema,
  serializationSchema.derivedSectionName, serializationSchema.validateRegistry,
  serializationSchema.validateSchema
