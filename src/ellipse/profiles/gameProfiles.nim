import nifkit
import ../serialization/bundle as serializationBundle

export nifkit
import ../serialization/errors as serializationErrors
import ../serialization/schema as serializationSchema
import ./[errors, manager, paths, sections, types]

export errors.GameProfileError
export serializationErrors.SerializationError, serializationErrors.SerializationErrorKind,
  serializationErrors.formatSerializationError, serializationErrors.newSerializationError
export types.ProfileFormat, types.GameProfile,
  types.GameProfileManager, types.ProfileData,
  types.SerializationFormat, types.SerializedBundle,
  types.applicationId, types.format, types.gameProfiles,
  types.codecLimits, types.codecOptions, types.schemas,
  types.SchemaDef, types.SchemaRegistry, types.SchemaKey,
  types.Migration, types.MigrationStep, types.newSchemaRegistry,
  types.newSerializedBundle
export paths.profilesDirectory, paths.applicationDirectory,
  paths.ProfilesDirectoryName
export manager.init, manager.loadProfiles,
  manager.profileExists, manager.createProfile,
  manager.loadProfile, manager.deleteProfile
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
