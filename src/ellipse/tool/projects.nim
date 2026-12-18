import std/[algorithm, os, osproc, strutils, times]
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

const
  projectsSection* = "recentProjects"
  manifestFileName* = "ellipse.toml"

proc kindName*(kind: ProjectKind): string =
  case kind
  of NimKind: "nim"
  of OwlKind: "owl"

proc kindFromName*(name: string): ProjectKind =
  if name == "owl": OwlKind else: NimKind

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

proc registerProjectSchema*(data: ApplicationDataManager): bool =
  try:
    discard registerSchema[seq[ProjectRecord]](data.schemas(), projectsSection, 1)
    true
  except SerializationError:
    false

proc loadProjects*(data: ApplicationDataManager): seq[ProjectRecord] =
  try:
    if data.hasSection(projectsSection):
      result = data.loadSection(projectsSection, seq[ProjectRecord])
  except SerializationError:
    result = @[]

proc saveProjects*(data: ApplicationDataManager; projects: openArray[ProjectRecord]): bool =
  try:
    data.saveSection(projectsSection, @projects)
    true
  except SerializationError:
    false

proc parseManifest(path: string): tuple[name, kind, entry: string] =
  result = ("", "", "")
  if not fileExists(path): return
  var text: string
  try:
    text = readFile(path)
  except IOError:
    return
  for rawLine in text.splitLines():
    let line = rawLine.strip
    if line.len == 0 or line.startsWith("#"): continue
    let eq = line.find('=')
    if eq < 0: continue
    let key = line[0 ..< eq].strip
    var value = line[eq + 1 .. ^1].strip
    if value.len >= 2 and value.startsWith("\"") and value.endsWith("\""):
      value = value[1 ..< value.len - 1]
    case key
    of "name": result.name = value
    of "kind": result.kind = value
    of "entry": result.entry = value

proc manifestText*(record: ProjectRecord): string =
  "name = \"" & record.name & "\"\n" &
  "kind = \"" & record.kind & "\"\n" &
  "entry = \"" & record.entry & "\"\n"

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
  let manifest = parseManifest(root / manifestFileName)
  var record = ProjectRecord(path: root, name: lastPathPart(root), lastOpened: nowEpoch())
  if manifest.entry.len > 0:
    record.name = if manifest.name.len > 0: manifest.name else: record.name
    record.kind = kindName(kindFromName(manifest.kind))
    record.entry = manifest.entry
    return (true, record, "")
  let owls = listWithExt(root, ".owl")
  if owls.len > 0:
    record.kind = "owl"
    record.entry = if fileExists(root / "main.owl"): "main.owl"
                   else: extractFilename(owls[0])
    if manifest.name.len > 0: record.name = manifest.name
    return (true, record, "")
  let nimbles = listWithExt(root, ".nimble")
  if nimbles.len > 0:
    record.kind = "nim"
    let base = extractFilename(nimbles[0])[0 ..< extractFilename(nimbles[0]).len - ".nimble".len]
    record.entry = firstExisting(root, ["src/main.nim", "main.nim",
      "src/" & base & ".nim", base & ".nim"])
    if record.entry.len == 0:
      let srcNims = listWithExt(root / "src", ".nim")
      if srcNims.len > 0:
        record.entry = "src/" & extractFilename(srcNims[0])
      else:
        let rootNims = listWithExt(root, ".nim")
        if rootNims.len > 0:
          record.entry = extractFilename(rootNims[0])
    if record.entry.len == 0:
      record.entry = "main.nim"
    if manifest.name.len > 0: record.name = manifest.name
    return (true, record, "")
  (false, ProjectRecord(),
    "No ellipse.toml, .nimble project or .owl entry found in " & root)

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
