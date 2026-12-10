## For `nimtocy --check` only: what Cython's `cpython.unicode` declares, as the Nim
## checker needs it. Nothing here is translated.

proc PyUnicode_AsUTF8*(o: PyObject | string): ptr cchar = discard
proc PyUnicode_AsUTF8AndSize*(o: PyObject | string;
                              size: ptr Py_ssize_t): ptr cchar = discard
proc PyUnicode_FromString*(s: cstring | ptr cchar): string = discard
proc PyUnicode_FromStringAndSize*(s: cstring | ptr cchar;
                                  size: Py_ssize_t): string = discard
proc PyUnicode_DecodeUTF8*(s: cstring | ptr cchar; size: Py_ssize_t;
                           errors: cstring | ptr cchar): string = discard
proc PyUnicode_Check*(o: PyObject): bool = discard
