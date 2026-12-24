import std/[strutils, tables]
import nifkit
import typetraits
import ./[errors, tree, types]

type
  VersionedEnvelope[T] = object
    version: int
    payload: T

proc envelopeTypeName[T](): string =
  name(VersionedEnvelope[T])

proc effectiveLimits[T](limits: CodecLimits): CodecLimits =
  result = limits
  let needed = envelopeTypeName[T]().len
  if result.maxStringBytes < needed:
    result.maxStringBytes = needed
  if result.maxPoolBytes <= high(int) - needed - 32:
    result.maxPoolBytes += needed + 32

proc encodePayload*[T](format: SerializationFormat, limits: CodecLimits, value: T,
                       context: string): string {.raises: [SerializationError].} =
  try:
    case format
    of Nif: result = toNif(value, limits)
    of Bif: result = toBif(value, limits)
  except NifKitError as error:
    raise serializationErrorFromCodec(SerializationErrorKind.EncodeFailed, context & ": " & error.msg, error)
  except Exception as error:
    raise serializationErrorFromCodec(SerializationErrorKind.EncodeFailed, context & ": " & error.msg, error)

proc decodePayload*[T](format: SerializationFormat, limits: CodecLimits,
                       options: TypedCodecOptions, source: string,
                       kind: typedesc[T], context: string): T {.raises: [SerializationError].} =
  try:
    case format
    of Nif: result = fromNif(source, kind, limits, options)
    of Bif: result = fromBif(source, kind, limits, options)
  except NifKitError as error:
    raise serializationErrorFromCodec(SerializationErrorKind.DecodeFailed, context & ": " & error.msg, error)
  except Exception as error:
    raise serializationErrorFromCodec(SerializationErrorKind.DecodeFailed, context & ": " & error.msg, error)

proc encodeVersioned*[T](format: SerializationFormat, limits: CodecLimits, value: T,
                         version: int, section: string, schemaType: string,
                         context: string): string {.raises: [SerializationError].} =
  try:
    discard encodePayload(format, limits, value, context)
  except SerializationError as error:
    raise annotate(error, section = section, schemaType = schemaType,
      currentVersion = version)
  let envelope = VersionedEnvelope[T](version: version, payload: value)
  let limits = effectiveLimits[T](limits)
  try:
    case format
    of Nif: result = toNif(envelope, limits)
    of Bif: result = toBif(envelope, limits)
  except NifKitError as error:
    raise annotate(serializationErrorFromCodec(SerializationErrorKind.EncodeFailed, context & ": " & error.msg, error),
      section = section, schemaType = schemaType, currentVersion = version)
  except Exception as error:
    raise annotate(serializationErrorFromCodec(SerializationErrorKind.EncodeFailed, context & ": " & error.msg, error),
      section = section, schemaType = schemaType, currentVersion = version)

proc parseTree(format: SerializationFormat, limits: CodecLimits, source: string,
               context: string, section: string,
               schemaType: string): DataNode {.raises: [SerializationError].} =
  try:
    case format
    of Nif: result = decodeDataNodeNif(source, limits)
    of Bif: result = decodeDataNodeBif(source, limits)
  except NifKitError as error:
    raise annotate(serializationErrorFromCodec(SerializationErrorKind.DecodeFailed, context & ": " & error.msg, error),
      section = section, schemaType = schemaType)
  except Exception as error:
    raise annotate(serializationErrorFromCodec(SerializationErrorKind.DecodeFailed, context & ": " & error.msg, error),
      section = section, schemaType = schemaType)

proc envelopeError(kind: SerializationErrorKind, message: string, section: string,
                   schemaType: string, storedVersion = 0): ref SerializationError =
  result = newSerializationError(kind, message)
  result.section = section
  result.schemaType = schemaType
  result.storedVersion = storedVersion

proc isEnvelopeEntry(node: DataNode): bool =
  not node.isNil and node.kind == dkCompound and node.children.len == 3 and
    node.children[0].kind == dkAtom and node.children[0].text == "field" and
    node.children[1].kind == dkString

proc extractEnvelope(node: DataNode, section: string,
                     schemaType: string): tuple[version: int, payload: DataNode] {.raises: [SerializationError].} =
  if node.isNil or node.kind != dkCompound or node.children.len < 2 or
      node.children[0].kind != dkAtom or node.children[0].text != "object" or
      node.children[1].kind != dkString or
      not node.children[1].text.startsWith("VersionedEnvelope["):
    raise envelopeError(SerializationErrorKind.MissingVersion,
      "payload has no schema version envelope", section, schemaType)
  var versionNode: DataNode
  var payloadNode: DataNode
  var versionCount = 0
  var payloadCount = 0
  for i in 2 ..< node.children.len:
    let entry = node.children[i]
    if not isEnvelopeEntry(entry):
      raise envelopeError(SerializationErrorKind.InvalidEnvelope,
        "payload envelope is malformed", section, schemaType)
    if entry.children[1].text == "version":
      inc versionCount
      versionNode = entry.children[2]
    elif entry.children[1].text == "payload":
      inc payloadCount
      payloadNode = entry.children[2]
  if versionCount == 0:
    raise envelopeError(SerializationErrorKind.MissingVersion,
      "payload envelope has no version field", section, schemaType)
  if versionCount > 1 or payloadCount != 1:
    raise envelopeError(SerializationErrorKind.InvalidEnvelope,
      "payload envelope is malformed", section, schemaType)
  if versionNode.kind != dkAtom:
    raise envelopeError(SerializationErrorKind.InvalidEnvelope,
      "payload envelope version is not an integer", section, schemaType)
  var version = 0
  try:
    version = parseBiggestInt(versionNode.text).int
  except ValueError:
    raise envelopeError(SerializationErrorKind.InvalidEnvelope,
      "payload envelope version is not an integer: '" & versionNode.text & "'",
      section, schemaType)
  if version < 1:
    raise envelopeError(SerializationErrorKind.InvalidEnvelope,
      "payload envelope version " & $version & " is invalid",
      section, schemaType, version)
  result = (version, payloadNode)

proc decodeVersioned*[T](format: SerializationFormat, limits: CodecLimits,
                         options: TypedCodecOptions, source: string,
                         kind: typedesc[T], context: string, section: string,
                         schema: SchemaDef): T {.raises: [SerializationError].} =
  let root = parseTree(format, effectiveLimits[T](limits), source, context, section, schema.typeName)
  let extracted = extractEnvelope(root, section, schema.typeName)
  let storedVersion = extracted.version
  var payloadNode = extracted.payload
  if storedVersion > schema.currentVersion:
    var error = envelopeError(SerializationErrorKind.UnsupportedVersion,
      "payload version " & $storedVersion &
        " is newer than current version " & $schema.currentVersion,
      section, schema.typeName, storedVersion)
    error.currentVersion = schema.currentVersion
    raise error
  var version = storedVersion
  while version < schema.currentVersion:
    let step = schema.steps.getOrDefault(version)
    if step.isNil:
      var error = envelopeError(SerializationErrorKind.MissingMigration,
        "no migration registered from version " & $version & " to " & $(version + 1),
        section, schema.typeName, storedVersion)
      error.currentVersion = schema.currentVersion
      error.migrationFrom = version
      raise error
    try:
      payloadNode = step(payloadNode)
    except SerializationError as error:
      raise annotate(error, section = section, schemaType = schema.typeName,
        storedVersion = storedVersion, currentVersion = schema.currentVersion,
        migrationFrom = version)
    except Exception as error:
      var wrapped = newSerializationError(SerializationErrorKind.MigrationFailed,
        "migration " & $version & "->" & $(version + 1) & " failed: " & error.msg)
      wrapped.cause = error.msg
      wrapped.section = section
      wrapped.schemaType = schema.typeName
      wrapped.storedVersion = storedVersion
      wrapped.currentVersion = schema.currentVersion
      wrapped.migrationFrom = version
      raise wrapped
    if payloadNode.isNil:
      var error = envelopeError(SerializationErrorKind.MigrationFailed,
        "migration " & $version & "->" & $(version + 1) & " returned nil node",
        section, schema.typeName, storedVersion)
      error.currentVersion = schema.currentVersion
      error.migrationFrom = version
      raise error
    inc version
  let envelopeNode = DataNode(kind: dkCompound, children: @[
    dataAtom("object"), dataString(envelopeTypeName[T]()),
    fieldNode("version", dataAtom($schema.currentVersion)),
    fieldNode("payload", payloadNode)])
  try:
    let envelope = fromDataNode[VersionedEnvelope[T]](envelopeNode, limits, options)
    result = envelope.payload
  except NifKitError as error:
    raise annotate(serializationErrorFromCodec(SerializationErrorKind.DecodeFailed, context & ": " & error.msg, error),
      section = section, schemaType = schema.typeName,
      storedVersion = storedVersion, currentVersion = schema.currentVersion)
  except Exception as error:
    raise annotate(serializationErrorFromCodec(SerializationErrorKind.DecodeFailed, context & ": " & error.msg, error),
      section = section, schemaType = schema.typeName,
      storedVersion = storedVersion, currentVersion = schema.currentVersion)
