## For `nimtocy --check` only: what Cython's `cpython.ref` declares, as the Nim
## checker needs it. Nothing here is translated.

proc Py_INCREF*(o: PyObject) = discard
proc Py_DECREF*(o: PyObject) = discard
proc Py_XINCREF*(o: PyObject | pointer) = discard
proc Py_XDECREF*(o: PyObject | pointer) = discard
proc Py_CLEAR*(o: PyObject) = discard
proc Py_REFCNT*(o: PyObject): Py_ssize_t = discard
