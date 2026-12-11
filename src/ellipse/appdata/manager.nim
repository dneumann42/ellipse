import nifkit
import ../serialization/[errors, files, names]
import ./[paths, types]

proc init*(T: typedesc[ApplicationDataManager], applicationId: string,
           format = Nif, limits = defaultCodecLimits(),
           options = defaultTypedCodecOptions(),
           schemas: SchemaRegistry = nil): ApplicationDataManager {.raises: [SerializationError].} =
  discard encodeSegment(applicationId)
  result = newApplicationDataManager(applicationId, format, limits, options, schemas)
  ensureDirectory(result.stateDirectory())
