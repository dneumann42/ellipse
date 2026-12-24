import std/[algorithm, os, osproc, strutils, times]
import nifkit
import ../appdata/applicationData

type
  ProjectKind* = enum
    NimKind, OwlKind

  ProjectRecord* = object
    path*: string
    name*: string
    kind*: string
    entry*: string
    lastOpened*: int64
    binDir*: string

  ProjectManifest* = object
    name*: string
    kind*: string
    entry*: string
    binDir*: string

const
  ProjectsSection* = "recentProjects"
  ManifestFileName* = "ellipse.nif"
  DefaultBinDir* = "bin"

proc kindName*(kind: ProjectKind): string =
  case kind
  of NimKind: "nim"
  of OwlKind: "owl"

proc kindFromName*(name: string): ProjectKind =
  if name == "owl": OwlKind else: NimKind

proc moduleNameFor*(name: string): string =
  ## File/module base for a project name. Nim rejects '-' and '.' in
  ## module names, so src/my-app.nim would not compile; my_app does.
  result = name.replace("-", "_").replace(".", "_")

proc manifestBinDir(binDir: string): string =
  if binDir.len > 0: binDir else: DefaultBinDir

proc nowEpoch*(): int64 =
  getTime().toUnix

proc normalizeLexically(path: string): string =
  let absolute = path.startsWith("/")
  var parts: seq[string]
  for part in path.split('/'):
    if part.len == 0 or part == ".":
      continue
    elif part == "..":
      if parts.len > 0 and parts[^1] != "..":
        parts.delete(parts.len - 1)
      elif not absolute:
        parts.add part
    else:
      parts.add part
  result = (if absolute: "/" else: "") & parts.join("/")

proc canonicalDir*(path: string): string =
  var normalized = path.strip
  if normalized.len == 0: return ""
  if normalized.startsWith("~/"):
    normalized = getHomeDir() / normalized[2 .. ^1]
  if not isAbsolute(normalized):
    normalized = getCurrentDir() / normalized
  normalized = normalizeLexically(normalized)
  while normalized.len > 1 and normalized.endsWith("/"):
    normalized = normalized[0 ..< normalized.len - 1]
  normalized

proc agoText*(stamp: int64): string =
  let delta = nowEpoch() - stamp
  if delta < 60: "just now"
  elif delta < 3600: $delta & "s ago"
  elif delta < 86400: $(delta div 3600) & "h ago"
  else: $(delta div 86400) & "d ago"

proc upsertProject*(projects: var seq[ProjectRecord]; record: ProjectRecord) =
  let key = canonicalDir(record.path)
  var kept: seq[ProjectRecord]
  for existing in projects:
    if canonicalDir(existing.path) != key:
      kept.add existing
  var fresh = record
  fresh.path = key
  projects = @[fresh] & kept

proc removeProjectAt*(projects: var seq[ProjectRecord]; index: int): bool =
  if index notin 0 ..< projects.len: return false
  projects.delete(index)
  true

proc touchProject*(projects: var seq[ProjectRecord]; index: int): bool =
  if index notin 0 ..< projects.len: return false
  var record = projects[index]
  record.lastOpened = nowEpoch()
  upsertProject(projects, record)
  true

proc projectsV1toV2(payload: DataNode): DataNode =
  ## v1 records have no binDir field; default it to "bin".
  result = payload
  if payload.isNil or payload.kind != dkCompound or
      payload.children.len == 0 or payload.children[0].kind != dkAtom or
      payload.children[0].text != "seq":
    return
  for i in 1 ..< payload.children.len:
    let record = payload.children[i]
    if record.kind != dkCompound or record.children.len < 2:
      continue
    var hasBinDir = false
    for j in 2 ..< record.children.len:
      let field = record.children[j]
      if field.kind == dkCompound and field.children.len == 3 and
          field.children[1].kind == dkString and
          field.children[1].text == "binDir":
        hasBinDir = true
    if not hasBinDir:
      record.children.add(dataCompound("field", dataString("binDir"),
                                       dataString(DefaultBinDir)))

proc registerProjectSchema*(data: ApplicationDataManager): bool =
  try:
    discard registerSchema[seq[ProjectRecord]](data.schemas(), ProjectsSection, 2,
      [migration(1, projectsV1toV2)])
    true
  except SerializationError:
    false

proc loadProjects*(data: ApplicationDataManager): seq[ProjectRecord] =
  try:
    if data.hasSection(ProjectsSection):
      result = data.loadSection(ProjectsSection, seq[ProjectRecord])
  except SerializationError:
    result = @[]

proc saveProjects*(data: ApplicationDataManager; projects: openArray[ProjectRecord]): bool =
  try:
    data.saveSection(ProjectsSection, @projects)
    true
  except SerializationError:
    false

proc parseManifest(path: string): ProjectManifest =
  ## Manifests are NIF (typed data profile via nifkit), not TOML.
  ## Type names are not required and unknown fields are ignored so a
  ## hand-edited manifest with the short type name still loads.
  if not fileExists(path): return
  var text: string
  try:
    text = readFile(path)
  except IOError:
    return
  try:
    result = fromNif(text, ProjectManifest, options = TypedCodecOptions(
      allowUnknownFields: true, requireTypeNames: false))
  except NifKitError:
    result = ProjectManifest()

proc prettyManifest(text: string): string =
  ## nifkit renders canonical one-line NIF and has no formatter; insert
  ## line breaks at the object/field boundaries (outside strings) so the
  ## manifest stays human-editable. Parsing ignores whitespace, so this
  ## round-trips through fromNif unchanged.
  var inString = false
  var i = 0
  while i < text.len:
    let c = text[i]
    if inString:
      result.add c
      if c == '\\' and i + 1 < text.len:
        result.add text[i + 1]
        inc i
      elif c == '"':
        inString = false
      inc i
      continue
    if c == '"':
      inString = true
      result.add c
      inc i
      continue
    if c == ' ' and i + 9 <= text.len and text[i ..< i + 9] == " (object ":
      result.add "\n  (object "
      inc i, 9
      continue
    if c == ' ' and i + 8 <= text.len and text[i ..< i + 8] == " (field ":
      result.add "\n    (field "
      inc i, 8
      continue
    result.add c
    inc i

proc manifestText*(record: ProjectRecord): string =
  let manifest = ProjectManifest(name: record.name, kind: record.kind,
    entry: record.entry, binDir: manifestBinDir(record.binDir))
  prettyManifest(toNif(manifest)) & "\n"

proc listWithExt(dir: string; ext: string): seq[string] =
  if not dirExists(dir): return
  for kind, path in walkDir(dir):
    if kind == pcFile and path.endsWith(ext):
      result.add path
  result.sort()

proc firstExisting(dir: string; names: openArray[string]): string =
  for name in names:
    if fileExists(dir / name):
      return name
  ""

proc detectProject*(dir: string): tuple[ok: bool, record: ProjectRecord, error: string] =
  let root = canonicalDir(dir)
  if root.len == 0 or not dirExists(root):
    return (false, ProjectRecord(), "Folder does not exist: " & dir)
  let manifest = parseManifest(root / ManifestFileName)
  var record = ProjectRecord(path: root, name: lastPathPart(root),
    lastOpened: nowEpoch(), binDir: DefaultBinDir)
  if manifest.entry.len > 0:
    record.name = if manifest.name.len > 0: manifest.name else: record.name
    record.kind = kindName(kindFromName(manifest.kind))
    record.entry = manifest.entry
    record.binDir = manifestBinDir(manifest.binDir)
    return (true, record, "")
  let srcOwls = listWithExt(root / "src", ".owl")
  let rootOwls = listWithExt(root, ".owl")
  if srcOwls.len > 0 or rootOwls.len > 0:
    record.kind = "owl"
    record.entry = firstExisting(root, ["src/main.owl", "main.owl"])
    if record.entry.len == 0:
      record.entry = if srcOwls.len > 0:
                       "src/" & extractFilename(srcOwls[0])
                     else:
                       extractFilename(rootOwls[0])
    if manifest.name.len > 0: record.name = manifest.name
    return (true, record, "")
  let nimbles = listWithExt(root, ".nimble")
  if nimbles.len > 0:
    record.kind = "nim"
    let base = extractFilename(nimbles[0])[0 ..< extractFilename(nimbles[0]).len - ".nimble".len]
    record.entry = firstExisting(root, ["src/" & moduleNameFor(base) & ".nim",
      "src/main.nim", "src/" & base & ".nim",
      moduleNameFor(base) & ".nim", "main.nim", base & ".nim"])
    if record.entry.len == 0:
      let srcNims = listWithExt(root / "src", ".nim")
      if srcNims.len > 0:
        record.entry = "src/" & extractFilename(srcNims[0])
      else:
        let rootNims = listWithExt(root, ".nim")
        if rootNims.len > 0:
          record.entry = extractFilename(rootNims[0])
    if record.entry.len == 0:
      record.entry = "src/" & moduleNameFor(base) & ".nim"
    if manifest.name.len > 0: record.name = manifest.name
    return (true, record, "")
  (false, ProjectRecord(),
    "No ellipse.nif, .nimble project or .owl entry found in " & root)

proc validProjectName*(name: string): tuple[ok: bool, error: string] =
  let trimmed = name.strip
  if trimmed.len == 0:
    return (false, "Enter a project name.")
  if trimmed.startsWith("."):
    return (false, "The name must not start with a dot.")
  if '/' in trimmed or '\\' in trimmed:
    return (false, "The name must not contain slashes.")
  if ".." in trimmed:
    return (false, "The name must not contain \"..\".")
  for c in trimmed:
    if c notin {'a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.'}:
      return (false, "Use only letters, digits, '-', '_' and '.'.")
  (true, "")

proc forgeProblems*(parent: string; name: string): seq[string] =
  let trimmedParent = parent.strip
  if trimmedParent.len == 0:
    result.add "Choose a parent folder."
  elif not dirExists(canonicalDir(trimmedParent)):
    result.add "Parent folder does not exist: " & trimmedParent
  let (nameOk, nameError) = validProjectName(name)
  if not nameOk:
    result.add nameError
  elif trimmedParent.len > 0:
    let target = canonicalDir(trimmedParent) / name.strip
    if dirExists(target) or fileExists(target):
      result.add "A project already exists at " & target

proc shellQuote(arg: string): string =
  "'" & arg.replace("'", "'\\''") & "'"

proc spawnDetached*(argv: openArray[string]): tuple[ok: bool, error: string] =
  if argv.len == 0:
    return (false, "Nothing to run.")
  var command = argv[0]
  for i in 1 ..< argv.len:
    command &= " " & shellQuote(argv[i])
  try:
    let process = startProcess("sh", args = ["-c", command & " >/dev/null 2>&1 &"],
                               options = {poUsePath})
    close(process)
    (true, "")
  except OSError as error:
    (false, error.msg)

proc editorCommand*(): seq[string] =
  for variable in ["VISUAL", "EDITOR"]:
    let value = getEnv(variable).strip
    if value.len > 0:
      return value.splitWhitespace()
  @["xdg-open"]

proc openInEditor*(path: string): tuple[ok: bool, error: string] =
  var argv = editorCommand()
  argv.add path
  spawnDetached(argv.toOpenArray(0, argv.len - 1))

proc openFolder*(path: string): tuple[ok: bool, error: string] =
  spawnDetached(["xdg-open", path])
