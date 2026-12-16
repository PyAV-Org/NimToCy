## An imported module's errors are the importer's: they are not dropped.

import priv/unsupported

proc fine*(): cint {.def.} = made()
