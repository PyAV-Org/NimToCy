## The C functions, variables and constants of Cython's own modules
## (`libc.string`, `cpython.bytes`): what nimext calls of them, and how each
## fails. `libc.*` is as the C headers have it, and `cpython.*` as far as
## the limited API does (a macro that is not in it has the name of the
## function that is).

import std/[strutils, tables]

type StdFunc* = object
  ## A function, variable or constant of one of Cython's own modules.
  c*, header*, exc*: string   ## its C name, its header, and its `except` value
  check*: bool              ## `except? v`: with an error set

type Entry = tuple[name: string, fn: StdFunc]

func libc(header: string; names: varargs[string]): seq[Entry] =
  ## The names of a C header, each C's own, none of which raises.
  for name in names: result.add (name, StdFunc(c: name, header: header))

func py(name: string; c = ""; exc = ""; check = false): Entry =
  ## A name of `Python.h` (header `*`: nimext includes it already): C's `c`
  ## where that is another, failing with `exc` (`check`: and an error set).
  (name, StdFunc(c: (if c.len > 0: c else: name), header: "*", exc: exc,
    check: check))

const stdint = libc("<stdint.h>",
  "INT8_MIN", "INT8_MAX", "INT16_MIN", "INT16_MAX", "INT32_MIN",
  "INT32_MAX", "INT64_MIN", "INT64_MAX", "UINT8_MAX", "UINT16_MAX",
  "UINT32_MAX", "UINT64_MAX", "INTPTR_MIN", "INTPTR_MAX", "UINTPTR_MAX",
  "INTMAX_MIN", "INTMAX_MAX", "UINTMAX_MAX", "PTRDIFF_MIN", "PTRDIFF_MAX",
  "SIZE_MAX")

const limits = libc("<limits.h>",
  "CHAR_BIT", "SCHAR_MIN", "SCHAR_MAX", "UCHAR_MAX", "CHAR_MIN", "CHAR_MAX",
  "SHRT_MIN", "SHRT_MAX", "USHRT_MAX", "INT_MIN", "INT_MAX", "UINT_MAX",
  "LONG_MIN", "LONG_MAX", "ULONG_MAX", "LLONG_MIN", "LLONG_MAX",
  "ULLONG_MAX")

const stdlib = libc("<stdlib.h>",
  "malloc", "calloc", "realloc", "free", "abort", "exit", "atoi", "atol",
  "atoll", "atof", "strtol", "strtoul", "strtoll", "strtoull", "strtod",
  "getenv", "abs", "labs", "llabs", "rand", "srand", "qsort", "RAND_MAX",
  "EXIT_SUCCESS", "EXIT_FAILURE")

const cstring = libc("<string.h>",
  "memcpy", "memmove", "memset", "memcmp", "memchr", "strlen", "strcmp",
  "strncmp", "strcpy", "strncpy", "strcat", "strncat", "strchr", "strrchr",
  "strstr", "strdup", "strerror", "strspn", "strcspn")

const stdio = libc("<stdio.h>",
  "stdin", "stdout", "stderr", "EOF", "SEEK_SET", "SEEK_CUR", "SEEK_END",
  "printf", "fprintf", "sprintf", "snprintf", "sscanf", "puts", "fputs",
  "fputc", "putchar", "fopen", "fclose", "fflush", "fread", "fwrite",
  "fseek", "ftell", "feof", "ferror", "perror")

const math = libc("<math.h>",
  "M_E", "M_PI", "M_PI_2", "M_PI_4", "M_SQRT2", "M_LN2", "M_LN10",
  "INFINITY", "NAN", "HUGE_VAL", "sqrt", "cbrt", "pow", "exp", "exp2",
  "expm1", "log", "log2", "log10", "log1p", "sin", "cos", "tan", "asin",
  "acos", "atan", "atan2", "sinh", "cosh", "tanh", "floor", "ceil", "round",
  "trunc", "rint", "nearbyint", "lround", "llround", "lrint", "llrint",
  "fabs", "fmod", "remainder", "fmin", "fmax", "hypot", "copysign", "ldexp",
  "frexp", "modf", "sqrtf", "powf", "floorf", "ceilf", "roundf", "fabsf",
  "fmodf", "lroundf", "isnan", "isinf", "isfinite", "signbit")

const errno = libc("<errno.h>",
  "errno", "EPERM", "ENOENT", "ESRCH", "EINTR", "EIO", "ENXIO", "E2BIG",
  "EBADF", "ECHILD", "EAGAIN", "EWOULDBLOCK", "ENOMEM", "EACCES", "EFAULT",
  "EBUSY", "EEXIST", "EXDEV", "ENODEV", "ENOTDIR", "EISDIR", "EINVAL",
  "ENFILE", "EMFILE", "ENOTTY", "EFBIG", "ENOSPC", "ESPIPE", "EROFS",
  "EMLINK", "EPIPE", "EDOM", "ERANGE", "EDEADLK", "ENAMETOOLONG", "ENOSYS",
  "ENOTEMPTY", "ETIMEDOUT", "ECONNREFUSED", "ECONNRESET", "ECONNABORTED",
  "EINPROGRESS", "EALREADY", "ENOTCONN", "ENETUNREACH", "EHOSTUNREACH",
  "EADDRINUSE", "EPROTO", "ENOTSUP")

const cfloat = libc("<float.h>",
  "DBL_MAX", "DBL_MIN", "DBL_EPSILON", "FLT_MAX", "FLT_MIN", "FLT_EPSILON",
  "DBL_DIG", "FLT_DIG")

const pyref = @[
  py("Py_INCREF", c = "__NTC_INCREF"),
  py("Py_DECREF", c = "__NTC_DECREF"),
  py("Py_XINCREF", c = "__NTC_XINCREF"),
  py("Py_XDECREF", c = "__NTC_XDECREF"),
  py("Py_CLEAR", c = "__NTC_XDECREF"),
  py("Py_REFCNT"),
]

const pybuffer = @[
  py("PyBUF_MAX_NDIM"),
  py("PyBUF_SIMPLE"),
  py("PyBUF_WRITABLE"),
  py("PyBUF_WRITEABLE"),
  py("PyBUF_FORMAT"),
  py("PyBUF_ND"),
  py("PyBUF_STRIDES"),
  py("PyBUF_C_CONTIGUOUS"),
  py("PyBUF_F_CONTIGUOUS"),
  py("PyBUF_ANY_CONTIGUOUS"),
  py("PyBUF_INDIRECT"),
  py("PyBUF_CONTIG"),
  py("PyBUF_CONTIG_RO"),
  py("PyBUF_STRIDED"),
  py("PyBUF_STRIDED_RO"),
  py("PyBUF_RECORDS"),
  py("PyBUF_RECORDS_RO"),
  py("PyBUF_FULL"),
  py("PyBUF_FULL_RO"),
  py("PyBUF_READ"),
  py("PyBUF_WRITE"),
  py("PyObject_CheckBuffer"),
  py("PyObject_GetBuffer", exc = "-1"),
  py("PyBuffer_Release"),
  py("PyBuffer_FillInfo", exc = "-1"),
  py("PyBuffer_IsContiguous"),
]

const pybytes = @[
  py("PyBytes_FromString"),
  py("PyBytes_FromStringAndSize"),
  py("PyBytes_AsString", exc = "NULL"),
  py("PyBytes_AS_STRING", c = "PyBytes_AsString", exc = "NULL"),
  py("PyBytes_Size", exc = "-1"),
  py("PyBytes_GET_SIZE", c = "PyBytes_Size", exc = "-1"),
  py("PyBytes_AsStringAndSize", exc = "-1"),
  py("PyBytes_Check"),
  py("PyBytes_CheckExact"),
  py("PyByteArray_Check"),
  py("PyByteArray_AsString", exc = "NULL"),
  py("PyByteArray_AS_STRING", c = "PyByteArray_AsString", exc = "NULL"),
  py("PyByteArray_Size", exc = "-1"),
  py("PyByteArray_GET_SIZE", c = "PyByteArray_Size", exc = "-1"),
  py("PyByteArray_FromStringAndSize"),
]

const pyexc = @[
  py("PyErr_Clear"),
  py("PyErr_Occurred"),
  py("PyErr_SetString"),
  py("PyErr_SetObject"),
  py("PyErr_SetNone"),
  py("PyErr_NoMemory"),
  py("PyErr_CheckSignals", exc = "-1"),
  py("PyErr_Print"),
  py("PyErr_WriteUnraisable"),
  py("PyErr_ExceptionMatches"),
  py("PyErr_WarnEx", exc = "-1"),
]

const pycapsule = @[
  py("PyCapsule_New"),
  py("PyCapsule_GetPointer", exc = "NULL", check = true),
  py("PyCapsule_IsValid"),
  py("PyCapsule_GetName", exc = "NULL", check = true),
  py("PyCapsule_SetName", exc = "-1"),
  py("PyCapsule_SetPointer", exc = "-1"),
  py("PyCapsule_GetContext", exc = "NULL", check = true),
  py("PyCapsule_SetContext", exc = "-1"),
  py("PyCapsule_CheckExact"),
]

const pyunicode = @[
  py("PyUnicode_AsUTF8", c = "__ntc_as_utf8", exc = "NULL"),
  py("PyUnicode_AsUTF8AndSize", exc = "NULL"),
  py("PyUnicode_FromString"),
  py("PyUnicode_FromStringAndSize"),
  py("PyUnicode_DecodeUTF8"),
  py("PyUnicode_AsUTF8String"),
  py("PyUnicode_AsEncodedString"),
  py("PyUnicode_DecodeFSDefault"),
  py("PyUnicode_Check"),
  py("PyUnicode_GetLength", exc = "-1"),
]

const pymem = @[
  py("PyMem_Malloc"),
  py("PyMem_Calloc"),
  py("PyMem_Realloc"),
  py("PyMem_Free"),
]

const pymemoryview = @[
  py("PyMemoryView_FromMemory"),
  py("PyMemoryView_FromObject"),
  py("PyMemoryView_FromBuffer"),
  py("PyMemoryView_GetContiguous"),
  py("PyMemoryView_Check"),
]

const pyobject = @[
  py("PyObject_GetAttr"),
  py("PyObject_GetAttrString"),
  py("PyObject_SetAttr", exc = "-1"),
  py("PyObject_SetAttrString", exc = "-1"),
  py("PyObject_HasAttr"),
  py("PyObject_Repr"),
  py("PyObject_Str"),
  py("PyObject_Call"),
  py("PyObject_CallObject"),
  py("PyCallable_Check"),
  py("PyObject_IsTrue", exc = "-1"),
  py("PyObject_Hash", exc = "-1"),
  py("PyObject_Length", exc = "-1"),
  py("PyObject_Size", exc = "-1"),
  py("PyObject_TypeCheck", c = "__ntc_typecheck"),
  py("PyLong_FromVoidPtr"),
  py("PyLong_AsVoidPtr", exc = "NULL", check = true),
  py("Py_EQ"),
  py("Py_NE"),
  py("Py_LT"),
  py("Py_LE"),
  py("Py_GT"),
  py("Py_GE"),
]

const modules = {
  "libc.stdint": stdint, "libc.limits": limits, "libc.stdlib": stdlib,
  "libc.string": cstring, "libc.stdio": stdio, "libc.math": math,
  "libc.errno": errno, "libc.float": cfloat,
  "cpython.ref": pyref, "cpython.buffer": pyref & pybuffer,
  "cpython.bytes": pybytes, "cpython.bytearray": pybytes,
  "cpython.exc": pyref & pyexc, "cpython.pycapsule": pycapsule,
  "cpython.unicode": pyunicode, "cpython.mem": pymem,
  "cpython.memoryview": pyref & pybuffer & pymemoryview,
  "cpython.object": pyobject, "cpython.long": pyobject,
  "cpython": pyref & pybuffer & pybytes & pyexc & pycapsule & pyunicode &
    pymem & pymemoryview & pyobject,
}

var stdFuncs: Table[string, Table[string, StdFunc]]   # (by module, then name)

proc stdFunc*(stub, name: string): StdFunc =
  ## `name` of the stub's module (its name and no error, if the module
  ## does not declare it).
  if stdFuncs.len == 0:
    for (module, entries) in modules: stdFuncs[module] = entries.toTable
  stdFuncs.getOrDefault(stub.replace('/', '.')).getOrDefault(name,
    StdFunc(c: name))
