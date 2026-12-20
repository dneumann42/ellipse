import std/[hashes, tables]

type
  InternEntry = tuple[key: cstring, keyHash: Hash]

  WidgetId* = object
    hashValue: Hash ## cached at construction; first field so == rejects on it
    key: cstring ## interned, never freed (bounded by distinct ids ever built);
                 ## nil only for the empty id. threadvar table: UI-thread use.
    occurrence: int
    automatic: bool

var widgetIdIntern {.threadvar.}: Table[string, InternEntry]

proc internKey(key: string): InternEntry =
  result = widgetIdIntern.getOrDefault(key, (cast[cstring](nil), Hash(0)))
  if not result.key.isNil:
    return
  let p = cast[cstring](allocShared(key.len + 1))
  if key.len > 0:
    copyMem(p, unsafeAddr key[0], key.len + 1)
  else:
    cast[ptr char](p)[] = '\0'
  result = (key: p, keyHash: hash(key))
  widgetIdIntern[key] = result

proc widgetId*(key: string): WidgetId =
  ## key must be unique in layout; empty raises
  if key.len == 0:
    raise newException(ValueError, "widget ID must be nonempty")
  let e = internKey(key)
  result.key = e.key
  result.hashValue = hash((e.keyHash, 0, false))

func hash*(id: WidgetId): Hash =
  id.hashValue

func `==`*(a, b: WidgetId): bool =
  a.hashValue == b.hashValue and a.occurrence == b.occurrence and
    a.automatic == b.automatic and
    (cast[uint](a.key) == cast[uint](b.key) or
      (not a.key.isNil and not b.key.isNil and a.key == b.key))

proc automaticWidgetId*(site: string; occurrence: int): WidgetId =
  let e = internKey(site)
  WidgetId(hashValue: hash((e.keyHash, occurrence, true)), key: e.key,
           occurrence: occurrence, automatic: true)

proc internedIdKey*(key: string): InternEntry =
  ## interned key + content hash for callers that also key counters by
  ## site (layouts.declareBox); avoids a second intern lookup there
  internKey(key)

proc automaticWidgetIdInterned*(e: InternEntry; occurrence: int): WidgetId =
  WidgetId(hashValue: hash((e.keyHash, occurrence, true)), key: e.key,
           occurrence: occurrence, automatic: true)

func widgetIdLabel*(id: WidgetId): string =
  if id.key.isNil: "" else: $id.key

func eventIdentity*(id: WidgetId): uint64 =
  result = 14695981039346656037'u64
  if not id.key.isNil:
    var i = 0
    while id.key[i] != '\0':
      result = (result xor uint64(ord(id.key[i]))) * 1099511628211'u64
      inc i
  result = (result xor uint64(id.occurrence)) * 1099511628211'u64
  result = (result xor uint64(id.automatic)) * 1099511628211'u64
