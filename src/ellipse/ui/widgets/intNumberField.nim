import ./[context, numberField]

widget IntNumberField(ui: var WidgetUi, key: string, value: var int, step = 1,
                      minimum = -1_000_000, maximum = 1_000_000) -> WidgetNode:
  var numeric = float(value)
  result = NumberField(widgetId(key), ui, key, numeric,
                       step.float, minimum.float, maximum.float, decimals = 0)
  value = int(numeric)
