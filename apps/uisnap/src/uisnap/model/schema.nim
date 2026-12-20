## Project type declarations, read from the same Nim source the app builds.
import std/[algorithm, os, strutils]
import ellipse/uisnap/uisnap

type
  ModelField* = object
    name*, typ*: string
    exported*: bool

  ProjectType* = object
    name*: string
    file*: int
    exported*, isModel*, editable*, reference*: bool
    fields*: seq[ModelField]
    firstLine*, lastLine*, column*: int

proc declarationName(n: NifNode): tuple[name: string, exported: bool] =
  case n.tag
  of "ident": (n.atom, false)
  of "postfix":
    if n.children.len == 2 and n.children[0].isIdent("*"):
      (declarationName(n.children[1]).name, true)
    else: ("", false)
  of "pragmax":
    if n.children.len > 0: declarationName(n.children[0])
    else: ("", false)
  else: ("", false)

proc lastSourceLine(n: NifNode): int =
  # Empty AST nodes often point to the *next* declaration.
  if n.tag == "empty":
    return 0
  result = n.line
  if n.tag in ["tristrlit", "comment"]:
    result += n.atom.count('\n')
  for child in n.children:
    result = max(result, lastSourceLine(child))

proc projectTypes*(root: NifNode; file: int): seq[ProjectType] =
  for section in root.children:
    if section.tag != "typesection":
      continue
    for decl in section.children:
      if decl.tag != "typedef" or decl.children.len != 3:
        continue
      let head = decl.children[0]
      let (name, exported) = declarationName(head)
      if name.len == 0:
        continue
      var location = head
      while location.tag in ["pragmax", "postfix"]:
        location = location.children[if location.tag == "postfix": 1 else: 0]
      var item = ProjectType(name: name, file: file, exported: exported,
        firstLine: location.line, lastLine: lastSourceLine(decl),
        column: location.col)
      var obj = decl.children[2]
      item.reference = obj.tag == "ref" and obj.children.len == 1
      if item.reference:
        obj = obj.children[0]
      item.isModel = obj.tag == "object"
      item.editable = item.isModel and obj.children.len == 3 and
        head.tag != "pragmax" and decl.children[1].tag == "empty" and
        obj.children[0].tag == "empty" and obj.children[1].tag == "empty"
      if item.editable:
        for field in obj.children[2].children:
          if field.tag != "identdefs" or field.children.len < 3 or
              field.children[^1].tag != "empty":
            item.editable = false
            continue
          let typ = nifToNim(field.children[^2]).strip()
          for fieldHead in field.children[0 ..< field.children.len - 2]:
            let (fieldName, fieldExported) = declarationName(fieldHead)
            if fieldName.len == 0 or fieldHead.tag notin ["ident", "postfix"]:
              item.editable = false
            else:
              item.fields.add ModelField(name: fieldName, typ: typ,
                exported: fieldExported)
      result.add item

proc normalizedIdent*(s: string): string =
  # Nim is case sensitive on the first character and style insensitive after it.
  if s.len > 0:
    result = s[0] & s[1 .. ^1].replace("_", "").toLowerAscii()

proc typeMentions*(expression, name: string): bool =
  for token in expression.split(AllChars - IdentChars):
    if normalizedIdent(token) == normalizedIdent(name):
      return true

proc typeChoices*(types: openArray[ProjectType]; common: openArray[string]):
    seq[string] =
  for item in types:
    if item.name notin result:
      result.add item.name
  result.sort()
  for name in common:
    if name notin result:
      result.add name

proc relativeModule*(destination, origin: string): string =
  let path = relativePath(origin, destination.parentDir).changeFileExt("")
  (if path.startsWith(".."): path else: "./" & path).replace('\\', '/')

proc moduleImport*(destination, origin: string; name: string): string =
  "from " & relativeModule(destination, origin).escape & " import " & name & "\n"
