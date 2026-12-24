import std/[algorithm, os, strutils]
import ./[errors, names, types]

proc ioError(message: string, path: string, cause: string): ref SerializationError =
  result = newSerializationError(SerializationErrorKind.IoFailed, message)
  result.filePath = path
  result.cause = cause

proc ensureDirectory*(path: string) {.raises: [SerializationError].} =
  try:
    createDir(path)
  except CatchableError as error:
    raise ioError("Failed to create directory '" & path & "': " & error.msg, path, error.msg)

proc readWrapped*(path: string, context: string): string {.raises: [SerializationError].} =
  try:
    result = readFile(path)
  except CatchableError as error:
    raise ioError(context & " '" & path & "': " & error.msg, path, error.msg)

proc writeFileAtomic*(path: string, contents: string) {.raises: [SerializationError].} =
  let fileName = extractFileName(path)
  let tmpName = if fileName.len > 247: fileName[0 ..< 247] & ".tmp" else: fileName & ".tmp"
  let tmpPath = parentDir(path) / tmpName
  try:
    writeFile(tmpPath, contents)
    moveFile(tmpPath, path)
  except CatchableError as error:
    try:
      removeFile(tmpPath)
    except CatchableError:
      discard
    raise ioError("Failed to write '" & path & "': " & error.msg, path, error.msg)

proc listSectionFiles*(dir: string, format: SerializationFormat,
                       excludeFileName = ""): seq[tuple[section: string, path: string]] {.raises: [SerializationError].} =
  if not dirExists(dir):
    return @[]
  let ext = extension(format)
  try:
    for kind, path in walkDir(dir):
      if kind notin {pcFile, pcLinkToFile}:
        continue
      let fileName = extractFileName(path)
      if fileName == excludeFileName:
        continue
      if not fileName.endsWith(ext):
        continue
      let encoded = fileName[0 ..< fileName.len - ext.len]
      try:
        result.add((decodeSegment(encoded), path))
      except SerializationError:
        continue
  except SerializationError:
    raise
  except CatchableError as error:
    raise ioError("Failed to list sections in '" & dir & "': " & error.msg, dir, error.msg)
  sort(result)
