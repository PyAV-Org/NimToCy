## Cython's own modules, as the C backend declares them: `libc.*` from the C
## headers, and `cpython.*` as far as the limited API has it (a macro that is
## not in it is declared under the name of the function that is).

import std/[strutils, tables]

const stdint = """
cdef extern from "<stdint.h>" nogil:
    ctypedef signed char int8_t
    ctypedef short int16_t
    ctypedef int int32_t
    ctypedef long long int64_t
    ctypedef unsigned char uint8_t
    ctypedef unsigned short uint16_t
    ctypedef unsigned int uint32_t
    ctypedef unsigned long long uint64_t
    ctypedef Py_ssize_t intptr_t
    ctypedef size_t uintptr_t
    ctypedef long long intmax_t
    ctypedef unsigned long long uintmax_t
    int8_t INT8_MIN
    int8_t INT8_MAX
    int16_t INT16_MIN
    int16_t INT16_MAX
    int32_t INT32_MIN
    int32_t INT32_MAX
    int64_t INT64_MIN
    int64_t INT64_MAX
    uint8_t UINT8_MAX
    uint16_t UINT16_MAX
    uint32_t UINT32_MAX
    uint64_t UINT64_MAX
    intptr_t INTPTR_MIN
    intptr_t INTPTR_MAX
    uintptr_t UINTPTR_MAX
    intmax_t INTMAX_MIN
    intmax_t INTMAX_MAX
    uintmax_t UINTMAX_MAX
    Py_ssize_t PTRDIFF_MIN
    Py_ssize_t PTRDIFF_MAX
    size_t SIZE_MAX
"""

const stdbool = """
cdef extern from "<stdbool.h>" nogil:
    ctypedef bint bool
"""

const stddef = """
cdef extern from "<stddef.h>" nogil:
    ctypedef Py_ssize_t ptrdiff_t
    ctypedef size_t size_t
    ctypedef int wchar_t
"""

const limits = """
cdef extern from "<limits.h>" nogil:
    int CHAR_BIT
    int SCHAR_MIN
    int SCHAR_MAX
    int UCHAR_MAX
    int CHAR_MIN
    int CHAR_MAX
    int SHRT_MIN
    int SHRT_MAX
    int USHRT_MAX
    int INT_MIN
    int INT_MAX
    unsigned int UINT_MAX
    long LONG_MIN
    long LONG_MAX
    unsigned long ULONG_MAX
    long long LLONG_MIN
    long long LLONG_MAX
    unsigned long long ULLONG_MAX
"""

const stdlib = """
cdef extern from "<stdlib.h>" nogil:
    void *malloc(size_t size)
    void *calloc(size_t count, size_t size)
    void *realloc(void *p, size_t size)
    void free(void *p)
    void abort()
    void exit(int status)
    int atoi(const char *s)
    long atol(const char *s)
    long long atoll(const char *s)
    double atof(const char *s)
    long strtol(const char *s, char **end, int base)
    unsigned long strtoul(const char *s, char **end, int base)
    long long strtoll(const char *s, char **end, int base)
    unsigned long long strtoull(const char *s, char **end, int base)
    double strtod(const char *s, char **end)
    char *getenv(const char *name)
    int abs(int x)
    long labs(long x)
    long long llabs(long long x)
    int rand()
    void srand(unsigned int seed)
    void qsort(void *base, size_t count, size_t size, int (*compare)(const void *, const void *))
    int RAND_MAX
    int EXIT_SUCCESS
    int EXIT_FAILURE
"""

const cstring = """
cdef extern from "<string.h>" nogil:
    void *memcpy(void *dst, const void *src, size_t n)
    void *memmove(void *dst, const void *src, size_t n)
    void *memset(void *dst, int c, size_t n)
    int memcmp(const void *a, const void *b, size_t n)
    void *memchr(const void *s, int c, size_t n)
    size_t strlen(const char *s)
    int strcmp(const char *a, const char *b)
    int strncmp(const char *a, const char *b, size_t n)
    char *strcpy(char *dst, const char *src)
    char *strncpy(char *dst, const char *src, size_t n)
    char *strcat(char *dst, const char *src)
    char *strncat(char *dst, const char *src, size_t n)
    char *strchr(const char *s, int c)
    char *strrchr(const char *s, int c)
    char *strstr(const char *s, const char *sub)
    char *strdup(const char *s)
    char *strerror(int code)
    size_t strspn(const char *s, const char *accept)
    size_t strcspn(const char *s, const char *reject)
"""

const stdio = """
cdef extern from "<stdio.h>" nogil:
    ctypedef struct FILE:
        pass
    FILE *stdin
    FILE *stdout
    FILE *stderr
    int EOF
    int SEEK_SET
    int SEEK_CUR
    int SEEK_END
    int printf(const char *format, ...)
    int fprintf(FILE *f, const char *format, ...)
    int sprintf(char *s, const char *format, ...)
    int snprintf(char *s, size_t n, const char *format, ...)
    int sscanf(const char *s, const char *format, ...)
    int puts(const char *s)
    int fputs(const char *s, FILE *f)
    int fputc(int c, FILE *f)
    int putchar(int c)
    FILE *fopen(const char *path, const char *mode)
    int fclose(FILE *f)
    int fflush(FILE *f)
    size_t fread(void *p, size_t size, size_t count, FILE *f)
    size_t fwrite(const void *p, size_t size, size_t count, FILE *f)
    int fseek(FILE *f, long offset, int whence)
    long ftell(FILE *f)
    int feof(FILE *f)
    int ferror(FILE *f)
    void perror(const char *s)
"""

const math = """
cdef extern from "<math.h>" nogil:
    double M_E
    double M_PI
    double M_PI_2
    double M_PI_4
    double M_SQRT2
    double M_LN2
    double M_LN10
    float INFINITY
    float NAN
    double HUGE_VAL
    double sqrt(double x)
    double cbrt(double x)
    double pow(double x, double y)
    double exp(double x)
    double exp2(double x)
    double expm1(double x)
    double log(double x)
    double log2(double x)
    double log10(double x)
    double log1p(double x)
    double sin(double x)
    double cos(double x)
    double tan(double x)
    double asin(double x)
    double acos(double x)
    double atan(double x)
    double atan2(double y, double x)
    double sinh(double x)
    double cosh(double x)
    double tanh(double x)
    double floor(double x)
    double ceil(double x)
    double round(double x)
    double trunc(double x)
    double rint(double x)
    double nearbyint(double x)
    long lround(double x)
    long long llround(double x)
    long lrint(double x)
    long long llrint(double x)
    double fabs(double x)
    double fmod(double x, double y)
    double remainder(double x, double y)
    double fmin(double x, double y)
    double fmax(double x, double y)
    double hypot(double x, double y)
    double copysign(double x, double y)
    double ldexp(double x, int e)
    double frexp(double x, int *e)
    double modf(double x, double *whole)
    float sqrtf(float x)
    float powf(float x, float y)
    float floorf(float x)
    float ceilf(float x)
    float roundf(float x)
    float fabsf(float x)
    float fmodf(float x, float y)
    long lroundf(float x)
    bint isnan(double x)
    bint isinf(double x)
    bint isfinite(double x)
    bint signbit(double x)
"""

const errno = """
cdef extern from "<errno.h>" nogil:
    int errno
    int EPERM
    int ENOENT
    int ESRCH
    int EINTR
    int EIO
    int ENXIO
    int E2BIG
    int EBADF
    int ECHILD
    int EAGAIN
    int EWOULDBLOCK
    int ENOMEM
    int EACCES
    int EFAULT
    int EBUSY
    int EEXIST
    int EXDEV
    int ENODEV
    int ENOTDIR
    int EISDIR
    int EINVAL
    int ENFILE
    int EMFILE
    int ENOTTY
    int EFBIG
    int ENOSPC
    int ESPIPE
    int EROFS
    int EMLINK
    int EPIPE
    int EDOM
    int ERANGE
    int EDEADLK
    int ENAMETOOLONG
    int ENOSYS
    int ENOTEMPTY
    int ETIMEDOUT
    int ECONNREFUSED
    int ECONNRESET
    int ECONNABORTED
    int EINPROGRESS
    int EALREADY
    int ENOTCONN
    int ENETUNREACH
    int EHOSTUNREACH
    int EADDRINUSE
    int EPROTO
    int ENOTSUP
"""

const cfloat = """
cdef extern from "<float.h>" nogil:
    double DBL_MAX
    double DBL_MIN
    double DBL_EPSILON
    float FLT_MAX
    float FLT_MIN
    float FLT_EPSILON
    int DBL_DIG
    int FLT_DIG
"""

const pyref = """
cdef extern from *:
    ctypedef struct PyObject:
        pass
    ctypedef struct PyTypeObject:
        pass
    void Py_INCREF "__NTC_INCREF"(object o)
    void Py_DECREF "__NTC_DECREF"(object o)
    void Py_XINCREF "__NTC_XINCREF"(PyObject *o)
    void Py_XDECREF "__NTC_XDECREF"(PyObject *o)
    void Py_CLEAR "__NTC_XDECREF"(PyObject *o)
    Py_ssize_t Py_REFCNT(object o)
"""

const pybuffer = """
cdef extern from *:
    ctypedef struct Py_buffer:
        void *buf
        PyObject *obj
        Py_ssize_t len
        Py_ssize_t itemsize
        bint readonly
        int ndim
        char *format
        Py_ssize_t *shape
        Py_ssize_t *strides
        Py_ssize_t *suboffsets
        void *internal
    enum:
        PyBUF_MAX_NDIM
        PyBUF_SIMPLE
        PyBUF_WRITABLE
        PyBUF_WRITEABLE
        PyBUF_FORMAT
        PyBUF_ND
        PyBUF_STRIDES
        PyBUF_C_CONTIGUOUS
        PyBUF_F_CONTIGUOUS
        PyBUF_ANY_CONTIGUOUS
        PyBUF_INDIRECT
        PyBUF_CONTIG
        PyBUF_CONTIG_RO
        PyBUF_STRIDED
        PyBUF_STRIDED_RO
        PyBUF_RECORDS
        PyBUF_RECORDS_RO
        PyBUF_FULL
        PyBUF_FULL_RO
        PyBUF_READ
        PyBUF_WRITE
    bint PyObject_CheckBuffer(object o)
    int PyObject_GetBuffer(object o, Py_buffer *view, int flags) except -1
    void PyBuffer_Release(Py_buffer *view)
    int PyBuffer_FillInfo(Py_buffer *view, object o, void *buf, Py_ssize_t len, int readonly, int flags) except -1
    bint PyBuffer_IsContiguous(const Py_buffer *view, char order)
"""

const pybytes = """
cdef extern from *:
    bytes PyBytes_FromString(const char *s)
    bytes PyBytes_FromStringAndSize(const char *s, Py_ssize_t len)
    char *PyBytes_AsString(object o) except NULL
    char *PyBytes_AS_STRING "PyBytes_AsString"(object o) except NULL
    Py_ssize_t PyBytes_Size(object o) except -1
    Py_ssize_t PyBytes_GET_SIZE "PyBytes_Size"(object o) except -1
    int PyBytes_AsStringAndSize(object o, char **s, Py_ssize_t *len) except -1
    bint PyBytes_Check(object o)
    bint PyBytes_CheckExact(object o)
    bint PyByteArray_Check(object o)
    char *PyByteArray_AsString(object o) except NULL
    char *PyByteArray_AS_STRING "PyByteArray_AsString"(object o) except NULL
    Py_ssize_t PyByteArray_Size(object o) except -1
    Py_ssize_t PyByteArray_GET_SIZE "PyByteArray_Size"(object o) except -1
    object PyByteArray_FromStringAndSize(const char *s, Py_ssize_t len)
"""

const pyexc = """
cdef extern from *:
    void PyErr_Clear()
    PyObject *PyErr_Occurred()
    void PyErr_SetString(object kind, const char *message)
    void PyErr_SetObject(object kind, object value)
    void PyErr_SetNone(object kind)
    PyObject *PyErr_NoMemory()
    int PyErr_CheckSignals() except -1
    void PyErr_Print()
    void PyErr_WriteUnraisable(object o)
    bint PyErr_ExceptionMatches(object kind)
    int PyErr_WarnEx(object category, const char *message, Py_ssize_t level) except -1
"""

const pycapsule = """
cdef extern from *:
    ctypedef void (*PyCapsule_Destructor)(object o)
    object PyCapsule_New(void *p, const char *name, PyCapsule_Destructor destructor)
    void *PyCapsule_GetPointer(object capsule, const char *name) except? NULL
    bint PyCapsule_IsValid(object capsule, const char *name)
    const char *PyCapsule_GetName(object capsule) except? NULL
    int PyCapsule_SetName(object capsule, const char *name) except -1
    int PyCapsule_SetPointer(object capsule, void *p) except -1
    void *PyCapsule_GetContext(object capsule) except? NULL
    int PyCapsule_SetContext(object capsule, void *context) except -1
    bint PyCapsule_CheckExact(object o)
"""

const pyunicode = """
cdef extern from *:
    const char *PyUnicode_AsUTF8 "__ntc_as_utf8"(object o) except NULL
    const char *PyUnicode_AsUTF8AndSize(object o, Py_ssize_t *size) except NULL
    str PyUnicode_FromString(const char *s)
    str PyUnicode_FromStringAndSize(const char *s, Py_ssize_t size)
    str PyUnicode_DecodeUTF8(const char *s, Py_ssize_t size, const char *errors)
    bytes PyUnicode_AsUTF8String(object o)
    bytes PyUnicode_AsEncodedString(object o, const char *encoding, const char *errors)
    str PyUnicode_DecodeFSDefault(const char *s)
    bint PyUnicode_Check(object o)
    Py_ssize_t PyUnicode_GetLength(object o) except -1
"""

const pymem = """
cdef extern from *:
    void *PyMem_Malloc(size_t n)
    void *PyMem_Calloc(size_t count, size_t n)
    void *PyMem_Realloc(void *p, size_t n)
    void PyMem_Free(void *p)
"""

const pymemoryview = """
cdef extern from *:
    object PyMemoryView_FromMemory(char *mem, Py_ssize_t size, int flags)
    object PyMemoryView_FromObject(object o)
    object PyMemoryView_FromBuffer(const Py_buffer *view)
    object PyMemoryView_GetContiguous(object o, int buffertype, char order)
    bint PyMemoryView_Check(object o)
"""

const pyobject = """
cdef extern from *:
    object PyObject_GetAttr(object o, object name)
    object PyObject_GetAttrString(object o, const char *name)
    int PyObject_SetAttr(object o, object name, object v) except -1
    int PyObject_SetAttrString(object o, const char *name, object v) except -1
    bint PyObject_HasAttr(object o, object name)
    object PyObject_Repr(object o)
    object PyObject_Str(object o)
    object PyObject_Call(object f, object args, object kw)
    object PyObject_CallObject(object f, object args)
    bint PyCallable_Check(object o)
    int PyObject_IsTrue(object o) except -1
    Py_hash_t PyObject_Hash(object o) except -1
    Py_ssize_t PyObject_Length(object o) except -1
    Py_ssize_t PyObject_Size(object o) except -1
    bint PyObject_TypeCheck "__ntc_typecheck"(object o, object tp)
    object PyLong_FromVoidPtr(void *p)
    void *PyLong_AsVoidPtr(object o) except? NULL
    int Py_EQ
    int Py_NE
    int Py_LT
    int Py_LE
    int Py_GT
    int Py_GE
"""

const table = {
  "libc.stdint": stdint, "libc.stdbool": stdbool, "libc.stddef": stddef,
  "libc.limits": limits, "libc.stdlib": stdlib, "libc.string": cstring,
  "libc.stdio": stdio, "libc.math": math, "libc.errno": errno,
  "libc.float": cfloat,
  "cpython.ref": pyref, "cpython.buffer": pyref & pybuffer,
  "cpython.bytes": pybytes, "cpython.bytearray": pybytes,
  "cpython.exc": pyref & pyexc, "cpython.pycapsule": pycapsule,
  "cpython.unicode": pyunicode, "cpython.mem": pymem,
  "cpython.memoryview": pyref & pybuffer & pymemoryview,
  "cpython.object": pyobject, "cpython.long": pyobject,
  "cpython": pyref & pybuffer & pybytes & pyexc & pycapsule & pyunicode &
    pymem & pymemoryview & pyobject,
}.toTable

proc stdPxd*(module: string): string =
  ## The `.pxd` of one of Cython's own modules, "" for any other.
  if module in table: return table[module]
  if module in ["libc", "cython", "cpython.version"]: return "\n"
  if module.startsWith("libc.") or module.startsWith("cpython."):
    return "\n"   # nothing the backend knows: its names are then unknown
  ""
