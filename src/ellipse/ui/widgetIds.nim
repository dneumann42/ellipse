import std/hashes

type
  WidgetId* = object
    key: string
    occurrence: int
    automatic: bool

func widgetId*(key: string): WidgetId =
  ## key must be unique in layout; empty raises
  if key.len == 0:
    raise newException(ValueError, "widget ID must be nonempty")
  WidgetId(key: key)

func hash*(id: WidgetId): Hash =
  hash((id.key, id.occurrence, id.automatic))

func automaticWidgetId*(site: string; occurrence: int): WidgetId =
  WidgetId(key: site, occurrence: occurrence, automatic: true)

func widgetIdLabel*(id: WidgetId): string = id.key

func eventIdentity*(id: WidgetId): uint64 =
  result = 14695981039346656037'u64
  for ch in id.key:
    result = (result xor uint64(ord(ch))) * 1099511628211'u64
  result = (result xor uint64(id.occurrence)) * 1099511628211'u64
  result = (result xor uint64(id.automatic)) * 1099511628211'u64
