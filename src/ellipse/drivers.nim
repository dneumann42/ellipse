## Vendored niftree drivers shipped with ellipse.
##
## registerVendoredDrivers() registers niftree's built-ins (nif, json, nim)
## plus the ellipse-vendored markdown, toml and csv drivers. Registration
## replaces any same-named driver, so calling it more than once (for
## example across a hot reload) is safe.

import niftree
import ./drivers/[markdown, toml, csv]
export markdown, toml, csv

proc registerVendoredDrivers*() =
  registerAllDrivers()
  markdown.registerMarkdownDriver()
  toml.registerTomlDriver()
  csv.registerCsvDriver()
