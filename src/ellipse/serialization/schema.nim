import std/tables
import typetraits
import ./[errors, names, types]

proc migration*(fromVersion: int, step: MigrationStep): Migration =
  Migration(fromVersion: fromVersion, step: step)

proc failSchema(kind: SerializationErrorKind, message: string, section: string,
                schemaType: string, migrationFrom = 0) {.noreturn, raises: [SerializationError].} =
  var error = newSerializationError(kind, message)
  error.section = section
  error.schemaType = schemaType
  error.migrationFrom = migrationFrom
  raise error

proc validateSchema*(schema: SchemaDef) {.raises: [SerializationError].} =
  if schema.currentVersion < 1:
    failSchema(SerializationErrorKind.InvalidSchema,
      "schema for section '" & schema.section & "' (" & schema.typeName &
        ") has invalid current version " & $schema.currentVersion,
      schema.section, schema.typeName)
  for version in 1 ..< schema.currentVersion:
    if version notin schema.steps:
      failSchema(SerializationErrorKind.MissingMigration,
        "schema for section '" & schema.section & "' (" & schema.typeName &
          ") at version " & $schema.currentVersion &
          " is missing migration " & $version & "->" & $(version + 1),
        schema.section, schema.typeName, version)

proc registerSchema*[T](registry: SchemaRegistry, section: string,
                        currentVersion: int,
                        migrations: openArray[Migration] = @[]): SchemaDef {.raises: [SerializationError].} =
  let typeName = name(T)
  if registry.isNil:
    failSchema(SerializationErrorKind.InvalidSchema, "schema registry is nil", section, typeName)
  try:
    discard encodeSegment(section)
  except SerializationError as error:
    raise annotate(error, section = section, schemaType = typeName)
  if currentVersion < 1:
    failSchema(SerializationErrorKind.InvalidSchema,
      "schema for section '" & section & "' (" & typeName &
        ") has invalid current version " & $currentVersion,
      section, typeName)
  var steps = initTable[int, MigrationStep]()
  for migration in migrations:
    if migration.step.isNil:
      failSchema(SerializationErrorKind.InvalidSchema,
        "migration " & $migration.fromVersion & "->" & $(migration.fromVersion + 1) &
          " for section '" & section & "' (" & typeName & ") is nil",
        section, typeName, migration.fromVersion)
    if migration.fromVersion < 1 or migration.fromVersion >= currentVersion:
      failSchema(SerializationErrorKind.InvalidSchema,
        "migration " & $migration.fromVersion & "->" & $(migration.fromVersion + 1) &
          " is outside schema version " & $currentVersion &
          " for section '" & section & "' (" & typeName & ")",
        section, typeName, migration.fromVersion)
    if migration.fromVersion in steps:
      failSchema(SerializationErrorKind.InvalidSchema,
        "duplicate migration " & $migration.fromVersion & "->" & $(migration.fromVersion + 1) &
          " for section '" & section & "' (" & typeName & ")",
        section, typeName, migration.fromVersion)
    steps[migration.fromVersion] = migration.step
  let key: SchemaKey = (section, typeName)
  if key in registry.schemas:
    failSchema(SerializationErrorKind.InvalidSchema,
      "schema for section '" & section & "' (" & typeName & ") is already registered",
      section, typeName)
  result = SchemaDef(section: section, typeName: typeName,
    currentVersion: currentVersion, steps: steps)
  registry.schemas[key] = result

proc derivedSectionName*[T](): string =
  result = name(T)
  if result.len > 0 and result[0] in {'A'..'Z'}:
    result[0] = char(ord(result[0]) + 32)

proc registerSchema*[T](registry: SchemaRegistry, currentVersion: int,
                        migrations: openArray[Migration] = @[]): SchemaDef {.raises: [SerializationError].} =
  registerSchema[T](registry, derivedSectionName[T](), currentVersion, migrations)

proc findSchema*[T](registry: SchemaRegistry, section: string): SchemaDef {.raises: [SerializationError].} =
  let typeName = name(T)
  if registry.isNil:
    failSchema(SerializationErrorKind.UnregisteredSchema,
      "no schema registered for section '" & section & "' (" & typeName & ")",
      section, typeName)
  let key: SchemaKey = (section, typeName)
  if key notin registry.schemas:
    failSchema(SerializationErrorKind.UnregisteredSchema,
      "no schema registered for section '" & section & "' (" & typeName & ")",
      section, typeName)
  result = registry.schemas.getOrDefault(key)
  validateSchema(result)

proc hasSchema*[T](registry: SchemaRegistry, section: string): bool {.raises: [].} =
  if registry.isNil:
    return false
  let key: SchemaKey = (section, name(T))
  key in registry.schemas

proc validateRegistry*(registry: SchemaRegistry) {.raises: [SerializationError].} =
  if registry.isNil:
    return
  for schema in registry.schemas.values:
    validateSchema(schema)
