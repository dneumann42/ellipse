import std/[os, strutils]
import ./[projects, templates]

type ForgeResult* = object
  ok*: bool
  record*: ProjectRecord
  error*: string

proc forgeProject*(kind: string; templateName: string; name: string;
                   parent: string): ForgeResult =
  let trimmedName = name.strip
  let problems = forgeProblems(parent, trimmedName)
  if problems.len > 0:
    return ForgeResult(ok: false, error: problems[0])
  let root = canonicalDir(parent.strip) / trimmedName
  var record = ProjectRecord(path: root, name: trimmedName, kind: kind,
                             lastOpened: nowEpoch(), binDir: DefaultBinDir)
  try:
    createDir(root / "src")
    createDir(root / DefaultBinDir)
    writeFile(root / DefaultBinDir / ".gitkeep", "")
    if kind == "owl":
      record.entry = "src/" & moduleNameFor(trimmedName) & ".owl"
      let source = if templateName == "blank": owlBlankMain else: owlCounterMain
      writeFile(root / record.entry, renderTemplate(source, trimmedName))
      writeFile(root / "README.md", owlReadmeSource(trimmedName))
    else:
      record.kind = "nim"
      record.entry = "src/" & moduleNameFor(trimmedName) & ".nim"
      let source = if templateName == "blank": nimBlankMain else: NimCounterMain
      writeFile(root / record.entry, renderTemplate(source, trimmedName))
      writeFile(root / trimmedName & ".nimble", nimbleSource(trimmedName))
      writeFile(root / "config.nims", nimConfigSource())
      writeFile(root / "README.md", nimReadmeSource(trimmedName))
    writeFile(root / ManifestFileName, manifestText(record))
  except IOError as error:
    try:
      removeDir(root)
    except OSError:
      discard
    return ForgeResult(ok: false, error: error.msg)
  ForgeResult(ok: true, record: record)
