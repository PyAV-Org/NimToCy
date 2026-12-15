## For `nimtocy --check` only: what Cython's `cpython.memoryview` declares, as
## the Nim checker needs it. Nothing here is translated.

import ./buffer

proc PyMemoryView_FromMemory*(mem: cstring | ptr cchar | pointer; size: Py_ssize_t;
                              flags: cint): PyObject = discard
proc PyMemoryView_FromObject*(o: PyObject): PyObject = discard
proc PyMemoryView_FromBuffer*(view: ptr Py_buffer): PyObject = discard
proc PyMemoryView_GetContiguous*(o: PyObject; buffertype: cint;
                                 order: cchar): PyObject = discard
proc PyMemoryView_Check*(o: PyObject): bool = discard
