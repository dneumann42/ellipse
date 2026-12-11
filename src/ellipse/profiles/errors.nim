import ../serialization/errors
export errors.SerializationError, errors.SerializationErrorKind,
  errors.failSerialization, errors.formatSerializationError,
  errors.newSerializationError, errors.annotate,
  errors.serializationErrorFromCodec

type
  GameProfileError* = SerializationError

proc failProfile*(message: string) {.noreturn, raises: [GameProfileError].} =
  failSerialization(message)
