## A str's methods of a value of no type nimext knows (a `PyObject`): an
## exact str's in C, any other object's its own method; and cpython's
## `PyUnicode_` functions, which give a str.

from cpython/unicode import PyUnicode_DecodeUTF8, PyUnicode_FromString,
  PyUnicode_FromStringAndSize
from cpython/bytes import PyBytes_AsString
from libc/string import strlen

proc starts*(o: PyObject; x: PyObject): PyObject {.def.} = o.startswith(x)
proc ends*(o: PyObject): PyObject {.def.} = o.endswith("yuv")
proc rfound*(o: PyObject): PyObject {.def.} = o.rfind("b")
proc counted*(o: PyObject): PyObject {.def.} = o.count("b")
proc noPre*(o: PyObject): PyObject {.def.} = o.removeprefix("ab")
proc noSuf*(o: PyObject): PyObject {.def.} = o.removesuffix("le")
proc replaced*(o: PyObject): PyObject {.def.} = o.replace("a", "x")
proc joined*(o: PyObject; xs: PyObject): PyObject {.def.} = o.join(xs)
proc splitted*(o: PyObject): PyObject {.def.} = o.split()
proc splitBy*(o: PyObject; sep: PyObject): PyObject {.def.} = o.split(sep)
proc typedSuf*(s: PyStr): PyObject {.def.} = s.removesuffix("le")

proc decodeCString(s: ptr cchar): PyStr =
  PyUnicode_DecodeUTF8(s, Py_ssize_t(strlen(s)), "surrogateescape")

proc decoded*(b: PyBytes): PyStr {.def.} =
  decodeCString(cast[ptr cchar](PyBytes_AsString(b)))
proc made*(): PyStr {.def.} = PyUnicode_FromString("héllo")
proc sized*(): PyObject {.def.} = PyUnicode_FromStringAndSize("abcdef", 3)
proc strict*(): PyStr {.def.} = PyUnicode_DecodeUTF8("\xff", 1, "strict")
