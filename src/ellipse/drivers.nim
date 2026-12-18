## Idempotent: same-named drivers are replaced, safe across hot reloads.

import niftree
import ./drivers/[markdown, toml, csv]
export markdown, toml, csv

proc registerVendoredDrivers*() =
  registerAllDrivers()
  markdown.registerMarkdownDriver()
  toml.registerTomlDriver()
  csv.registerCsvDriver()
