## For `nimtocy --check` only: what Cython's `cpython.exc` declares, as the Nim
## checker needs it. Nothing here is translated.

proc PyErr_Clear*() = discard
proc PyErr_Occurred*(): pointer = discard
proc PyErr_SetString*(kind: PyObject; message: cstring | ptr cchar) = discard
proc PyErr_SetObject*(kind, value: PyObject) = discard
proc PyErr_NoMemory*(): PyObject {.discardable.} = discard
proc PyErr_CheckSignals*(): cint = discard
proc PyErr_Print*() = discard
proc PyErr_WriteUnraisable*(o: PyObject) = discard
