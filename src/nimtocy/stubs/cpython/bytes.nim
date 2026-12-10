## For `nimtocy --check` only: what Cython's `cpython.bytes` declares, as the Nim
## checker needs it. Nothing here is translated.

proc PyBytes_FromString*(s: cstring | ptr cchar): PyBytes = discard
proc PyBytes_FromStringAndSize*(s: cstring | ptr cchar | pointer;
                                len: Py_ssize_t): PyBytes = discard
proc PyBytes_AsString*(o: PyObject): ptr cchar = discard
  ## (also `PyBytes_AS_STRING`, which is the same name to Nim)
proc PyBytes_Size*(o: PyObject): Py_ssize_t = discard
proc PyBytes_GET_SIZE*(o: PyObject): Py_ssize_t = discard
proc PyBytes_Check*(o: PyObject): bool = discard
