import ./[context, numberField]

widget IntNumberField(key: string, value: var int, step = 1,
                      minimum = -1_000_000, maximum = 1_000_000) -> WidgetNode {.category = "input", Region.}:
  var numeric = float(value)
  let node = NumberField(widgetId(key), key, numeric,
                        step.float, minimum.float, maximum.float, decimals = 0)
  value = int(numeric)
  node
