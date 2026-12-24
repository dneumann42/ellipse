import nifkit
import ./errors

proc failTree(message: string, path = "") {.noreturn, raises: [SerializationError].} =
  var error = newSerializationError(SerializationErrorKind.MigrationFailed, message)
  error.codecPath = path
  raise error

proc isObjectNode*(node: DataNode): bool {.raises: [].} =
  not node.isNil and node.kind == dkCompound and node.children.len >= 2 and
    node.children[0].kind == dkAtom and node.children[0].text == "object" and
    node.children[1].kind == dkString

proc expectObject*(node: DataNode, typeName = ""): DataNode {.raises: [SerializationError].} =
  if node.isNil:
    failTree("migration node is nil", "$")
  if not isObjectNode(node):
    failTree("expected object node", "$")
  if typeName.len > 0 and node.children[1].text != typeName:
    failTree("expected object '" & typeName & "' but found '" & node.children[1].text & "'", "$")
  result = node

proc objectTypeName*(node: DataNode): string {.raises: [SerializationError].} =
  expectObject(node).children[1].text

proc setObjectTypeName*(node: DataNode, typeName: string): DataNode {.raises: [SerializationError].} =
  discard expectObject(node)
  if typeName.len == 0:
    failTree("object type name must not be empty", "$")
  node.children[1].text = typeName
  result = node

proc isFieldEntry(node: DataNode): bool {.raises: [].} =
  not node.isNil and node.kind == dkCompound and node.children.len == 3 and
    node.children[0].kind == dkAtom and node.children[0].text == "field" and
    node.children[1].kind == dkString

proc fieldIndex(node: DataNode, name: string): int {.raises: [SerializationError].} =
  discard expectObject(node)
  result = -1
  for i in 2 ..< node.children.len:
    let entry = node.children[i]
    if not isFieldEntry(entry):
      failTree("invalid object field entry", "$")
    if entry.children[1].text == name:
      if result >= 0:
        failTree("duplicate object field '" & name & "'", "$." & name)
      result = i

proc hasField*(node: DataNode, name: string): bool {.raises: [SerializationError].} =
  if not isObjectNode(node):
    return false
  fieldIndex(node, name) >= 0

proc findField*(node: DataNode, name: string): DataNode {.raises: [SerializationError].} =
  let index = fieldIndex(node, name)
  if index < 0:
    failTree("object has no field '" & name & "'", "$." & name)
  result = node.children[index].children[2]

proc fieldNode*(name: string, value: DataNode): DataNode {.raises: [SerializationError].} =
  if value.isNil:
    failTree("field '" & name & "' value is nil", "$." & name)
  result = dataCompound("field", dataString(name), value)

proc setField*(node: DataNode, name: string, value: DataNode): DataNode {.raises: [SerializationError].} =
  discard expectObject(node)
  if value.isNil:
    failTree("field '" & name & "' value is nil", "$." & name)
  let index = fieldIndex(node, name)
  if index >= 0:
    node.children[index].children[2] = value
  else:
    node.children.add(fieldNode(name, value))
  result = node

proc addField*(node: DataNode, name: string, value: DataNode): DataNode {.raises: [SerializationError].} =
  discard expectObject(node)
  if value.isNil:
    failTree("field '" & name & "' value is nil", "$." & name)
  if fieldIndex(node, name) >= 0:
    failTree("object already has field '" & name & "'", "$." & name)
  node.children.add(fieldNode(name, value))
  result = node

proc removeField*(node: DataNode, name: string): DataNode {.raises: [SerializationError].} =
  let index = fieldIndex(node, name)
  if index < 0:
    failTree("object has no field '" & name & "'", "$." & name)
  node.children.delete(index)
  result = node

proc renameField*(node: DataNode, oldName: string, newName: string): DataNode {.raises: [SerializationError].} =
  let index = fieldIndex(node, oldName)
  if index < 0:
    failTree("object has no field '" & oldName & "'", "$." & oldName)
  if newName.len == 0:
    failTree("field name must not be empty", "$")
  if fieldIndex(node, newName) >= 0:
    failTree("object already has field '" & newName & "'", "$." & newName)
  node.children[index].children[1].text = newName
  result = node

proc intNode*(value: BiggestInt): DataNode =
  dataAtom($value)

proc uintNode*(value: BiggestUInt): DataNode =
  dataAtom($value & "u")

proc boolNode*(value: bool): DataNode =
  dataAtom(if value: "true" else: "false")

proc floatNode*(value: float64): DataNode =
  dataAtom($value)

proc stringNode*(value: string): DataNode =
  dataString(value)

proc bytesNode*(value: string): DataNode =
  dataBytes(value)

proc charNode*(value: char): DataNode =
  dataChar(value)

proc atomNode*(value: string): DataNode =
  dataAtom(value)

proc objectNode*(typeName: string, fields: openArray[DataNode]): DataNode =
  result = DataNode(kind: dkCompound,
    children: @[dataAtom("object"), dataString(typeName)])
  for field in fields:
    result.children.add(field)
