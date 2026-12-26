/* nimext's runtime: what every module it compiles to C starts with. One
   generated .c serves three targets, by what the build defines (a PyAV
   wheel's setup.py picks; see the README's "The C Back End"):
   - Py_TARGET_ABI3T (today's): the free-threaded stable ABI of Python
     3.15 and later (abi3t, PEP 803), opaque objects, one binary for the
     build with the GIL and the one without.
   - Py_LIMITED_API alone, below 0x030f0000: the stable ABI of that
     version (PyAV builds 0x030c0000, against 3.12's headers, for 3.12,
     3.13 and 3.14 with the GIL).
   - Neither: the full API of whatever CPython's headers these are,
     version-specific (PyAV builds this against 3.14t's headers, free-
     threaded).
   Left to itself (no macro the build gave), abi3t is the default from
   3.15's headers on, the full API below. */
#if !defined(Py_TARGET_ABI3T) && !defined(Py_LIMITED_API)
#include <patchlevel.h>
#if PY_VERSION_HEX >= 0x030f0000
#define Py_TARGET_ABI3T 0x030f0000
#endif
#endif
#include <Python.h>
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <math.h>
#include <limits.h>

/* The stable ABI of 3.12 to 3.14, with the GIL: its headers make
   `Py_INCREF`, `Py_DECREF`, `Py_XINCREF`, `Py_XDECREF`, `Py_NewRef` and
   `Py_XNewRef` calls into Python, for a debug build's count of
   references. Here they are inline again, as the full API has them: an
   object's count is in the stable ABI there, and 3.12, 3.13 and 3.14 on
   64 bits alike take one whose low 32 bits are negative, as an int32,
   for immortal (which neither changes). One that falls to zero is
   `_Py_Dealloc`'s, as the full API's (which the stable ABI exports for
   its own macros, python3.dll too). (A debug Python's total of references
   is then off: only that count.)
   NIMEXT_CALL_REFCOUNT keeps the headers' calls. */
#if defined(Py_LIMITED_API) && !defined(Py_TARGET_ABI3T) && \
    !defined(Py_GIL_DISABLED) && Py_LIMITED_API + 0 >= 0x030c0000 && \
    SIZEOF_VOID_P == 8 && !defined(NIMEXT_CALL_REFCOUNT)
static inline void __ntc_incref(PyObject *o) {
  if ((int32_t)o->ob_refcnt >= 0) o->ob_refcnt++;
}
static inline void __ntc_decref(PyObject *o) {
  if ((int32_t)o->ob_refcnt < 0) return;
  if (--o->ob_refcnt == 0) _Py_Dealloc(o);
}
static inline void __ntc_xincref(PyObject *o) { if (o) __ntc_incref(o); }
static inline void __ntc_xdecref(PyObject *o) { if (o) __ntc_decref(o); }
static inline PyObject *__ntc_newref(PyObject *o) { __ntc_incref(o); return o; }
static inline PyObject *__ntc_xnewref(PyObject *o) { __ntc_xincref(o); return o; }
#undef Py_INCREF
#undef Py_DECREF
#undef Py_XINCREF
#undef Py_XDECREF
#undef Py_NewRef
#undef Py_XNewRef
#define Py_INCREF(o) __ntc_incref((PyObject *)(o))
#define Py_DECREF(o) __ntc_decref((PyObject *)(o))
#define Py_XINCREF(o) __ntc_xincref((PyObject *)(o))
#define Py_XDECREF(o) __ntc_xdecref((PyObject *)(o))
#define Py_NewRef(o) __ntc_newref((PyObject *)(o))
#define Py_XNewRef(o) __ntc_xnewref((PyObject *)(o))
#endif

/* Whether a piece of the API that arrived in CPython `maj.min` is here:
   always, under abi3t (which has 3.15's); by Py_LIMITED_API's own value,
   under the stable ABI of an older version (its headers have nothing
   later anyway); else by the headers' own version (the full API, as new
   as they are). */
#if defined(Py_TARGET_ABI3T)
#define __NTC_SINCE(maj, min) 1
#elif defined(Py_LIMITED_API)
#define __NTC_SINCE(maj, min) (Py_LIMITED_API >= ((maj) << 24 | (min) << 16))
#else
#define __NTC_SINCE(maj, min) (PY_VERSION_HEX >= ((maj) << 24 | (min) << 16))
#endif
#define __NTC_HAVE_312 __NTC_SINCE(3, 12)
#define __NTC_HAVE_313 __NTC_SINCE(3, 13)
#define __NTC_HAVE_314 __NTC_SINCE(3, 14)

/* Python 3.11, the oldest: by its full API alone (its stable ABI has no
   vectorcall, which a call here is). What 3.12 added and the rest of this
   file names is made of 3.11's own here: a member's names, which 3.11 has
   in structmember.h under older ones; and the exception that is raised,
   as one object. (A class's fields after its base's, by a relative
   offset: see `__ntc_type_new`.) */
#if !__NTC_HAVE_312
#if defined(Py_LIMITED_API) || PY_VERSION_HEX < 0x030b0000
#error "nimext: Python 3.11 by its full API (no Py_LIMITED_API); the stable ABI from 3.12"
#endif
#include <structmember.h>
#define Py_T_OBJECT_EX T_OBJECT_EX
#define Py_T_PYSSIZET T_PYSSIZET
#define Py_READONLY READONLY
#define Py_RELATIVE_OFFSET 8
static inline PyObject *PyErr_GetRaisedException(void) {
  PyObject *t, *v, *tb;
  PyErr_Fetch(&t, &v, &tb);
  if (!t) return NULL;
  PyErr_NormalizeException(&t, &v, &tb);
  if (tb) PyException_SetTraceback(v, tb);
  Py_DECREF(t);
  Py_XDECREF(tb);
  return v;
}
static inline void PyErr_SetRaisedException(PyObject *exc) {
  if (!exc) { PyErr_Clear(); return; }
  PyErr_Restore(Py_NewRef((PyObject *)Py_TYPE(exc)), exc, PyException_GetTraceback(exc));
}
#endif

/* What every module of a run has alike, its cold helpers (__NTC_SHARED)
   and the values that are the same for all of Python (__NTC_SHARED_DATA):
   one copy, the linker's, when the modules are linked together (as in a
   bundle). With GCC or Clang, weak hidden symbols; with MSVC or clang-cl,
   COMDATs the linker picks one of ("inline", but not inlined: the cold
   path's own, as weak ones are). Static with NIMEXT_STATIC_RUNTIME, or
   MinGW, where one module alone keeps only what it uses without LTO. */
#if defined(NIMEXT_STATIC_RUNTIME)
#define __NTC_SHARED static
#define __NTC_SHARED_DATA static
#elif defined(_MSC_VER)
#define __NTC_SHARED __declspec(noinline) __inline
#define __NTC_SHARED_DATA __declspec(selectany)
#elif (defined(__GNUC__) || defined(__clang__)) && !defined(_WIN32)
#define __NTC_SHARED __attribute__((weak, visibility("hidden")))
#define __NTC_SHARED_DATA __attribute__((weak, visibility("hidden")))
#else
#define __NTC_SHARED static
#define __NTC_SHARED_DATA static
#endif

/* None itself (its address, not only its value) is a few generated
   constant tables' (see emit.nim's constTuple): one variable for it,
   whichever target, so they need no target of their own. Below abi3t,
   `__ntc_start` below sets it to Py_None directly, no call needed. */
/* A proc that other modules of the run call: static, and theirs a pointer
   its module's exports give; with NIMEXT_BUNDLE, where every module of the
   run is linked into one binary, a function of that binary, hidden from
   others, which each calls as C calls one (and the linker may inline).
   So is where a class keeps its data, for a module of an import cycle
   with its own, which otherwise looks it up as it first needs it. */
#if !defined(NIMEXT_BUNDLE)
#define __NTC_XSTATIC static
#elif (defined(__GNUC__) || defined(__clang__)) && !defined(_WIN32)
#define __NTC_XSTATIC __attribute__((visibility("hidden")))
#else
#define __NTC_XSTATIC
#endif
__NTC_SHARED_DATA PyObject *__ntc_none = NULL;
#ifdef Py_TARGET_ABI3T
/* True, False and NotImplemented too are a call each under abi3t
   (Py_GetConstantBorrowed): they, and None, are read once, when the
   module is made, and are the same objects for as long as Python runs. */
__NTC_SHARED_DATA PyObject *__ntc_true = NULL, *__ntc_false = NULL, *__ntc_notimpl = NULL;
#undef Py_None
#define Py_None __ntc_none
#undef Py_True
#define Py_True __ntc_true
#undef Py_False
#define Py_False __ntc_false
#undef Py_NotImplemented
#define Py_NotImplemented __ntc_notimpl
#undef Py_IsNone
#define Py_IsNone(x) ((x) == __ntc_none)
#undef Py_IsTrue
#define Py_IsTrue(x) ((x) == __ntc_true)
#undef Py_IsFalse
#define Py_IsFalse(x) ((x) == __ntc_false)
/* Whether this Python is free-threaded, as `sys.abiflags` says ("t"),
   where a dict's lock is needed. (Without the flags: taken to be.) */
__NTC_SHARED_DATA int __ntc_ft = 1;
#elif defined(Py_GIL_DISABLED)
#define __ntc_ft 1   /* the full API, built against a free-threaded Python */
#else
#define __ntc_ft 0   /* the full API with the GIL, or 3.12's stable ABI */
#endif

/* ---- compatibility: what abi3t's API has that an older target lacks --
   (the stable ABI of 3.12, or the full API of a CPython before each
   arrived); each shimmed to behave as the real one does. */
#if !__NTC_HAVE_313
static inline int PyDict_GetItemRef(PyObject *d, PyObject *k, PyObject **out) {
  PyObject *v;
  if (!PyDict_Check(d)) { PyErr_BadInternalCall(); *out = NULL; return -1; }
  v = PyDict_GetItemWithError(d, k);
  if (v) { *out = Py_NewRef(v); return 1; }
  *out = NULL;
  return PyErr_Occurred() ? -1 : 0;
}
static inline int PyObject_GetOptionalAttr(PyObject *o, PyObject *name, PyObject **out) {
  *out = PyObject_GetAttr(o, name);
  if (*out) return 1;
  if (!PyErr_ExceptionMatches(PyExc_AttributeError)) return -1;
  PyErr_Clear();
  return 0;
}
static inline int PyObject_GetOptionalAttrString(PyObject *o, const char *name, PyObject **out) {
  *out = PyObject_GetAttrString(o, name);
  if (*out) return 1;
  if (!PyErr_ExceptionMatches(PyExc_AttributeError)) return -1;
  PyErr_Clear();
  return 0;
}
static inline int PyObject_HasAttrWithError(PyObject *o, PyObject *name) {
  PyObject *v;
  int r = PyObject_GetOptionalAttr(o, name, &v);
  Py_XDECREF(v);
  return r;
}
static inline PyObject *PyList_GetItemRef(PyObject *l, Py_ssize_t i) {
  PyObject *v = PyList_GetItem(l, i);
  return v ? Py_NewRef(v) : NULL;
}
static inline int PyUnicode_Equal(PyObject *a, PyObject *b) {
  int c = PyUnicode_Compare(a, b);
  return (c == -1 && PyErr_Occurred()) ? -1 : c == 0;
}
/* A no-op, as these are when the GIL is always held (3.12's stable ABI
   never runs free-threaded); the full API of a free-threaded build has
   its own, which do the locking. */
#define Py_BEGIN_CRITICAL_SECTION(op) {
#define Py_END_CRITICAL_SECTION() }
#endif
/* A critical section of nimext's own (`with lock(x)`-like code, which holds
   it across gotos): CPython's where a build may run free-threaded (abi3t,
   or the full API of a free-threaded Python); else nothing at all, as the
   GIL is always held, and with the GIL CPython's struct is incomplete. */
#if defined(Py_TARGET_ABI3T) || defined(Py_GIL_DISABLED)
typedef PyCriticalSection __ntc_cs;
#define __ntc_cs_begin(c, o) PyCriticalSection_Begin(c, o)
#define __ntc_cs_end(c) PyCriticalSection_End(c)
#else
typedef struct { char __ntc_unused; } __ntc_cs;
#define __ntc_cs_begin(c, o) ((void)(c), (void)(o))
#define __ntc_cs_end(c) ((void)(c))
#endif
#if !__NTC_HAVE_314
static inline int PyIter_NextItem(PyObject *it, PyObject **out) {
  *out = PyIter_Next(it);
  return *out ? 1 : (PyErr_Occurred() ? -1 : 0);
}
#endif
#if defined(Py_LIMITED_API) && !defined(Py_TARGET_ABI3T)
/* Not in the limited API at any version. Resurrection is handled as the
   real one does it, but through Py_REFCNT/Py_SET_REFCNT: a heap type's
   own fields are opaque here. Only for a type nimext made with
   PyType_FromSpec, which PyType_GetSlot requires. */
static int PyObject_CallFinalizerFromDealloc(PyObject *self) {
  Py_ssize_t left;
  destructor finalize = (destructor)PyType_GetSlot(Py_TYPE(self), Py_tp_finalize);
  if (!finalize) return 0;
  Py_SET_REFCNT(self, 1);
  finalize(self);
  left = Py_REFCNT(self) - 1;
  Py_SET_REFCNT(self, left);
  return left == 0 ? 0 : -1;
}
#endif

#if defined(__GNUC__) || defined(__clang__)
#define __ntc_likely(x) __builtin_expect(!!(x), 1)
#define __ntc_unlikely(x) __builtin_expect(!!(x), 0)
#define __NTC_UNUSED __attribute__((unused))
#define __ntc_popcount(x) __builtin_popcountll(x)
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wunused-variable"
#pragma GCC diagnostic ignored "-Wunused-label"
#pragma GCC diagnostic ignored "-Wunused-but-set-variable"
#pragma GCC diagnostic ignored "-Wtype-limits"
#if defined(__clang__)
#pragma clang diagnostic ignored "-Wtautological-compare"
#pragma clang diagnostic ignored "-Wtautological-constant-out-of-range-compare"
#pragma clang diagnostic ignored "-Wunknown-warning-option"
#pragma clang diagnostic ignored "-Wparentheses-equality"
#pragma clang diagnostic ignored "-Wincompatible-pointer-types-discards-qualifiers"
#else
#pragma GCC diagnostic ignored "-Wdiscarded-qualifiers"
#endif
#else
#define __ntc_likely(x) (x)
#define __ntc_unlikely(x) (x)
#define __NTC_UNUSED
/* (the bits set: a set's members; MSVC has no builtin of all its targets) */
static __inline int __ntc_popcount(unsigned long long x) {
  int n = 0;
  for (; x; x &= x - 1) n++;
  return n;
}
#if defined(_MSC_VER)
#pragma warning(disable: 4102)   /* an unreferenced label */
#endif
#endif

/* bitops' `fastLog2`: the index of the highest bit set, -1 of none. */
static __inline int __ntc_log2(unsigned long long x) {
  int r = -1;
  for (; x; x >>= 1) r++;
  return r;
}
/* A set too big for an integer (a `set[char]`), as Nim's C has one: its
   bytes, the first value's bit the first byte's lowest. */
#define __NTC_BSET_HAS(b, i) ((((b)[(i) >> 3]) >> ((i) & 7)) & 1)
static __inline Py_ssize_t __ntc_bset_card(const uint8_t *b, Py_ssize_t n) {
  Py_ssize_t r = 0, i;
  for (i = 0; i < n; i++) r += __ntc_popcount(b[i]);
  return r;
}
static __inline int __ntc_bset_le(const uint8_t *a, const uint8_t *b, Py_ssize_t n) {
  Py_ssize_t i;
  for (i = 0; i < n; i++)
    if (a[i] & ~b[i]) return 0;
  return 1;
}
/* `a + b` (0), `a * b` (1) or `a - b` (2) of two sets of `n` bytes. */
static __inline void __ntc_bset_op(uint8_t *r, const uint8_t *a, const uint8_t *b,
                                   Py_ssize_t n, int op) {
  Py_ssize_t i;
  for (i = 0; i < n; i++)
    r[i] = (uint8_t)(op == 0 ? a[i] | b[i] : op == 1 ? a[i] & b[i] : a[i] & ~b[i]);
}

static PyObject *__ntc_m;          /* the module */
static PyObject *__ntc_d;          /* its dict */
__NTC_SHARED_DATA PyObject *__ntc_builtins = NULL;   /* the builtins module */
__NTC_SHARED_DATA PyObject *__ntc_empty_tuple = NULL;
static PyObject *__ntc_modname;    /* its __name__ */
static const char *__ntc_filename; /* the .py the line numbers are of */
static PyObject *__ntc_tb_cache;   /* line -> code object */
static PyObject *__ntc_tb_globals;   /* (the globals an entry is made in) */
__NTC_SHARED_DATA PyObject *__ntc_MethodType = NULL;
/* Where the data of a closure, function or generator starts in it: the
   same for each, as they derive from `object` alone. */
__NTC_SHARED_DATA Py_ssize_t __ntc_obj_off = 0;
static PyObject *__ntc_FuncType;   /* functions that bind as methods */
static PyObject *__ntc_GenType;
static PyObject *__ntc_BoxType;

#define __NTC_INCREF(o) Py_INCREF((PyObject *)(o))
#define __NTC_DECREF(o) Py_DECREF((PyObject *)(o))
#define __NTC_XINCREF(o) Py_XINCREF((PyObject *)(o))
#define __NTC_XDECREF(o) Py_XDECREF((PyObject *)(o))
#define __NTC_CLEAR(v) do { PyObject *__o = (PyObject *)(v); (v) = NULL; Py_XDECREF(__o); } while (0)
/* (None is immortal, from 3.12 on: a reference to it is taken and given
   back of no call, which Py_INCREF and Py_DECREF are in abi3t) */
#define __NTC_SET(v, n) do { PyObject *__o = (PyObject *)(v); (v) = (n); \
  if (__o != Py_None) Py_XDECREF(__o); } while (0)
#define __NTC_NONE Py_None

typedef PyObject *(*__ntc_fastfn)(PyObject *, PyObject *const *, Py_ssize_t, PyObject *);

/* ---- integers ------------------------------------------------------- */

#define __NTC_SIGNED(T) (((T)-1) < (T)1)
/* (PyLong_FromSsize_t of any that it holds: it is the quickest, of small
   ints most, in 3.15) */
#define __NTC_FROM_INT(T, x) \
  ((__NTC_SIGNED(T) ? sizeof(T) <= sizeof(Py_ssize_t) : sizeof(T) < sizeof(Py_ssize_t)) \
   ? PyLong_FromSsize_t((Py_ssize_t)(T)(x)) \
   : __NTC_SIGNED(T) ? PyLong_FromLongLong((long long)(T)(x)) \
   : PyLong_FromUnsignedLongLong((unsigned long long)(T)(x)))
#define __NTC_FROM_LL(x) __NTC_FROM_INT(long long, x)
#define __NTC_FROM_ULL(x) __NTC_FROM_INT(unsigned long long, x)

/* Methods of a str and a dict that C does in one call, as Cython has them.
   Any other object (a subclass, or None) is asked for its method by name,
   with Python's own errors. */
/* args[0].name(args[1:]) of a builtin type tp: its own method um, when
   args[0] is a tp and not a subclass's (which may have its own) */
static PyObject *__ntc_call_meth(PyObject *um, PyTypeObject *tp, PyObject *name,
                                 PyObject *const *args, size_t n, PyObject *kw) {
  if (um && Py_IS_TYPE(args[0], tp)) return PyObject_Vectorcall(um, args, n, kw);
  return PyObject_VectorcallMethod(name, args, n, kw);
}

static PyObject *__ntc_callm(PyObject *name, PyObject *o, PyObject *a, PyObject *b) {
  PyObject *v[3] = {o, a, b};
  return PyObject_VectorcallMethod(name, v, 1 + (a != NULL) + (b != NULL), NULL);
}

/* A str's methods, of a str and arguments that nimext has for `str`s (which
   Cython calls at once too: a `str` of its is one, of no look). None's
   is Python's AttributeError; the PyUnicode_ functions refuse any other
   object that is no str. (x_str: x is a literal, of no look either) */
static inline int __ntc_str_tailmatch(PyObject *s, PyObject *x, int x_str, int dir,
                                      PyObject *name) {
  PyObject *r;
  int t;
  if (s != Py_None && (x_str || PyUnicode_Check(x)))   /* (x: or a tuple) */
    return (int)PyUnicode_Tailmatch(s, x, 0, PY_SSIZE_T_MAX, dir);
  r = __ntc_callm(name, s, x, NULL);
  if (!r) return -1;
  t = PyObject_IsTrue(r);
  Py_DECREF(r);
  return t;
}

/* s.find(x), s.rfind(x) (dir 0), s.count(x): -2 for an error */
static inline Py_ssize_t __ntc_str_find(PyObject *s, PyObject *x, int x_str, int dir,
                                         PyObject *name) {
  PyObject *r;
  Py_ssize_t n;
  if (s != Py_None && (x_str || PyUnicode_Check(x))) {
    if (dir == 0) {
      n = PyUnicode_Count(s, x, 0, PY_SSIZE_T_MAX);
      return n < 0 ? -2 : n;
    }
    return PyUnicode_Find(s, x, 0, PY_SSIZE_T_MAX, dir);
  }
  r = __ntc_callm(name, s, x, NULL);
  if (!r) return -2;
  n = PyLong_AsSsize_t(r);
  Py_DECREF(r);
  if (n == -1 && PyErr_Occurred()) return -2;
  return n;
}

static PyObject *__ntc_str_replace(PyObject *s, PyObject *a, PyObject *b, PyObject *name) {
  if (s != Py_None) return PyUnicode_Replace(s, a, b, -1);
  return __ntc_callm(name, s, a, b);
}

static PyObject *__ntc_str_joinm(PyObject *s, PyObject *xs, PyObject *name) {
  if (s != Py_None) return PyUnicode_Join(s, xs);
  return __ntc_callm(name, s, xs, NULL);
}

/* s.split() or s.split(sep) (None's: as no sep) */
static PyObject *__ntc_str_split(PyObject *s, PyObject *sep, PyObject *name) {
  if (s != Py_None) return PyUnicode_Split(s, sep == Py_None ? NULL : sep, -1);
  return __ntc_callm(name, s, sep, NULL);
}

/* A str's methods of an object of no type nimext knows (a `PyObject`): an
   exact str's as above, in C; any other object's (a subclass of str's
   too) its own, by name. Each a new reference. */
static PyObject *__ntc_any_tailmatch(PyObject *o, PyObject *x, int dir, PyObject *name) {
  Py_ssize_t r;
  if (!PyUnicode_CheckExact(o) || !PyUnicode_Check(x)) return __ntc_callm(name, o, x, NULL);
  r = PyUnicode_Tailmatch(o, x, 0, PY_SSIZE_T_MAX, dir);
  return r < 0 ? NULL : Py_NewRef(r ? Py_True : Py_False);
}

/* o.find(x) (dir 1), o.rfind(x) (-1), o.count(x) (0) */
static PyObject *__ntc_any_find(PyObject *o, PyObject *x, int dir, PyObject *name) {
  Py_ssize_t r;
  if (!PyUnicode_CheckExact(o) || !PyUnicode_Check(x)) return __ntc_callm(name, o, x, NULL);
  r = dir == 0 ? PyUnicode_Count(o, x, 0, PY_SSIZE_T_MAX)
               : PyUnicode_Find(o, x, 0, PY_SSIZE_T_MAX, dir);
  return r < (dir == 0 ? 0 : -1) ? NULL : PyLong_FromSsize_t(r);
}

/* o.removeprefix(x) (dir -1), o.removesuffix(x) (1) */
static PyObject *__ntc_any_affix(PyObject *o, PyObject *x, int dir, PyObject *name) {
  Py_ssize_t r, n, k;
  if (!PyUnicode_CheckExact(o) || !PyUnicode_Check(x)) return __ntc_callm(name, o, x, NULL);
  r = PyUnicode_Tailmatch(o, x, 0, PY_SSIZE_T_MAX, dir);
  if (r < 0) return NULL;
  if (!r) return Py_NewRef(o);
  n = PyUnicode_GetLength(o);
  k = PyUnicode_GetLength(x);
  return dir < 0 ? PyUnicode_Substring(o, k, n) : PyUnicode_Substring(o, 0, n - k);
}

static PyObject *__ntc_any_replace(PyObject *o, PyObject *a, PyObject *b, PyObject *name) {
  if (!PyUnicode_CheckExact(o)) return __ntc_callm(name, o, a, b);
  return PyUnicode_Replace(o, a, b, -1);
}

static PyObject *__ntc_any_join(PyObject *o, PyObject *xs, PyObject *name) {
  if (!PyUnicode_CheckExact(o)) return __ntc_callm(name, o, xs, NULL);
  return PyUnicode_Join(o, xs);
}

/* o.split() (sep NULL) or o.split(sep) */
static PyObject *__ntc_any_split(PyObject *o, PyObject *sep, PyObject *name) {
  if (!PyUnicode_CheckExact(o)) return __ntc_callm(name, o, sep, NULL);
  return PyUnicode_Split(o, sep == Py_None ? NULL : sep, -1);
}

/* d.get(k) or d.get(k, dflt) */
static PyObject *__ntc_dict_get(PyObject *d, PyObject *k, PyObject *dflt, PyObject *name) {
  PyObject *r;
  int found;
  if (!PyDict_CheckExact(d)) return __ntc_callm(name, d, k, dflt);
  found = PyDict_GetItemRef(d, k, &r);
  if (found < 0) return NULL;
  if (found) return r;
  return Py_NewRef(dflt ? dflt : Py_None);
}

/* str() of a C integer: its digits, with no int made for it */
static PyObject *__ntc_str_ull(unsigned long long u, int neg) {
  char b[24], *p = b + sizeof b;
  do { *--p = (char)('0' + u % 10); u /= 10; } while (u);
  if (neg) *--p = '-';
  return PyUnicode_FromStringAndSize(p, b + sizeof b - p);
}
#define __NTC_STR_INT(T, x) (__NTC_SIGNED(T) && (long long)(x) < 0 \
  ? __ntc_str_ull(0ULL - (unsigned long long)(long long)(x), 1) \
  : __ntc_str_ull((unsigned long long)(x), 0))

__NTC_SHARED int __ntc_as_ll(PyObject *o, size_t size, long long *out, const char *tname) {
  long long v;
  int overflow = 0;
  /* (a float is refused here, with Python's TypeError: only __index__ is
     used) */
  v = PyLong_AsLongLongAndOverflow(o, &overflow);
  if (v == -1 && !overflow && PyErr_Occurred()) return -1;
  if (!overflow && size < sizeof(long long)) {
    long long lim = (long long)1 << (size * 8 - 1);
    if (v < -lim || v >= lim) overflow = 1;
  }
  if (overflow) {
    PyErr_Format(PyExc_OverflowError, "value too large to convert to %s", tname);
    return -1;
  }
  *out = v;
  return 0;
}

__NTC_SHARED int __ntc_as_ull(PyObject *o, size_t size, unsigned long long *out, const char *tname) {
  unsigned long long v;
  PyObject *idx;
  idx = PyNumber_Index(o);   /* (a float is refused here) */
  if (!idx) return -1;
  {
    /* (a negative value, as Cython words it, and not a large one) */
    int ovf = 0;
    long long s = PyLong_AsLongLongAndOverflow(idx, &ovf);
    if (s == -1 && PyErr_Occurred()) { Py_DECREF(idx); return -1; }
    if (ovf < 0 || (ovf == 0 && s < 0)) {
      Py_DECREF(idx);
      PyErr_Format(PyExc_OverflowError, "can't convert negative value to %s", tname);
      return -1;
    }
  }
  v = PyLong_AsUnsignedLongLong(idx);
  Py_DECREF(idx);
  if (v == (unsigned long long)-1 && PyErr_Occurred()) {
    if (PyErr_ExceptionMatches(PyExc_OverflowError)) {
      PyErr_Clear();
      PyErr_Format(PyExc_OverflowError, "value too large to convert to %s", tname);
    }
    return -1;
  }
  if (size < sizeof(unsigned long long) && (v >> (size * 8)) != 0) {
    PyErr_Format(PyExc_OverflowError, "value too large to convert to %s", tname);
    return -1;
  }
  *out = v;
  return 0;
}

/* dst = (T)o; `fail` is run when o is not such a number */
#define __NTC_AS_INT(T, o, dst, fail) do { \
    if (__NTC_SIGNED(T)) { long long __v; \
      if (__ntc_unlikely(__ntc_as_ll((o), sizeof(T), &__v, #T) < 0)) fail; \
      (dst) = (T)__v; \
    } else { unsigned long long __u; \
      if (__ntc_unlikely(__ntc_as_ull((o), sizeof(T), &__u, #T) < 0)) fail; \
      (dst) = (T)__u; } \
  } while (0)

#if !__NTC_HAVE_313
/* `%T` and `%N` (PyErr_Format's own) are 3.13's: before that, a type's
   qualified name (module.qualname, as theirs is) is built by hand instead,
   for the same messages. */
static PyObject *__ntc_tpname(PyObject *tp) {
  PyObject *mod, *qual, *n = NULL;
  if (!tp) goto fallback;
  mod = PyObject_GetAttrString(tp, "__module__");
  if (!mod) PyErr_Clear();
  qual = PyObject_GetAttrString(tp, "__qualname__");
  if (!qual) {
    PyErr_Clear();
    Py_XDECREF(mod);
    goto fallback;
  }
  if (mod && PyUnicode_Check(mod) && PyUnicode_CompareWithASCIIString(mod, "builtins") != 0 &&
      PyUnicode_CompareWithASCIIString(mod, "__main__") != 0)
    n = PyUnicode_FromFormat("%U.%U", mod, qual);
  else
    n = Py_NewRef(qual);
  Py_XDECREF(mod);
  Py_DECREF(qual);
  if (n) return n;
fallback:
  PyErr_Clear();
  return PyUnicode_FromString("?");
}
#endif

/* An object as Cython's Py_UCS4: a str of one character, or a code point */
/* o is a tuple of n items, as a ctuple of n must be made of */
static int __ntc_ctuple_check(PyObject *o, Py_ssize_t n) {
  if (!PyTuple_Check(o) || PyTuple_Size(o) != n) {
#if __NTC_HAVE_313
    PyErr_Format(PyExc_TypeError, "Expected a tuple of size %zd, got %T", n, o);
#else
    { PyObject *tn = __ntc_tpname((PyObject *)Py_TYPE(o));
      PyErr_Format(PyExc_TypeError, "Expected a tuple of size %zd, got %U", n, tn);
      Py_XDECREF(tn); }
#endif
    return -1;
  }
  return 0;
}

static int __ntc_as_ucs4(PyObject *o, Py_UCS4 *out) {
  long v;
  if (PyUnicode_Check(o)) {
    Py_ssize_t n = PyUnicode_GetLength(o);
    if (n < 0) return -1;
    if (n != 1) {
      PyErr_Format(PyExc_ValueError, "only single character unicode strings "
        "can be converted to Py_UCS4, got length %zd", n);
      return -1;
    }
    *out = PyUnicode_ReadChar(o, 0);
    return 0;
  }
  v = PyLong_AsLong(o);
  if (v == -1 && PyErr_Occurred()) return -1;
  if (v < 0 || v > 1114111) {
    PyErr_SetString(PyExc_OverflowError, v < 0 ?
      "cannot convert negative value to Py_UCS4" :
      "value too large to convert to Py_UCS4");
    return -1;
  }
  *out = (Py_UCS4)v;
  return 0;
}

/* Python's // and %, which round down */
static inline long long __ntc_fdiv(long long a, long long b) {
  long long q = a / b;
  if ((a % b != 0) && ((a < 0) != (b < 0))) q--;
  return q;
}
static inline long long __ntc_fmod(long long a, long long b) {
  long long r = a % b;
  if (r != 0 && ((r < 0) != (b < 0))) r += b;
  return r;
}
static inline double __ntc_dmod(double a, double b) {
  double r = fmod(a, b);
  if (r != 0 && ((r < 0) != (b < 0))) r += b;
  return r;
}
static inline long long __ntc_ipow(long long b, long long e) {
  long long r = 1;
  while (e > 0) { if (e & 1) r *= b; b *= b; e >>= 1; }
  return r;
}

static int __ntc_zero_div(const char *msg) {
  PyGILState_STATE s = PyGILState_Ensure();
  PyErr_SetString(PyExc_ZeroDivisionError, msg);
  PyGILState_Release(s);
  return -1;
}

static const char *__ntc_as_utf8(PyObject *o) {
  return PyUnicode_AsUTF8AndSize(o, NULL);
}

/* (a str stands for its UTF-8 bytes) */
static char *__ntc_as_cstring(PyObject *o) {
  if (PyUnicode_Check(o)) return (char *)__ntc_as_utf8(o);
  if (PyByteArray_Check(o)) return PyByteArray_AsString(o);
  return PyBytes_AsString(o);
}
/* n < 0: up to the NUL */
static PyObject *__ntc_str_from(const char *s, Py_ssize_t n) {
  return PyUnicode_DecodeUTF8(s, n < 0 ? (Py_ssize_t)strlen(s) : n, NULL);
}

static int __ntc_typecheck(PyObject *o, PyObject *tp) {
  return PyObject_TypeCheck(o, (PyTypeObject *)tp);
}

/* ---- names and errors ---------------------------------------------- */

static PyObject *__ntc_global(PyObject *name) {
  PyObject *v;
  if (PyDict_GetItemRef(__ntc_d, name, &v) != 0) return v;
  if (PyObject_GetOptionalAttr(__ntc_builtins, name, &v) != 0) return v;
  PyErr_Format(PyExc_NameError, "name '%U' is not defined", name);
  return NULL;
}

/* `(a, b) = o` (nimext's): o's n items, as a tuple, or NULL when it has
   more or fewer */
__NTC_SHARED int __ntc_unpack(PyObject *seq, Py_ssize_t n, PyObject **out);
__NTC_SHARED PyObject *__ntc_unpack_tuple(PyObject *o, Py_ssize_t n) {
  PyObject *items[16], *r;
  Py_ssize_t i;
  if (n > 16) { PyErr_SetString(PyExc_SystemError, "too many targets"); return NULL; }
  if (PyTuple_CheckExact(o) && PyTuple_Size(o) == n) return Py_NewRef(o);
  if (__ntc_unpack(o, n, items) < 0) return NULL;
  r = PyTuple_New(n);
  for (i = 0; i < n; i++) {
    if (r) PyTuple_SetItem(r, i, items[i]);
    else Py_DECREF(items[i]);
  }
  return r;
}

/* f(*args, **kw) (nimext's), which takes args' and kw's references */
static PyObject *__ntc_call_kw(PyObject *f, PyObject *args, PyObject *kw) {
  PyObject *r = (f && args && kw) ? PyObject_Call(f, args, kw) : NULL;
  Py_XDECREF(args); Py_XDECREF(kw);
  return r;
}

/* Nim's `echo` (nimext's): print the items' str, side by side */
static int __ntc_echo(PyObject *items) {
  PyObject *empty, *strs, *line, *print, *r;
  Py_ssize_t i, n = PyTuple_Size(items);
  if (!(strs = PyList_New(0))) return -1;
  for (i = 0; i < n; i++) {
    PyObject *s = PyObject_Str(PyTuple_GetItem(items, i));
    if (!s || PyList_Append(strs, s) < 0) { Py_XDECREF(s); Py_DECREF(strs); return -1; }
    Py_DECREF(s);
  }
  empty = PyUnicode_FromString("");
  line = empty ? PyUnicode_Join(empty, strs) : NULL;
  Py_XDECREF(empty); Py_DECREF(strs);
  if (!line) return -1;
  print = PyObject_GetAttrString(__ntc_builtins, "print");
  r = print ? PyObject_CallFunctionObjArgs(print, line, NULL) : NULL;
  Py_XDECREF(print); Py_DECREF(line);
  if (!r) return -1;
  Py_DECREF(r);
  return 0;
}

static PyObject *__ntc_builtin(PyObject *name) {
  PyObject *v;
  if (PyObject_GetOptionalAttr(__ntc_builtins, name, &v) != 0) return v;
  PyErr_Format(PyExc_NameError, "name '%U' is not defined", name);
  return NULL;
}

/* a builtin found as the module started, else looked up (its NameError),
   and kept: a borrowed reference */
static inline PyObject *__ntc_builtin_at(PyObject **found, PyObject *name) {
  return *found ? *found : (*found = __ntc_builtin(name));
}

/* `import name` in a function, as it runs: the module of sys.modules, as
   Cython takes it, else imported */
__NTC_SHARED PyObject *__ntc_import_mod(PyObject *name) {
  PyObject *m = PyImport_GetModule(name);
  if (m || PyErr_Occurred()) return m;
  return PyImport_Import(name);
}

static void __ntc_unbound(const char *name) {
  PyErr_Format(PyExc_UnboundLocalError,
    "cannot access local variable '%s' where it is not associated with a value", name);
}

/* One more traceback entry: `func`, at `line` of the module's .py
   (`filename`), its code objects cached in `cache` and its frames made in
   `globals`. As Cython has it in the limited API: a code object of
   `_getframe()` at that line, named for the function (made once), whose
   frame is the entry. (One copy for all the modules: see `__ntc_traceback`.) */
__NTC_SHARED void __ntc_traceback_in(const char *filename, PyObject *cache, PyObject *globals,
                                     const char *func, int line) {
  PyObject *exc, *key = NULL, *code = NULL, *frame = NULL;
  exc = PyErr_GetRaisedException();
  if (!exc) return;
  /* (by its line alone, as Cython's: a line of the .py is one function's) */
  key = PyLong_FromLong(line);
  if (!key) goto done;
  if (PyDict_GetItemRef(cache, key, &code) < 0) goto done;
  if (!code) {
    PyObject *raw, *replace, *kw;
    raw = Py_CompileString("_getframe()", filename, Py_eval_input);
    if (!raw) goto done;
    replace = PyObject_GetAttrString(raw, "replace");
    kw = Py_BuildValue("{s:i,s:s,s:s}", "co_firstlineno", line, "co_name", func,
                       "co_qualname", func);
    if (replace && kw) code = PyObject_Call(replace, __ntc_empty_tuple, kw);
    Py_XDECREF(replace); Py_XDECREF(kw); Py_DECREF(raw);
    if (!code) goto done;
    if (PyDict_SetItem(cache, key, code) < 0) goto done;
  }
  if (globals) frame = PyEval_EvalCode(code, globals, globals);
done:
  Py_XDECREF(key); Py_XDECREF(code);
  PyErr_Clear();
  PyErr_SetRaisedException(exc);
  if (frame && frame != Py_None) PyTraceBack_Here((PyFrameObject *)frame);
  Py_XDECREF(frame);
}
/* That of the module's: its .py, cache and globals. */
static void __ntc_traceback(const char *func, int line) {
  __ntc_traceback_in(__ntc_filename, __ntc_tb_cache, __ntc_tb_globals, func, line);
}

/* `del o.name` of a property of no deleter: Python's AttributeError. */
__NTC_SHARED int __ntc_no_deleter(PyObject *o, const char *name) {
  PyObject *t = PyType_GetName(Py_TYPE(o));
  if (t) {
    PyErr_Format(PyExc_AttributeError, "property '%s' of '%U' object has no deleter", name, t);
    Py_DECREF(t);
  }
  return -1;
}
__NTC_SHARED void __ntc_unraisable(const char *func) {
  PyObject *name = PyUnicode_FromString(func);
  PyErr_WriteUnraisable(name);
  Py_XDECREF(name);
}

/* `raise exc from cause`; cause NULL without `from` */
__NTC_SHARED void __ntc_raise(PyObject *exc, PyObject *cause) {
  PyObject *inst = NULL;
  if (PyType_Check(exc) && PyType_IsSubtype((PyTypeObject *)exc, (PyTypeObject *)PyExc_BaseException)) {
    inst = PyObject_CallNoArgs(exc);
    if (!inst) return;
    if (!PyObject_TypeCheck(inst, (PyTypeObject *)PyExc_BaseException)) {
      PyErr_Format(PyExc_TypeError, "calling %R should have returned an instance of BaseException", exc);
      Py_DECREF(inst);
      return;
    }
  } else if (PyObject_TypeCheck(exc, (PyTypeObject *)PyExc_BaseException)) {
    inst = Py_NewRef(exc);
  } else {
    PyErr_SetString(PyExc_TypeError, "exceptions must derive from BaseException");
    return;
  }
  if (cause) {
    PyObject *c = NULL;
    if (cause == Py_None) c = NULL;
    else if (PyType_Check(cause)) {
      c = PyObject_CallNoArgs(cause);
      if (!c) { Py_DECREF(inst); return; }
    } else if (PyObject_TypeCheck(cause, (PyTypeObject *)PyExc_BaseException)) {
      c = Py_NewRef(cause);
    } else {
      PyErr_SetString(PyExc_TypeError, "exception causes must derive from BaseException");
      Py_DECREF(inst);
      return;
    }
    PyException_SetCause(inst, c);
  }
  PyErr_SetObject((PyObject *)Py_TYPE(inst), inst);
  Py_DECREF(inst);
}

/* `raise cls(*args)` (from cause, as `__ntc_raise`'s) */
__NTC_SHARED void __ntc_raise_new(PyObject *cls, PyObject *const *args, size_t n, PyObject *cause) {
  PyObject *inst = PyObject_Vectorcall(cls, args, n, NULL);
  if (!inst) return;
  __ntc_raise(inst, cause);
  Py_DECREF(inst);
}

/* a bare `raise` */
__NTC_SHARED void __ntc_reraise(void) {
  PyObject *exc = PyErr_GetHandledException();
  if (!exc || exc == Py_None) {
    Py_XDECREF(exc);
    PyErr_SetString(PyExc_RuntimeError, "No active exception to reraise");
    return;
  }
  PyErr_SetRaisedException(exc);
}

__NTC_SHARED int __ntc_typetest(PyObject *o, PyObject *tp) {
  if (o == Py_None || PyObject_TypeCheck(o, (PyTypeObject *)tp)) return 0;
#if __NTC_HAVE_313
  PyErr_Format(PyExc_TypeError, "Cannot convert %T to %N", o, tp);
#else
  { PyObject *on = __ntc_tpname((PyObject *)Py_TYPE(o)), *tn = __ntc_tpname(tp);
    PyErr_Format(PyExc_TypeError, "Cannot convert %U to %U", on, tn);
    Py_XDECREF(on); Py_XDECREF(tn); }
#endif
  return -1;
}

static PyObject *__ntc_nones(Py_ssize_t k) {
  /* `[None] * k`: a list of `k` Nones */
  PyObject *l = PyList_New(k);
  if (!l) return NULL;
  for (Py_ssize_t i = 0; i < k; i++) PyList_SetItem(l, i, Py_NewRef(Py_None));
  return l;
}

__NTC_SHARED int __ntc_exacttest(PyObject *o, PyObject *tp) {
  if (o == Py_None || Py_IS_TYPE(o, (PyTypeObject *)tp)) return 0;
  /* (a subclass is taken too: Python's code may hand one over) */
  if (PyObject_TypeCheck(o, (PyTypeObject *)tp)) return 0;
#if __NTC_HAVE_313
  PyErr_Format(PyExc_TypeError, "Expected %N, got %T", tp, o);
#else
  { PyObject *tn = __ntc_tpname(tp), *on = __ntc_tpname((PyObject *)Py_TYPE(o));
    PyErr_Format(PyExc_TypeError, "Expected %U, got %U", tn, on);
    Py_XDECREF(tn); Py_XDECREF(on); }
#endif
  return -1;
}

/* an argument's check, as Cython's: a builtin's exact (a subclass of
   list, say, is refused), a class's any subclass too */
__NTC_SHARED int __ntc_argtest(PyObject *o, PyObject *tp, int exact, int none_ok, const char *name) {
  if (o == Py_None) {
    if (none_ok) return 0;
    PyErr_Format(PyExc_TypeError, "Argument '%s' must not be None", name);
    return -1;
  }
  if (exact ? Py_IS_TYPE(o, (PyTypeObject *)tp) : PyObject_TypeCheck(o, (PyTypeObject *)tp))
    return 0;
#if __NTC_HAVE_313
  PyErr_Format(PyExc_TypeError, "Argument '%s' has incorrect type (expected %N, got %T)", name, tp, o);
#else
  { PyObject *tn = __ntc_tpname(tp), *on = __ntc_tpname((PyObject *)Py_TYPE(o));
    PyErr_Format(PyExc_TypeError, "Argument '%s' has incorrect type (expected %U, got %U)", name, tn, on);
    Py_XDECREF(tn); Py_XDECREF(on); }
#endif
  return -1;
}

/* ---- calls ----------------------------------------------------------- */

/* a tuple or a list of n items, which takes over the references of those
   that `own` has a bit for (as Cython's does: no reference made, and none
   given back), and only once it is made */
static PyObject *__ntc_seq_own(int list, PyObject *const *items, Py_ssize_t n,
                               unsigned long long own) {
  PyObject *t = list ? PyList_New(n) : PyTuple_New(n);
  Py_ssize_t i;
  if (!t) return NULL;
  for (i = 0; i < n; i++) {
    PyObject *x = (i < 64 && (own >> i) & 1) ? items[i] : Py_NewRef(items[i]);
    if (list) PyList_SetItem(t, i, x);
    else PyTuple_SetItem(t, i, x);
  }
  return t;
}

static PyObject *__ntc_tuple(PyObject *const *items, Py_ssize_t n) {
  PyObject *t;
  Py_ssize_t i;
  /* (a few: in one call, not two calls of each item's) */
  switch (n) {
  case 1: return PyTuple_Pack(1, items[0]);
  case 2: return PyTuple_Pack(2, items[0], items[1]);
  case 3: return PyTuple_Pack(3, items[0], items[1], items[2]);
  case 4: return PyTuple_Pack(4, items[0], items[1], items[2], items[3]);
  }
  t = PyTuple_New(n);
  if (!t) return NULL;
  for (i = 0; i < n; i++) PyTuple_SetItem(t, i, Py_NewRef(items[i]));
  return t;
}

static PyObject *__ntc_list(PyObject *const *items, Py_ssize_t n) {
  PyObject *t = PyList_New(n);
  Py_ssize_t i;
  if (!t) return NULL;
  for (i = 0; i < n; i++) PyList_SetItem(t, i, Py_NewRef(items[i]));
  return t;
}

/* What a call gave, for a Python function declared with these parameters:
   `names` has every parameter that a keyword may name, after the `nposonly`
   that none may; `required` says, by '1', which have no default. */
__NTC_SHARED int __ntc_parse(const char *fname, PyObject *const *args, Py_ssize_t nargs,
    PyObject *kwnames, PyObject **const *names, int nposonly, int npos, int nkwonly,
    const char *required, PyObject **out, PyObject **varargs, PyObject **kwargs) {
  Py_ssize_t i, nkw = kwnames ? PyTuple_Size(kwnames) : 0;
  int j, total = npos + nkwonly;
  if (varargs) *varargs = NULL;
  if (kwargs) *kwargs = NULL;
  for (j = 0; j < total; j++) out[j] = NULL;
  if (nargs > npos && !varargs) {
    PyErr_Format(PyExc_TypeError, "%s() takes %s%d positional argument%s but %zd %s given",
      fname, (required[0] && strchr(required, '0')) ? "at most " : "", npos, npos == 1 ? "" : "s",
      nargs, nargs == 1 ? "was" : "were");
    return -1;
  }
  for (i = 0; i < nargs && i < npos; i++) out[i] = args[i];
  if (varargs) {
    *varargs = nargs > npos ? __ntc_tuple(args + npos, nargs - npos) : Py_NewRef(__ntc_empty_tuple);
    if (!*varargs) return -1;
  }
  if (kwargs) {
    *kwargs = PyDict_New();
    if (!*kwargs) goto fail;
  }
  for (i = 0; i < nkw; i++) {
    PyObject *k = PyTuple_GetItem(kwnames, i);
    int found = -1;
    for (j = nposonly; j < total; j++)
      if (*names[j] == k) { found = j; break; }
    if (found < 0)
      for (j = nposonly; j < total; j++) {
        int eq = PyUnicode_Compare(*names[j], k);
        if (eq == -1 && PyErr_Occurred()) goto fail;
        if (eq == 0) { found = j; break; }
      }
    if (found >= 0) {
      if (out[found]) {
        PyErr_Format(PyExc_TypeError, "%s() got multiple values for argument '%U'", fname, k);
        goto fail;
      }
      out[found] = args[nargs + i];
    } else if (kwargs) {
      if (PyDict_SetItem(*kwargs, k, args[nargs + i]) < 0) goto fail;
    } else {
      PyErr_Format(PyExc_TypeError, "%s() got an unexpected keyword argument '%U'", fname, k);
      goto fail;
    }
  }
  for (j = 0; j < total; j++)
    if (!out[j] && required[j] == '1') {
      if (j < npos)
        PyErr_Format(PyExc_TypeError, "%s() missing required positional argument: '%U'", fname, *names[j]);
      else
        PyErr_Format(PyExc_TypeError, "%s() missing required keyword-only argument: '%U'", fname, *names[j]);
      goto fail;
    }
  return 0;
fail:
  if (varargs) Py_CLEAR(*varargs);
  if (kwargs) Py_CLEAR(*kwargs);
  return -1;
}

/* fn(self, *args, **kwds), for a slot that is given a tuple and a dict */
__NTC_SHARED PyObject *__ntc_call_td(__ntc_fastfn fn, PyObject *self, PyObject *args, PyObject *kwds) {
  Py_ssize_t n = args ? PyTuple_Size(args) : 0, nk = kwds ? PyDict_Size(kwds) : 0, i;
  PyObject *small[8], **argv = small, *kwnames = NULL, *r = NULL;
  if (n + nk > 8) {
    argv = (PyObject **)PyMem_Malloc(sizeof(PyObject *) * (size_t)(n + nk));
    if (!argv) return PyErr_NoMemory();
  }
  for (i = 0; i < n; i++) argv[i] = PyTuple_GetItem(args, i);
  if (nk > 0) {
    PyObject *k, *v;
    Py_ssize_t pos = 0;
    kwnames = PyTuple_New(nk);
    if (!kwnames) goto done;
    i = 0;
    while (PyDict_Next(kwds, &pos, &k, &v)) {
      PyTuple_SetItem(kwnames, i, Py_NewRef(k));
      argv[n + i] = v;
      i++;
    }
  }
  r = fn(self, argv, n, kwnames);
done:
  Py_XDECREF(kwnames);
  if (argv != small) PyMem_Free(argv);
  return r;
}

/* t(*args, **kw) of a vectorcall's arguments, by `type`'s own call (its
   tp_new, then its tp_init), for a subclass of a class whose vectorcall
   makes only the class itself */
__NTC_SHARED PyObject *__ntc_type_vcall(PyObject *t, PyObject *const *args, size_t nargsf, PyObject *kwnames) {
  Py_ssize_t n = PyVectorcall_NARGS(nargsf), nk = kwnames ? PyTuple_Size(kwnames) : 0, i;
  PyObject *a = PyTuple_New(n), *k = NULL, *r = NULL;
  if (!a) return NULL;
  for (i = 0; i < n; i++) PyTuple_SetItem(a, i, Py_NewRef(args[i]));
  if (nk > 0) {
    k = PyDict_New();
    if (!k) goto done;
    for (i = 0; i < nk; i++)
      if (PyDict_SetItem(k, PyTuple_GetItem(kwnames, i), args[n + i]) < 0) goto done;
  }
  r = ((ternaryfunc)PyType_GetSlot(Py_TYPE(t), Py_tp_call))(t, a, k);
done:
  Py_DECREF(a);
  Py_XDECREF(k);
  return r;
}

/* f(*args, **kwargs): args any iterable, kwargs a mapping or NULL */
__NTC_SHARED PyObject *__ntc_call_star(PyObject *f, PyObject *args, PyObject *kwargs) {
  PyObject *t = PySequence_Tuple(args), *r;
  if (!t) return NULL;
  r = PyObject_Call(f, t, kwargs);
  Py_DECREF(t);
  return r;
}

/* ---- items ----------------------------------------------------------- */

/* $s of a set of an enum, as Nim writes it: "{A, C}", of its members'
   names (bit i's names[i]) */
static PyObject *__ntc_set_str(unsigned long long bits, const char *const *names, int n) {
  PyObject *parts = PyList_New(0), *sep, *joined, *r = NULL;
  int i;
  if (!parts) return NULL;
  for (i = 0; i < n && i < 64; i++) {
    PyObject *s;
    if (!((bits >> i) & 1) || !names[i]) continue;
    s = PyUnicode_FromString(names[i]);
    if (!s || PyList_Append(parts, s) < 0) { Py_XDECREF(s); Py_DECREF(parts); return NULL; }
    Py_DECREF(s);
  }
  sep = PyUnicode_FromString(", ");
  joined = sep ? PyUnicode_Join(sep, parts) : NULL;
  if (joined) r = PyUnicode_FromFormat("{%U}", joined);
  Py_XDECREF(sep); Py_XDECREF(joined); Py_DECREF(parts);
  return r;
}

/* `$e` of an enum, as Nim's: the text of its field (`k`, from the
   first), or of none, its number and "(invalid data!)" */
static PyObject *__ntc_enum_str(long long k, PyObject *const *names, long long n) {
  if (k >= 0 && k < n && names[k]) return Py_NewRef(names[k]);
  return PyUnicode_FromFormat("%lld (invalid data!)", k);
}

/* getattr(o, name, d): o's attribute, or d where it has none (an
   AttributeError's, as Python's, not another error's) */
/* os.fsencode(x), as Python's: its path (os.fspath's), a str's encoded as
   the file system's names are */
__NTC_SHARED PyObject *__ntc_fsencode(PyObject *x) {
  PyObject *p = PyOS_FSPath(x), *r;
  if (!p || !PyUnicode_Check(p)) return p;
  r = PyUnicode_EncodeFSDefault(p);
  Py_DECREF(p);
  return r;
}

/* bytearray(n) of a C count: n zero bytes, as Python's */
static PyObject *__ntc_bytearray_n(Py_ssize_t n) {
  PyObject *r;
  if (n < 0) { PyErr_SetString(PyExc_ValueError, "negative count"); return NULL; }
  r = PyByteArray_FromStringAndSize(NULL, n);
  if (r && n > 0) memset(PyByteArray_AsString(r), 0, (size_t)n);
  return r;
}

__NTC_SHARED PyObject *__ntc_getattr3(PyObject *o, PyObject *name, PyObject *d) {
  PyObject *r;
  int found = PyObject_GetOptionalAttr(o, name, &r);
  if (found < 0) return NULL;
  return found ? r : Py_NewRef(d);
}

/* `k in o` of what is declared a dict, set or str: an exact one's own
   test, called straight (anything else, a subclass or None, as Python asks
   it) */
static int __ntc_dict_contains(PyObject *o, PyObject *k) {
  if (__ntc_likely(PyDict_CheckExact(o))) return PyDict_Contains(o, k);
  return PySequence_Contains(o, k);
}
static int __ntc_set_contains(PyObject *o, PyObject *k) {
  if (__ntc_likely(PySet_CheckExact(o) || PyFrozenSet_CheckExact(o)))
    return PySet_Contains(o, k);
  return PySequence_Contains(o, k);
}
/* k in o of a str: Python's TypeError of None, and PyUnicode_Contains's
   of any other (k too: "'in <string>' requires string as left operand") */
static int __ntc_str_contains(PyObject *o, PyObject *k) {
  if (__ntc_likely(o != Py_None)) return PyUnicode_Contains(o, k);
  return PySequence_Contains(o, k);
}

/* toUpperAscii(s) and toLowerAscii(s) of strutils, of a str: only its
   ASCII letters change, as Nim's do of a string's UTF-8 bytes; of none to
   change, s itself (of an exact str). A lone surrogate, which UTF-8 has
   not, is kept as "surrogatepass" encodes it. */
static PyObject *__ntc_str_ascii_case(PyObject *s, int upper) {
  Py_ssize_t n, i = 0;
  PyObject *b = NULL, *r;
  const char *p = PyUnicode_AsUTF8AndSize(s, &n);
  char *q;
  const unsigned char from = upper ? 'a' : 'A';
  if (__ntc_unlikely(p == NULL)) {
    if (!PyUnicode_Check(s) || !PyErr_ExceptionMatches(PyExc_UnicodeEncodeError))
      return NULL;
    PyErr_Clear();
    b = PyUnicode_AsEncodedString(s, "utf-8", "surrogatepass");
    if (b == NULL) return NULL;
    p = PyBytes_AsString(b);
    n = PyBytes_Size(b);
  }
  while (i < n && (unsigned char)(p[i] - from) >= 26) i++;
  if (i == n && PyUnicode_CheckExact(s)) {
    Py_XDECREF(b);
    return Py_NewRef(s);
  }
  q = (char *)PyMem_Malloc(n > 0 ? (size_t)n : 1);
  if (q == NULL) {
    Py_XDECREF(b);
    return PyErr_NoMemory();
  }
  memcpy(q, p, (size_t)n);
  for (; i < n; i++)
    if ((unsigned char)(q[i] - from) < 26) q[i] ^= 0x20;
  r = PyUnicode_DecodeUTF8(q, n, b != NULL ? "surrogatepass" : NULL);
  PyMem_Free(q);
  Py_XDECREF(b);
  return r;
}
/* ... of a character (a C char, or a str's Py_UCS4) */
static inline Py_UCS4 __ntc_char_ascii_case(Py_UCS4 c, int upper) {
  return c - (upper ? 'a' : 'A') < 26 ? c ^ 0x20 : c;
}

/* o[k] of a dict, as Python gives it (KeyError(k), a tuple key in one) */
static PyObject *__ntc_dict_getitem(PyObject *o, PyObject *k) {
  PyObject *r;
  int found = PyDict_GetItemRef(o, k, &r);
  /* (the type is looked at only then: None is not a dict, and a dict's
     subclass may have __missing__) */
  if (__ntc_unlikely(found <= 0) && !PyDict_CheckExact(o)) {
    if (found < 0) {
      if (PyDict_Check(o)) return NULL;   /* (k unhashable, say) */
      PyErr_Clear();
    }
    return PyObject_GetItem(o, k);
  }
  if (found == 0) {
    if (PyTuple_Check(k)) {
      PyObject *args = PyTuple_Pack(1, k);
      if (args) { PyErr_SetObject(PyExc_KeyError, args); Py_DECREF(args); }
    } else PyErr_SetObject(PyExc_KeyError, k);
  }
  return r;
}

static PyObject *__ntc_getitem_n(PyObject *o, Py_ssize_t i) {
  PyObject *k, *r;
  /* (a list's and a tuple's own item, a negative index counted from the
     end: as Python's o[i]) */
  if (PyList_CheckExact(o) || PyTuple_CheckExact(o)) return PySequence_GetItem(o, i);
  k = PyLong_FromSsize_t(i);
  if (!k) return NULL;
  r = __ntc_dict_getitem(o, k);
  Py_DECREF(k);
  return r;
}

static int __ntc_setitem_n(PyObject *o, Py_ssize_t i, PyObject *v) {
  PyObject *k = PyLong_FromSsize_t(i);
  int r;
  if (!k) return -1;
  r = PyObject_SetItem(o, k, v);
  Py_DECREF(k);
  return r;
}

static PyObject *__ntc_slice(PyObject *o, PyObject *lo, PyObject *hi, PyObject *step) {
  PyObject *s = PySlice_New(lo, hi, step), *r;
  if (!s) return NULL;
  r = PyObject_GetItem(o, s);
  Py_DECREF(s);
  return r;
}

__NTC_SHARED int __ntc_unpack(PyObject *seq, Py_ssize_t n, PyObject **out) {
  Py_ssize_t i = 0;
  PyObject *it, *item;
  int r;
  if (PyTuple_CheckExact(seq) && PyTuple_Size(seq) == n) {
    for (i = 0; i < n; i++) out[i] = Py_NewRef(PyTuple_GetItem(seq, i));
    return 0;
  }
  it = PyObject_GetIter(seq);
  if (!it) {
    if (PyErr_ExceptionMatches(PyExc_TypeError)) {
      PyErr_Clear();
#if __NTC_HAVE_313
      PyErr_Format(PyExc_TypeError, "cannot unpack non-iterable %T object", seq);
#else
      { PyObject *tn = __ntc_tpname((PyObject *)Py_TYPE(seq));
        PyErr_Format(PyExc_TypeError, "cannot unpack non-iterable %U object", tn);
        Py_XDECREF(tn); }
#endif
    }
    return -1;
  }
  for (i = 0; i < n; i++) {
    r = PyIter_NextItem(it, &out[i]);
    if (r <= 0) {
      if (r == 0) PyErr_Format(PyExc_ValueError,
        "not enough values to unpack (expected %zd, got %zd)", n, i);
      goto fail;
    }
  }
  r = PyIter_NextItem(it, &item);
  if (r != 0) {
    if (r > 0) {
      Py_DECREF(item);
      PyErr_Format(PyExc_ValueError, "too many values to unpack (expected %zd)", n);
    }
    goto fail;
  }
  Py_DECREF(it);
  return 0;
fail:
  while (i > 0) { i--; Py_CLEAR(out[i]); }
  Py_DECREF(it);
  return -1;
}

/* `s[i]` of a str: its character, Python's negative index too, as Cython
   reads one ((Py_UCS4)-1 with an error) */
static inline Py_UCS4 __ntc_str_at(PyObject *s, Py_ssize_t i) {
  if (i < 0) {
    Py_ssize_t n = PyUnicode_GetLength(s);
    if (n < 0) return (Py_UCS4)-1;
    i += n;
  }
  return PyUnicode_ReadChar(s, i);
}

/* `b[i]` of bytes, as Cython reads one: its byte, by its buffer (one call
   in abi3t), which a bytes's subclass has too; else Python's `b[i]`, which
   raises for None. -1 with an error */
static inline long __ntc_bytes_at(PyObject *b, Py_ssize_t i) {
  char *p;
  Py_ssize_t n;
  PyObject *k, *r;
  long v;
  if (__ntc_likely(PyBytes_AsStringAndSize(b, &p, &n) == 0)) {
    if (i < 0) i += n;
    if (__ntc_likely(i >= 0 && i < n)) return (unsigned char)p[i];
    PyErr_SetString(PyExc_IndexError, "index out of range");
    return -1;
  }
  PyErr_Clear();
  k = PyLong_FromSsize_t(i);
  if (!k) return -1;
  r = PyObject_GetItem(b, k);
  Py_DECREF(k);
  if (!r) return -1;
  v = PyLong_AsLong(r);
  Py_DECREF(r);
  return v;
}

/* the same as Python's int (cached: a byte is a small int) */
static inline PyObject *__ntc_bytes_item(PyObject *b, Py_ssize_t i) {
  long v = __ntc_bytes_at(b, i);
  if (v == -1 && PyErr_Occurred()) return NULL;
  return PyLong_FromLong(v);
}

/* `o[lo:hi]` by C bounds (hi PY_SSIZE_T_MAX to the end), as Cython slices a
   str, list, tuple or bytes: its own C-API function; Python's slice of
   any other object (None too, which raises) */
static void __ntc_clamp(Py_ssize_t len, Py_ssize_t *lo, Py_ssize_t *hi) {
  if (*lo < 0) { *lo += len; if (*lo < 0) *lo = 0; } else if (*lo > len) *lo = len;
  if (*hi < 0) { *hi += len; if (*hi < 0) *hi = 0; } else if (*hi > len) *hi = len;
  if (*hi < *lo) *hi = *lo;
}

static PyObject *__ntc_any_slice(PyObject *o, Py_ssize_t lo, Py_ssize_t hi) {
  PyObject *a = PyLong_FromSsize_t(lo), *b, *sl, *r;
  if (!a) return NULL;
  b = hi == PY_SSIZE_T_MAX ? Py_NewRef(Py_None) : PyLong_FromSsize_t(hi);
  if (!b) { Py_DECREF(a); return NULL; }
  sl = PySlice_New(a, b, NULL);
  Py_DECREF(a);
  Py_DECREF(b);
  if (!sl) return NULL;
  r = PyObject_GetItem(o, sl);
  Py_DECREF(sl);
  return r;
}

/* (1 str, 2 list, 3 tuple, 4 bytes) */
static PyObject *__ntc_cslice(PyObject *o, int kind, Py_ssize_t lo, Py_ssize_t hi) {
  Py_ssize_t n;
  char *p;
  switch (kind) {
  case 1: n = PyUnicode_GetLength(o); break;
  case 2: n = PyList_Size(o); break;
  case 3: n = PyTuple_Size(o); break;
  default: n = PyBytes_AsStringAndSize(o, &p, &n) < 0 ? -1 : n; break;
  }
  if (__ntc_unlikely(n < 0)) {
    PyErr_Clear();
    return __ntc_any_slice(o, lo, hi);
  }
  __ntc_clamp(n, &lo, &hi);
  switch (kind) {
  case 1: return PyUnicode_Substring(o, lo, hi);
  case 2: return PyList_GetSlice(o, lo, hi);
  case 3: return PyTuple_GetSlice(o, lo, hi);
  default: return PyBytes_FromStringAndSize(p + lo, hi - lo);
  }
}

/* len() of a list (kind 2), tuple (3) or dict (5), as Cython has it: its
   own size; else Python's len(), which raises for None */
static inline Py_ssize_t __ntc_len_of(PyObject *o, int kind) {
  Py_ssize_t n = kind == 2 ? PyList_Size(o) : kind == 3 ? PyTuple_Size(o) :
    kind == 5 ? PyDict_Size(o) : PyBytes_Size(o);
  if (__ntc_unlikely(n < 0)) {
    PyErr_Clear();
    n = PyObject_Length(o);
  }
  return n;
}

/* `a, *rest, z = seq`: out has before + 1 + after places */
/* for k, v in d.items(), as Cython has it: an exact dict is walked with
   PyDict_Next, which is told by a length of 0 or more, and anything else
   (a subclass of dict, say) through its items' iterator */
static inline PyObject *__ntc_items_iter(PyObject *o, PyObject *meth, Py_ssize_t *len) {
  PyObject *r, *it;
  if (PyDict_CheckExact(o)) {
    *len = PyDict_Size(o);
    return Py_NewRef(o);
  }
  *len = -1;
  r = PyObject_VectorcallMethod(meth, &o, 1, NULL);
  if (!r) return NULL;
  it = PyObject_GetIter(r);
  Py_DECREF(r);
  return it;
}

/* its next key and value: 1, or 0 at the end, or -1 (of `keys()` or
   `values()`, the one asked for: the other NULL) */
static inline int __ntc_items_next(PyObject *src, Py_ssize_t len, Py_ssize_t *pos,
                            PyObject **k, PyObject **v) {
  PyObject *kk, *vv;
  int r;
  if (len < 0 && (!k || !v)) return PyIter_NextItem(src, k ? k : v);
  if (len < 0) {
    PyObject *item, *u[2];
    r = PyIter_NextItem(src, &item);
    if (r <= 0) return r;
    r = __ntc_unpack(item, 2, u);
    Py_DECREF(item);
    if (r < 0) return -1;
    *k = u[0];
    *v = u[1];
    return 1;
  }
  if (!__ntc_ft) {
    /* (the GIL is held: nothing runs until they are taken) */
    if (PyDict_Size(src) != len) r = -1;
    else if ((r = PyDict_Next(src, pos, &kk, &vv))) {
      if (k) *k = Py_NewRef(kk);
      if (v) *v = Py_NewRef(vv);
    }
  } else {
    /* (under the dict's lock, which a free-threaded Python asks of
       PyDict_Next: its items are borrowed until they are taken) */
    Py_BEGIN_CRITICAL_SECTION(src);
    if (PyDict_Size(src) != len) r = -1;
    else {
      r = PyDict_Next(src, pos, &kk, &vv);
      if (r) {
        if (k) *k = Py_NewRef(kk);
        if (v) *v = Py_NewRef(vv);
      }
    }
    Py_END_CRITICAL_SECTION();
  }
  if (r < 0) PyErr_SetString(PyExc_RuntimeError, "dictionary changed size during iteration");
  return r;
}

static int __ntc_unpack_star(PyObject *seq, Py_ssize_t before, Py_ssize_t after, PyObject **out) {
  PyObject *l = PySequence_List(seq);
  Py_ssize_t n, i;
  if (!l) return -1;
  n = PyList_Size(l);
  if (n < before + after) {
    PyErr_Format(PyExc_ValueError,
      "not enough values to unpack (expected at least %zd, got %zd)", before + after, n);
    Py_DECREF(l);
    return -1;
  }
  for (i = 0; i < before; i++) out[i] = PyList_GetItemRef(l, i);
  out[before] = PyList_GetSlice(l, before, n - after);
  for (i = 0; i < after; i++) out[before + 1 + i] = PyList_GetItemRef(l, n - after + i);
  Py_DECREF(l);
  return out[before] ? 0 : -1;
}

/* one value of an f-string: conv is 'r', 's', 'a' or 0; spec may be NULL */
/* str of a C integer, as Cython writes one: its digits, no int object */
static PyObject *__ntc_str_of_ull(unsigned long long u) {
  char buf[24], *p = buf + sizeof buf;
  do { *--p = (char)('0' + u % 10); u /= 10; } while (u);
  return PyUnicode_DecodeASCII(p, buf + sizeof buf - p, NULL);
}

static PyObject *__ntc_str_of_ll(long long v) {
  char buf[24], *p = buf + sizeof buf;
  unsigned long long u = v < 0 ? 0ULL - (unsigned long long)v : (unsigned long long)v;
  do { *--p = (char)('0' + u % 10); u /= 10; } while (u);
  if (v < 0) *--p = '-';
  return PyUnicode_DecodeASCII(p, buf + sizeof buf - p, NULL);
}

__NTC_SHARED PyObject *__ntc_format(PyObject *v, int conv, PyObject *spec) {
  PyObject *c, *r;
  switch (conv) {
    case 'r': c = PyObject_Repr(v); break;
    case 's': c = PyObject_Str(v); break;
    case 'a': c = PyObject_ASCII(v); break;
    default: c = Py_NewRef(v);
  }
  if (!c) return NULL;
  if (!spec && PyUnicode_CheckExact(c)) return c;
  r = PyObject_Format(c, spec);
  Py_DECREF(c);
  return r;
}

static PyObject *__ntc_join(PyObject *const *parts, Py_ssize_t n) {
  PyObject *t = __ntc_tuple(parts, n), *e, *r;
  if (!t) return NULL;
  e = PyUnicode_FromStringAndSize("", 0);
  r = e ? PyUnicode_Join(e, t) : NULL;
  Py_XDECREF(e);
  Py_DECREF(t);
  return r;
}

static int __ntc_truth(PyObject *o) {
  if (o == Py_True) return 1;
  if (o == Py_False || o == Py_None) return 0;
  return PyObject_IsTrue(o);
}
/* the truth of what is declared a str, list, tuple or dict: its length,
   when it is exactly one */
static int __ntc_truth_str(PyObject *o) {
  if (__ntc_likely(PyUnicode_CheckExact(o))) return PyUnicode_GetLength(o) != 0;
  return __ntc_truth(o);
}
static int __ntc_truth_list(PyObject *o) {
  if (__ntc_likely(PyList_CheckExact(o))) return PyList_Size(o) != 0;
  return __ntc_truth(o);
}
static int __ntc_truth_tuple(PyObject *o) {
  if (__ntc_likely(PyTuple_CheckExact(o))) return PyTuple_Size(o) != 0;
  return __ntc_truth(o);
}
static int __ntc_truth_dict(PyObject *o) {
  if (__ntc_likely(PyDict_CheckExact(o))) return PyDict_Size(o) != 0;
  return __ntc_truth(o);
}

/* a op b as a truth value; -1 if it raised */
/* o + c and o - c (or c - o, c_first) of an object and a C integer, as
   Cython has them: an exact int is added in C when both are within 2**62,
   and anything else as Python adds it */
#define __NTC_SMALL(v) ((v) > -((long long)1 << 62) && (v) < ((long long)1 << 62))
static PyObject *__ntc_add_ll(PyObject *o, long long c, int sub, int c_first) {
  PyObject *k, *r;
  if (PyLong_CheckExact(o) && __NTC_SMALL(c)) {
    int ov = 0;
    long long v = PyLong_AsLongLongAndOverflow(o, &ov);
    if (!ov && __NTC_SMALL(v))
      return __NTC_FROM_LL(!sub ? v + c : c_first ? c - v : v - c);
  }
  k = __NTC_FROM_LL(c);
  if (!k) return NULL;
  if (c_first) r = sub ? PyNumber_Subtract(k, o) : PyNumber_Add(k, o);
  else r = sub ? PyNumber_Subtract(o, k) : PyNumber_Add(o, k);
  Py_DECREF(k);
  return r;
}

/* o // c and o % c (mod) of an object and a C integer, as Cython has
   them: an exact int in C, rounded down as Python's; anything else (or a
   0 divisor, for Python's error) as Python divides it */
static PyObject *__ntc_divmod_ll(PyObject *o, long long c, int mod) {
  PyObject *k, *r;
  if (PyLong_CheckExact(o) && c != 0) {
    int ov = 0;
    long long v = PyLong_AsLongLongAndOverflow(o, &ov);
    if (!ov && !(c == -1 && v == LLONG_MIN)) {
      long long q = v / c, m = v % c;
      if (m != 0 && ((m < 0) != (c < 0))) { q -= 1; m += c; }
      return __NTC_FROM_LL(mod ? m : q);
    }
  }
  k = __NTC_FROM_LL(c);
  if (!k) return NULL;
  r = mod ? PyNumber_Remainder(o, k) : PyNumber_FloorDivide(o, k);
  Py_DECREF(k);
  return r;
}

/* std/algorithm's procs of a Python object (see pyalgorithm.nim); an order
   is Nim's SortOrder, 0 for Descending */
/* a.sort(reverse=True) as Python sorts it: reversed, sorted and reversed
   again, so that equal items keep their order */
static int __ntc_list_sort(PyObject *l, int ascending) {
  if (ascending) return PyList_Sort(l);
  if (PyList_Reverse(l) < 0 || PyList_Sort(l) < 0) return -1;
  return PyList_Reverse(l);
}

static PyObject *__ntc_sorted(PyObject *o, int ascending) {
  PyObject *l = PySequence_List(o);
  if (l && __ntc_list_sort(l, ascending) < 0) Py_CLEAR(l);
  return l;
}

static PyObject *__ntc_reversed(PyObject *o) {
  PyObject *l = PySequence_List(o);
  if (l && PyList_Reverse(l) < 0) Py_CLEAR(l);
  return l;
}

/* each item <= the next (>= of Descending): 1, 0, or -1 */
static int __ntc_is_sorted(PyObject *a, int ascending) {
  Py_ssize_t n = PySequence_Size(a), i;
  PyObject *x, *y;
  int r = 1;
  if (n < 0) return -1;
  if (n < 2) return 1;
  if (!(x = PySequence_GetItem(a, 0))) return -1;
  for (i = 1; i < n && r == 1; i++) {
    if (!(y = PySequence_GetItem(a, i))) { r = -1; break; }
    r = PyObject_RichCompareBool(x, y, ascending ? Py_LE : Py_GE);
    Py_DECREF(x);
    x = y;
  }
  Py_DECREF(x);
  return r;
}

/* the first index whose item is not < key (not <= key, upper), as Nim's
   lowerBound and upperBound; -1 if it raised */
static Py_ssize_t __ntc_bound(PyObject *a, PyObject *key, int upper) {
  Py_ssize_t lo = 0, hi = PySequence_Size(a);
  if (hi < 0) return -1;
  while (lo < hi) {
    Py_ssize_t mid = lo + (hi - lo) / 2;
    PyObject *x = PySequence_GetItem(a, mid);
    int r;
    if (!x) return -1;
    r = PyObject_RichCompareBool(x, key, upper ? Py_LE : Py_LT);
    Py_DECREF(x);
    if (r < 0) return -1;
    if (r) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

/* the first index whose item == key, or -1 (with no exception) */
static Py_ssize_t __ntc_binary_search(PyObject *a, PyObject *key) {
  Py_ssize_t i = __ntc_bound(a, key, 0), n;
  PyObject *x;
  int r;
  if (i < 0) return -1;
  n = PySequence_Size(a);
  if (n < 0 || i >= n) return -1;
  if (!(x = PySequence_GetItem(a, i))) return -1;
  r = PyObject_RichCompareBool(x, key, Py_EQ);
  Py_DECREF(x);
  return r < 0 ? -1 : r ? i : -1;
}

static int __ntc_cmp(PyObject *a, PyObject *b, int op);

/* o op c (or c op o, c_first) of an object and a C integer: an exact int
   is compared in C */
static int __ntc_cmp_ll(PyObject *o, long long c, int op, int c_first) {
  PyObject *k;
  int r;
  if (PyLong_CheckExact(o)) {
    int ov = 0;
    long long v = PyLong_AsLongLongAndOverflow(o, &ov);
    if (ov || !(v == -1 && PyErr_Occurred())) {
      /* (-1, 0 or 1: o against c) */
      int s = ov ? ov : (v > c) - (v < c);
      if (c_first) s = -s;
      switch (op) {
        case Py_LT: return s < 0;
        case Py_LE: return s <= 0;
        case Py_EQ: return s == 0;
        case Py_NE: return s != 0;
        case Py_GT: return s > 0;
        default: return s >= 0;
      }
    }
    PyErr_Clear();
  }
  k = __NTC_FROM_LL(c);
  if (!k) return -1;
  r = c_first ? __ntc_cmp(k, o, op) : __ntc_cmp(o, k, op);
  Py_DECREF(k);
  return r;
}

static int __ntc_cmp(PyObject *a, PyObject *b, int op) {
  PyObject *r;
  int t;
  if (a == b && (op == Py_EQ || op == Py_NE) && (PyUnicode_CheckExact(a) || a == Py_None))
    return op == Py_EQ;
  r = PyObject_RichCompare(a, b, op);
  if (!r) return -1;
  t = __ntc_truth(r);
  Py_DECREF(r);
  return t;
}

/* a op b of two objects, as Python's operator has it (no identity
   shortcut, which only containers take): two exact ints, two exact
   floats or two exact strs compared in C, as Cython compares them */
static inline int __ntc_cmp_bool(PyObject *a, PyObject *b, int op) {
  PyTypeObject *t = Py_TYPE(a);
  if (t == Py_TYPE(b)) {
    int s = 2;
    if (t == &PyUnicode_Type) {
      if (op == Py_EQ || op == Py_NE)
        return (a == b || PyUnicode_Equal(a, b) == 1) == (op == Py_EQ);
      s = PyUnicode_Compare(a, b);
      if (s == -1 && PyErr_Occurred()) return -1;
    } else if (t == &PyLong_Type) {
      int o1, o2;
      long long x = PyLong_AsLongLongAndOverflow(a, &o1);
      long long y = PyLong_AsLongLongAndOverflow(b, &o2);
      if (!(o1 | o2)) s = (x > y) - (x < y);
    } else if (t == &PyFloat_Type) {
      double x = PyFloat_AsDouble(a), y = PyFloat_AsDouble(b);
      switch (op) {   /* (a NaN's: C's, as Python's) */
        case Py_LT: return x < y;
        case Py_LE: return x <= y;
        case Py_EQ: return x == y;
        case Py_NE: return x != y;
        case Py_GT: return x > y;
        default: return x >= y;
      }
    }
    if (s != 2) {
      switch (op) {
        case Py_LT: return s < 0;
        case Py_LE: return s <= 0;
        case Py_EQ: return s == 0;
        case Py_NE: return s != 0;
        case Py_GT: return s > 0;
        default: return s >= 0;
      }
    }
  }
  /* (of two objects: Python's own, its identity shortcut never taken) */
  return a != b ? PyObject_RichCompareBool(a, b, op) : __ntc_cmp(a, b, op);
}

/* `a[i]`'s index of a bytearray, as Python takes it (from its end where
   negative), or -1 (an IndexError). */
static inline Py_ssize_t __ntc_bytearray_ix(PyObject *o, Py_ssize_t i) {
  Py_ssize_t n = PyByteArray_Size(o);
  if (n < 0) return -1;
  if (i < 0) i += n;
  if (__ntc_likely((size_t)i < (size_t)n)) return i;
  PyErr_SetString(PyExc_IndexError, "bytearray index out of range");
  return -1;
}

/* `a[i] = v` of a bytearray (or a subclass's) of a byte: into its buffer,
   as Cython does, held while it changes; else Python's assignment. */
static inline int __ntc_bytearray_set(PyObject *o, Py_ssize_t i, long long v) {
  PyObject *k;
  int r = 1;
  if (v >= 0 && v < 256) {
    Py_ssize_t j;
    if (!__ntc_ft) {
      /* (the GIL is held: nothing resizes it meanwhile) */
      j = __ntc_bytearray_ix(o, i);
      if (j < 0) return -1;
      PyByteArray_AsString(o)[j] = (char)v;
      return 0;
    }
    Py_BEGIN_CRITICAL_SECTION(o);
    j = __ntc_bytearray_ix(o, i);
    if (j < 0) r = -1;
    else {
      PyByteArray_AsString(o)[j] = (char)v;
      r = 0;
    }
    Py_END_CRITICAL_SECTION();
    if (r <= 0) return r;
  }
  k = PyLong_FromLongLong(v);
  if (!k) return -1;
  r = PySequence_SetItem(o, i, k);
  Py_DECREF(k);
  return r;
}

/* Nim's `cmp(a, b)` of two objects: 0 where a == b, else -1 where a < b,
   else 1; -2 where Python raised. */
static int __ntc_cmp3(PyObject *a, PyObject *b) {
  int r = __ntc_cmp_bool(a, b, Py_EQ);
  if (r) return r < 0 ? -2 : 0;
  r = __ntc_cmp_bool(a, b, Py_LT);
  return r < 0 ? -2 : r ? -1 : 1;
}

/* Nim's `cmp`, as a Python function of two objects (a new reference) */
static PyObject *__ntc_cmp_tramp(PyObject *self, PyObject *const *args, Py_ssize_t n) {
  int r;
  (void)self;
  if (n != 2) {
    PyErr_SetString(PyExc_TypeError, "cmp takes 2 arguments");
    return NULL;
  }
  r = __ntc_cmp3(args[0], args[1]);
  return r == -2 ? NULL : PyLong_FromLong(r);
}
static PyMethodDef __ntc_cmp_def = {"cmp", (PyCFunction)(void (*)(void))__ntc_cmp_tramp,
  METH_FASTCALL, NULL};
static PyObject *__ntc_cmp_func(void) { return PyCFunction_New(&__ntc_cmp_def, NULL); }

/* ---- imports --------------------------------------------------------- */

static PyObject *__ntc_import(PyObject *name, PyObject *fromlist, int level) {
  return PyImport_ImportModuleLevelObject(name, __ntc_d, NULL, fromlist, level);
}

/* `import a.b.c as x`: the module a.b.c itself */
static PyObject *__ntc_import_as(PyObject *name, int level) {
  PyObject *m = PyImport_ImportModuleLevelObject(name, __ntc_d, NULL, NULL, level), *parts, *cur;
  Py_ssize_t i, n;
  if (!m) return NULL;
  parts = PyUnicode_Split(name, NULL, -1);
  if (!parts) { Py_DECREF(m); return NULL; }
  { PyObject *dot = PyUnicode_FromString("."); Py_DECREF(parts);
    parts = dot ? PyUnicode_Split(name, dot, -1) : NULL; Py_XDECREF(dot);
    if (!parts) { Py_DECREF(m); return NULL; } }
  n = PyList_Size(parts);
  cur = m;
  for (i = 1; i < n; i++) {
    PyObject *part = PyList_GetItemRef(parts, i);
    PyObject *next = part ? PyObject_GetAttr(cur, part) : NULL;
    Py_XDECREF(part);
    Py_DECREF(cur);
    cur = next;
    if (!cur) break;
  }
  Py_DECREF(parts);
  return cur;
}

__NTC_SHARED PyObject *__ntc_import_from(PyObject *module, PyObject *name) {
  PyObject *v, *modname, *full, *mods;
  if (PyObject_GetOptionalAttr(module, name, &v) != 0) return v;
  /* a submodule that is being imported */
  modname = PyObject_GetAttrString(module, "__name__");
  if (modname) {
    full = PyUnicode_FromFormat("%U.%U", modname, name);
    mods = PyImport_GetModuleDict();
    v = NULL;
    if (full && PyDict_GetItemRef(mods, full, &v) < 0) v = NULL;
    if (!v && full) {
      /* a submodule not imported yet: imported, as Python's `from` does */
      PyErr_Clear();
      PyObject *m = PyImport_Import(full);
      if (m) { Py_DECREF(m); v = PyObject_GetAttr(module, name); }
      else if (!PyErr_ExceptionMatches(PyExc_ModuleNotFoundError)) {
        Py_DECREF(full); Py_DECREF(modname); return NULL;
      }
    }
    Py_XDECREF(full);
    if (v) { Py_DECREF(modname); return v; }
    PyErr_Clear();
    PyErr_Format(PyExc_ImportError, "cannot import name %R from %R", name, modname);
    Py_DECREF(modname);
  }
  return NULL;
}

/* ---- a str built with += ---------------------------------------------- */

/* Joins the pieces a str has waiting (*parts, a list or NULL) into *s. */
static int __ntc_str_join(PyObject **s, PyObject **parts) {
  PyObject *sep, *r;
  if (!*parts) return 0;
  sep = PyUnicode_FromStringAndSize("", 0);
  r = sep ? PyUnicode_Join(sep, *parts) : NULL;
  Py_XDECREF(sep);
  if (!r) return -1;
  Py_DECREF(*s);
  *s = r;
  Py_CLEAR(*parts);
  return 0;
}

/* `*s += x`: a str is kept with the others, to be joined once; anything
   else is added as Python adds it. */
static int __ntc_str_add(PyObject **s, PyObject **parts, PyObject *x) {
  PyObject *r;
  if (PyUnicode_CheckExact(x) && (*parts || PyUnicode_CheckExact(*s))) {
    if (!*parts) {
      *parts = PyList_New(1);
      if (!*parts) return -1;
      PyList_SetItem(*parts, 0, Py_NewRef(*s));
    }
    return PyList_Append(*parts, x);
  }
  if (__ntc_str_join(s, parts) < 0) return -1;
  r = PyNumber_InPlaceAdd(*s, x);
  if (!r) return -1;
  Py_DECREF(*s);
  *s = r;
  return 0;
}

/* ---- another module's C side ---------------------------------------- */

/* A type's own basicsize, at the strictest alignment (as
   PyObject_GetTypeData aligns a class's own fields' start). */
static Py_ssize_t __ntc_aligned_basicsize(PyObject *type) {
  PyObject *bs = PyObject_GetAttrString(type, "__basicsize__");
  /* (CPython's alignment, from pyconfig.h: MSVC's C has no max_align_t) */
#ifdef ALIGNOF_MAX_ALIGN_T
  Py_ssize_t n, al = ALIGNOF_MAX_ALIGN_T;
#elif defined(_MSC_VER)
  /* (3.11's pyconfig.h has none: MSVC's, as 3.12's says it; the layout
     there is this file's own, see `__ntc_type_new`) */
  Py_ssize_t n, al = 8;
#else
  Py_ssize_t n, al = (Py_ssize_t)_Alignof(max_align_t);
#endif
  if (!bs) return -1;
  n = PyLong_AsSsize_t(bs);
  Py_DECREF(bs);
  if (n < 0) return -1;
  return (n + al - 1) / al * al;
}

/* Where a class's own fields start in an instance: after its base's. */
__NTC_SHARED Py_ssize_t __ntc_data_offset(PyObject *type) {
  PyObject *base = PyObject_GetAttrString(type, "__base__");
  Py_ssize_t n;
  if (!base) return -1;
  n = __ntc_aligned_basicsize(base);
  Py_DECREF(base);
  return n;
}

/* A type of `spec`, whose instances keep its own fields after those of
   `base` (`object`, if NULL): a size below zero and members of a
   Py_RELATIVE_OFFSET say so, which 3.12 reads. For 3.11 the spec is made
   absolute here first, as `__ntc_data_offset` counts it: the base's size,
   aligned, added to each (once: a spec made absolute stays so). */
static PyObject *__ntc_type_new(PyObject *module, PyType_Spec *spec, PyObject *base) {
#if !__NTC_HAVE_312
  if (spec->basicsize < 0) {
    PyType_Slot *sl;
    Py_ssize_t off = __ntc_aligned_basicsize(base ? base : (PyObject *)&PyBaseObject_Type);
    Py_ssize_t al = (Py_ssize_t)sizeof(void *);
    if (off < 0) return NULL;
    spec->basicsize = (int)(off + (-(Py_ssize_t)spec->basicsize + al - 1) / al * al);
    for (sl = spec->slots; sl->slot; sl++) {
      PyMemberDef *mb;
      if (sl->slot != Py_tp_members) continue;
      for (mb = (PyMemberDef *)sl->pfunc; mb->name; mb++)
        if (mb->flags & Py_RELATIVE_OFFSET) {
          mb->offset += off;
          mb->flags &= ~Py_RELATIVE_OFFSET;
        }
    }
  }
#endif
  return PyType_FromModuleAndSpec(module, spec, base);
}

#if !__NTC_HAVE_314 && __NTC_HAVE_312
/* 3.12's and 3.13's PyType_FromMetaclass take a Py_RELATIVE_OFFSET
   `__weaklistoffset__` at face value, as tp_weaklistoffset itself, with
   no offset added for where this class's own fields start (unlike an
   ordinary member, which that same call does add it to): a bad write at
   `obj + relativeOffset` once a weakref is made, with no SystemError or
   other sign of it (see the README's "The C Back End"). Patched by hand,
   on such a target, before the type is made: the base's own basicsize
   added to the member's offset, and Py_RELATIVE_OFFSET taken back off,
   so 3.12/3.13 take the sum as the absolute offset it now is. Harmless
   if this ever ran twice (a module reloaded?): skipped once already done. */
static int __ntc_fix_relative_member(PyMemberDef *memb, PyObject *base) {
  Py_ssize_t off;
  if (!(memb->flags & Py_RELATIVE_OFFSET)) return 0;
  off = __ntc_aligned_basicsize(base ? base : (PyObject *)&PyBaseObject_Type);
  if (off < 0) return -1;
  memb->offset += off;
  memb->flags &= ~Py_RELATIVE_OFFSET;
  return 0;
}

/* The same, for a type made with no explicit base (object, taken then to
   be): __ntc_func's and __ntc_gen's own __weaklistoffset__. */
static int __ntc_fix_relative_members(PyMemberDef *membs) {
  for (; membs->name; membs++)
    if (!strcmp(membs->name, "__weaklistoffset__") ||
        !strcmp(membs->name, "__dictoffset__") ||
        !strcmp(membs->name, "__vectorcalloffset__"))
      if (__ntc_fix_relative_member(membs, NULL) < 0) return -1;
  return 0;
}
#endif

/* What a module exports, for the other modules: its table of each name,
   address and C type, sorted by name, which `__ntc_capi__` holds (a
   capsule, whose context is the count). */
typedef struct { const char *name; void *p; const char *sig; } __ntc_xport;
static int __ntc_export(const __ntc_xport *x, Py_ssize_t n) {
  PyObject *cap = PyCapsule_New((void *)x, "__ntc_xport", NULL);
  int r;
  if (!cap) return -1;
  r = PyCapsule_SetContext(cap, (void *)n) < 0 ? -1 :
    PyDict_SetItemString(__ntc_d, "__ntc_capi__", cap);
  Py_DECREF(cap);
  return r;
}

/* A module's name, for an error's message. */
__NTC_SHARED const char *__ntc_nameof(PyObject *module) {
  const char *n = PyModule_GetName(module);
  if (!n) { PyErr_Clear(); n = "?"; }
  return n;
}

__NTC_SHARED void *__ntc_import_c(PyObject *module, const char *name, const char *sig) {
  PyObject *capi = PyObject_GetAttrString(module, "__ntc_capi__");
  const __ntc_xport *x;
  Py_ssize_t lo = 0, hi;
  void *p = NULL;
  if (!capi) goto missing;
  x = (const __ntc_xport *)PyCapsule_GetPointer(capi, "__ntc_xport");
  if (!x) goto missing;
  hi = (Py_ssize_t)PyCapsule_GetContext(capi);
  while (lo < hi) {   /* (the table is sorted by name) */
    Py_ssize_t mid = lo + (hi - lo) / 2;
    int c = strcmp(x[mid].name, name);
    if (c == 0) {
      if (strcmp(x[mid].sig, sig) != 0)
        PyErr_Format(PyExc_ImportError, "%s.%s is declared `%s` here, but is `%s`: rebuild both modules",
          __ntc_nameof(module), name, sig, x[mid].sig);
      else p = x[mid].p;
      Py_DECREF(capi);
      return p;
    }
    if (c < 0) lo = mid + 1; else hi = mid;
  }
missing:
  PyErr_Clear();
  PyErr_Format(PyExc_ImportError, "%s has no C name `%s`: rebuild both modules", __ntc_nameof(module), name);
  Py_XDECREF(capi);
  return NULL;
}

/* What a module tells the others of a class of its own. */
typedef struct { size_t size; void *vtable; } __ntc_typeinfo;

/* A class of another module, whose own data must be `size` bytes. */
__NTC_SHARED PyObject *__ntc_import_type(PyObject *module, const char *name, size_t size,
                                   Py_ssize_t *offset, void **vtable) {
  PyObject *t = PyObject_GetAttrString(module, name);
  char key[256];
  __ntc_typeinfo *ti;
  if (!t) return NULL;
  if (!PyType_Check(t)) {
    PyErr_Format(PyExc_TypeError, "%s.%s is not a type", __ntc_nameof(module), name);
    goto fail;
  }
  PyOS_snprintf(key, sizeof(key), "type %s", name);
  ti = (__ntc_typeinfo *)__ntc_import_c(module, key, "type");
  if (!ti) goto fail;
  if (ti->size != size) {
    PyErr_Format(PyExc_ImportError, "%s.%s has changed size (%zu, was %zu): rebuild the modules that use it",
      __ntc_nameof(module), name, ti->size, size);
    goto fail;
  }
  *vtable = ti->vtable;
  *offset = __ntc_data_offset(t);
  if (*offset < 0) goto fail;
  return t;
fail:
  Py_DECREF(t);
  return NULL;
}

/* Whether `module` is still being imported: one of an import cycle, which
   imported this one as it started. */
static int __ntc_initializing(PyObject *module) {
  PyObject *exc = PyErr_GetRaisedException();
  PyObject *spec = PyObject_GetAttrString(module, "__spec__"), *v = NULL;
  int r = 0;
  if (spec) v = PyObject_GetAttrString(spec, "_initializing");
  if (v) r = PyObject_IsTrue(v) == 1;
  Py_XDECREF(spec);
  Py_XDECREF(v);
  PyErr_Clear();
  PyErr_SetRaisedException(exc);
  return r;
}

/* The classes of other modules that a module uses, as it starts, each by
   its row: its module, imported as its first class is asked for, and
   where the type, the offset of its data and its vtable go. (A row of no
   class imports its module alone.) A `lazy` row's class, of a module of
   an import cycle that has not made it yet, is left for its first use
   (see `__ntc_lazy_type`). */
typedef struct {
  const char *name; size_t size; PyObject **type; Py_ssize_t *offset; void **vtable;
  int lazy;
} __ntc_tclass;
typedef struct { PyObject **module; const char *modname; const __ntc_tclass *c; } __ntc_timport;
__NTC_SHARED int __ntc_import_types(const __ntc_timport *x, Py_ssize_t n) {
  for (; n > 0; n--, x++) {
    const __ntc_tclass *c = x->c;
    if (!*x->module && !(*x->module = PyImport_ImportModule(x->modname))) return -1;
    if (!c) continue;   /* (its module alone) */
    *c->type = __ntc_import_type(*x->module, c->name, c->size, c->offset, c->vtable);
    if (!*c->type) {
      if (c->lazy && PyErr_ExceptionMatches(PyExc_AttributeError) &&
          __ntc_initializing(*x->module)) {
        PyErr_Clear();
        continue;
      }
      return -1;
    }
  }
  return 0;
}

/* A lazy row's class (see `__ntc_import_types`), as a function first
   uses it: by then its module has made it. If not (a module of the cycle
   used it as it started, or the module was built apart and has changed),
   there is no error to give back where a type is used: Python stops.
   (Under free threading two threads may both look it up, alike; the
   offset is written before the type, and each is read for itself.) */
__NTC_SHARED PyObject *__ntc_lazy_type(PyObject **type, Py_ssize_t *offset, void **vtable,
                                       const char *modname, const char *name, size_t size) {
  Py_ssize_t off = 0;
  void *vt = NULL;
  PyObject *m = PyImport_ImportModule(modname), *t = NULL;
  if (m) {
    t = __ntc_import_type(m, name, size, &off, &vt);
    Py_DECREF(m);
  }
  if (!t) {
    char msg[300];
    PyErr_Print();
    PyOS_snprintf(msg, sizeof(msg), "nimext: %s.%s, of a module of an import cycle, "
      "is used before that module has made it", modname, name);
    Py_FatalError(msg);
  }
  *offset = off;
  *vtable = vt;
  *type = t;
  return t;
}

/* Its offset, as `__ntc_lazy_type` finds it. */
__NTC_SHARED Py_ssize_t __ntc_lazy_off(PyObject **type, Py_ssize_t *offset, void **vtable,
                                       const char *modname, const char *name, size_t size) {
  Py_ssize_t off;
  (void)__ntc_lazy_type(type, &off, vtable, modname, name, size);
  *offset = off;
  return off;
}

static PyObject *__ntc_call1(PyObject *f, PyObject *a) {
  return PyObject_Vectorcall(f, &a, 1, NULL);
}

/* `name(f)`, `name` a builtin (`staticmethod`, `classmethod`); it takes
   `f`, which may be NULL (an error). */
static PyObject *__ntc_decorate(PyObject *name, PyObject *f) {
  PyObject *d, *r;
  if (!f) return NULL;
  d = __ntc_builtin(name);
  r = d ? __ntc_call1(d, f) : NULL;
  Py_XDECREF(d);
  Py_DECREF(f);
  return r;
}

/* `property(get, set)`; it takes both, either NULL where there is none
   (`err`: an error). */
static PyObject *__ntc_property(PyObject *name, PyObject *get, PyObject *set, int err) {
  PyObject *p = NULL, *r = NULL;
  if (!err) p = __ntc_builtin(name);
  if (p) r = PyObject_CallFunctionObjArgs(p, get ? get : Py_None, set, NULL);
  Py_XDECREF(p);
  Py_XDECREF(get);
  Py_XDECREF(set);
  return r;
}

/* Whether an error is set, asked where the GIL is released. */
static int __ntc_occurred_nogil(void) {
  PyGILState_STATE st = PyGILState_Ensure();
  int r = PyErr_Occurred() != NULL;
  PyGILState_Release(st);
  return r;
}

/* ---- with ------------------------------------------------------------ */

static PyObject *__ntc_exit_none(PyObject *exit) {
  PyObject *a[3] = {Py_None, Py_None, Py_None};
  return PyObject_Vectorcall(exit, a, 3, NULL);
}
__NTC_SHARED PyObject *__ntc_exit_exc(PyObject *exit, PyObject *exc) {
  PyObject *a[3], *r;
  a[0] = (PyObject *)Py_TYPE(exc);
  a[1] = exc;
  a[2] = PyException_GetTraceback(exc);
  if (!a[2]) a[2] = Py_NewRef(Py_None);
  r = PyObject_Vectorcall(exit, a, 3, NULL);
  Py_DECREF(a[2]);
  return r;
}

/* ---- memoryviews: one dimension, its items side by side -------------- */

typedef struct {
  char *data;
  Py_ssize_t len, itemsize, start;
  PyObject *obj;   /* the memoryview that keeps the memory; borrowed in a temporary */
} __ntc_memview;

/* A new reference in out->obj. */
static int __ntc_mv_get(PyObject *o, __ntc_memview *out, size_t itemsize, int writable) {
  Py_buffer view;
  PyObject *mv;
  memset(out, 0, sizeof(*out));
  if (o == Py_None) { out->obj = Py_NewRef(Py_None); return 0; }
  mv = PyMemoryView_FromObject(o);
  if (!mv) return -1;
  if (PyObject_GetBuffer(mv, &view, writable ? PyBUF_WRITABLE | PyBUF_STRIDES | PyBUF_FORMAT : PyBUF_STRIDES | PyBUF_FORMAT) < 0) {
    Py_DECREF(mv);
    return -1;
  }
  if (view.ndim != 1) {
    PyErr_Format(PyExc_ValueError, "Buffer has wrong number of dimensions (expected 1, got %d)", view.ndim);
    goto fail;
  }
  if ((size_t)view.itemsize != itemsize) {
    PyErr_Format(PyExc_ValueError, "Buffer dtype mismatch: its items are %zd bytes, expected %zu", view.itemsize, itemsize);
    goto fail;
  }
  if (view.strides && view.strides[0] != view.itemsize) {
    PyErr_SetString(PyExc_ValueError, "Buffer is not contiguous");
    goto fail;
  }
  out->data = (char *)view.buf;
  out->len = view.itemsize ? view.len / view.itemsize : 0;
  out->itemsize = view.itemsize;
  out->start = 0;
  out->obj = mv;
  PyBuffer_Release(&view);   /* (the memoryview itself keeps the memory) */
  return 0;
fail:
  PyBuffer_Release(&view);
  Py_DECREF(mv);
  return -1;
}
static void __ntc_mv_release(__ntc_memview *v) {
  Py_CLEAR(v->obj);
  v->data = NULL; v->len = 0;
}
static void __ntc_mv_assign(__ntc_memview *dst, const __ntc_memview *src) {
  PyObject *old = dst->obj;
  *dst = *src;
  Py_XINCREF(dst->obj);
  Py_XDECREF(old);
}
/* A view of part of one: borrows what it is a view of. */
static void __ntc_mv_slice(const __ntc_memview *src, Py_ssize_t lo, Py_ssize_t hi, __ntc_memview *dst) {
  if (lo < 0) { lo += src->len; if (lo < 0) lo = 0; }
  if (hi < 0) { hi += src->len; if (hi < 0) hi = 0; }
  if (hi > src->len) hi = src->len;
  if (lo > hi) lo = hi;
  *dst = *src;
  dst->data = src->data + lo * src->itemsize;
  dst->len = hi - lo;
  dst->start = src->start + lo;
}
static int __ntc_mv_copy(__ntc_memview *dst, const __ntc_memview *src) {
  if (dst->len != src->len) {
    PyErr_Format(PyExc_ValueError, "got differing extents in dimension 0 (got %zd and %zd)", dst->len, src->len);
    return -1;
  }
  memmove(dst->data, src->data, (size_t)(src->len * src->itemsize));
  return 0;
}
static PyObject *__ntc_mv_object(const __ntc_memview *v) {
  PyObject *lo, *hi, *sl, *r;
  if (!v->obj || v->obj == Py_None) Py_RETURN_NONE;
  lo = PyLong_FromSsize_t(v->start);
  hi = PyLong_FromSsize_t(v->start + v->len);
  sl = lo && hi ? PySlice_New(lo, hi, NULL) : NULL;
  r = sl ? PyObject_GetItem(v->obj, sl) : NULL;
  Py_XDECREF(lo); Py_XDECREF(hi); Py_XDECREF(sl);
  return r;
}

/* ---- Nim's seq of C values: a length, a capacity and the items ------- */

/* As Nim's: its length and a pointer to its capacity, which the items
   follow, NULL while it has none (two words, as `sizeof(seq[T])` is). A
   seq is a value: each variable owns its items, which nimext frees as the
   function that has it ends (a parameter's are its caller's). Its block
   keeps its items' size too, `__NTC_OWNS` of items that are seqs or
   strings of its own, which it frees and copies with it. */
typedef union {
  struct { Py_ssize_t cap; size_t isz; } h;
  long long __align_ll; double __align_d; void *__align_p;   /* (its items' alignment) */
} __ntc_seqp;
typedef struct { Py_ssize_t len; __ntc_seqp *p; } __ntc_seq;

/* An item size of seqs (Nim's `seq[string]`, `seq[seq[T]]`), each owned. */
#define __NTC_OWNS ((size_t)1 << (sizeof(size_t) * 8 - 1))
#define __NTC_SEQS (sizeof(__ntc_seq) | __NTC_OWNS)
/* An item size of Python objects (Nim's `seq[PyObject]`), a reference
   each, which the seq holds. */
#define __NTC_OBJS ((size_t)1 << (sizeof(size_t) * 8 - 2))
#define __NTC_PYS (sizeof(PyObject *) | __NTC_OBJS)
/* An item size of tuples or objects that hold objects, strings or seqs
   (Nim's `seq[(string, int)]`): with the flag, the address of what frees,
   copies and visits one (an `__ntc_elem`, which keeps its size). An
   address is of 64 bits, whose highest are zero. */
typedef struct {
  size_t size;
  void (*drop)(void *item);                    /* (what it holds freed, and it zeroed) */
  int (*dup)(void *dst, const void *src);      /* (`dst`, zeroed, a copy; -1 with none) */
  int (*visit)(const void *item, visitproc visit, void *arg);   /* (or NULL) */
} __ntc_elem;
#define __NTC_ELEM ((size_t)1 << (sizeof(size_t) * 8 - 3))
#define __NTC_HOLDS (__NTC_OWNS | __NTC_OBJS | __NTC_ELEM)
#define __NTC_ELEMS(isz) ((const __ntc_elem *)((isz) & ~__NTC_HOLDS))
#define __NTC_ELEM_OF(ops) ((size_t)(ops) | __NTC_ELEM)
#define __NTC_ISZ(isz) \
  (((isz) & __NTC_ELEM) ? __NTC_ELEMS(isz)->size : ((isz) & ~__NTC_HOLDS))

/* Its items, after the capacity. Room for one more is kept, zeroed after
   the last: a string's NUL, which makes `cstring(s)` free. */
#define __NTC_ITEMS(T, s) ((T *)((char *)(s).p + sizeof(__ntc_seqp)))
#define __NTC_CAP(s) ((s).p ? (s).p->h.cap : 0)
#define __NTC_END(s, isz) \
  do { if ((s).p) memset(__NTC_ITEMS(char, s) + (size_t)(s).len * __NTC_ISZ(isz), 0, \
                         __NTC_ISZ(isz)); } while (0)

__NTC_SHARED void __ntc_seq_free(__ntc_seq *s);
/* Items `a ..< b` of `s` freed, of seqs it owns. */
static void __ntc_seq_drop(__ntc_seq *s, Py_ssize_t a, Py_ssize_t b) {
  Py_ssize_t i;
  if (!s->p || !(s->p->h.isz & __NTC_HOLDS)) return;
  if (s->p->h.isz & __NTC_OBJS) {
    for (i = a; i < b; i++) Py_CLEAR(__NTC_ITEMS(PyObject *, *s)[i]);
    return;
  }
  if (s->p->h.isz & __NTC_ELEM) {
    const __ntc_elem *ops = __NTC_ELEMS(s->p->h.isz);
    for (i = a; i < b; i++) ops->drop(__NTC_ITEMS(char, *s) + (size_t)i * ops->size);
    return;
  }
  for (i = a; i < b; i++) __ntc_seq_free(&__NTC_ITEMS(__ntc_seq, *s)[i]);
}
__NTC_SHARED void __ntc_seq_free(__ntc_seq *s) {
  __ntc_seq_drop(s, 0, s->len);
  PyMem_Free(s->p);
  s->p = NULL; s->len = 0;
}
/* `dst` takes `src`'s items over (what it held is freed); `src` is empty. */
static void __ntc_seq_move(__ntc_seq *dst, __ntc_seq *src) {
  __ntc_seq old;
  if (dst == src) return;
  old = *dst;
  *dst = *src;
  src->p = NULL; src->len = 0;
  __ntc_seq_free(&old);
}
static int __ntc_seq_reserve(__ntc_seq *s, Py_ssize_t need, size_t isz) {
  Py_ssize_t cap = __NTC_CAP(*s);
  size_t sz = __NTC_ISZ(isz);
  __ntc_seqp *p;
  if (need <= cap) return 0;
  cap = cap > PY_SSIZE_T_MAX / 2 ? need : cap * 2;
  if (cap < need) cap = need;
  if (cap < 4) cap = 4;
  if ((size_t)cap >= ((size_t)PY_SSIZE_T_MAX - sizeof(__ntc_seqp)) / sz) {
    PyErr_NoMemory();
    return -1;
  }
  p = (__ntc_seqp *)PyMem_Realloc(s->p, sizeof(__ntc_seqp) + (size_t)(cap + 1) * sz);
  if (!p) { PyErr_NoMemory(); return -1; }
  p->h.cap = cap; p->h.isz = isz;
  s->p = p;
  /* (past the last, zeroed: of seqs, all, each one that holds none) */
  memset(__NTC_ITEMS(char, *s) + (size_t)s->len * sz, 0,
         (isz & __NTC_HOLDS) ? (size_t)(cap + 1 - s->len) * sz : sz);
  return 0;
}
/* `dst` becomes `n` zeroed items (what it held is freed). */
__NTC_SHARED int __ntc_seq_new(__ntc_seq *dst, Py_ssize_t n, size_t isz) {
  __ntc_seq r = {0};
  size_t sz = __NTC_ISZ(isz);
  if (n < 0) {
    PyErr_Format(PyExc_ValueError, "a seq's length is %zd", n);
    return -1;
  }
  if (n) {
    if ((size_t)n >= ((size_t)PY_SSIZE_T_MAX - sizeof(__ntc_seqp)) / sz) {
      PyErr_NoMemory();
      return -1;
    }
    r.p = (__ntc_seqp *)PyMem_Calloc(1, sizeof(__ntc_seqp) + (size_t)(n + 1) * sz);
    if (!r.p) { PyErr_NoMemory(); return -1; }
    r.p->h.cap = n; r.p->h.isz = isz;
    r.len = n;
  }
  __ntc_seq_move(dst, &r);
  return 0;
}
/* `n` items at `src` put at `dst`, zeroed: copies of them, each a seq of
   its own where they are seqs (`isz` of `__NTC_OWNS`). */
__NTC_SHARED int __ntc_seq_copyto(void *dst, const void *src, Py_ssize_t n, size_t isz);
/* `*dst`, whatever it held (not freed), a copy of `src`, whose items'
   size it keeps. */
static int __ntc_seq_dup(__ntc_seq *dst, __ntc_seq src) {
  size_t isz = src.p ? src.p->h.isz : 1;
  dst->p = NULL; dst->len = 0;
  if (!src.len) return 0;
  if (__ntc_seq_new(dst, src.len, isz) < 0) return -1;
  if (__ntc_seq_copyto(__NTC_ITEMS(char, *dst), __NTC_ITEMS(char, src), src.len, isz) < 0) {
    __ntc_seq_free(dst);
    return -1;
  }
  return 0;
}
__NTC_SHARED int __ntc_seq_copyto(void *dst, const void *src, Py_ssize_t n, size_t isz) {
  Py_ssize_t i;
  if (!n) return 0;
  if (!(isz & __NTC_HOLDS)) {
    memcpy(dst, src, (size_t)n * isz);
    return 0;
  }
  if (isz & __NTC_OBJS) {
    for (i = 0; i < n; i++) ((PyObject **)dst)[i] = Py_XNewRef(((PyObject *const *)src)[i]);
    return 0;
  }
  if (isz & __NTC_ELEM) {
    const __ntc_elem *ops = __NTC_ELEMS(isz);
    for (i = 0; i < n; i++)
      if (ops->dup((char *)dst + (size_t)i * ops->size,
                   (const char *)src + (size_t)i * ops->size) < 0) {
        while (i--) ops->drop((char *)dst + (size_t)i * ops->size);
        return -1;
      }
    return 0;
  }
  for (i = 0; i < n; i++)
    if (__ntc_seq_dup((__ntc_seq *)dst + i, ((const __ntc_seq *)src)[i]) < 0) {
      while (i--) __ntc_seq_free((__ntc_seq *)dst + i);
      return -1;
    }
  return 0;
}
/* `dst` becomes a copy of `src`'s items, which may be its own: in the
   memory it has, where that holds them, as Nim's. */
__NTC_SHARED int __ntc_seq_assign(__ntc_seq *dst, __ntc_seq src, size_t isz) {
  __ntc_seq r = {0};
  if (dst->p == src.p && dst->len == src.len) return 0;
  if (!(isz & __NTC_HOLDS) && dst->p != src.p && src.len <= __NTC_CAP(*dst)) {
    if (src.len) memcpy(__NTC_ITEMS(char, *dst), __NTC_ITEMS(char, src), (size_t)src.len * isz);
    dst->len = src.len;
    __NTC_END(*dst, isz);
    return 0;
  }
  if (__ntc_seq_new(&r, src.len, isz) < 0) return -1;
  if (__ntc_seq_copyto(__NTC_ITEMS(char, r), __NTC_ITEMS(char, src), src.len, isz) < 0) {
    __ntc_seq_free(&r);
    return -1;
  }
  __ntc_seq_move(dst, &r);
  return 0;
}
static int __ntc_seq_setlen(__ntc_seq *s, Py_ssize_t n, size_t isz) {
  size_t sz = __NTC_ISZ(isz);
  if (n < 0) {
    PyErr_Format(PyExc_ValueError, "a seq's length is %zd", n);
    return -1;
  }
  if (__ntc_seq_reserve(s, n, isz) < 0) return -1;
  if (n < s->len) __ntc_seq_drop(s, n, s->len);
  if (n > s->len && s->p)
    memset(__NTC_ITEMS(char, *s) + (size_t)s->len * sz, 0, (size_t)(n - s->len) * sz);
  s->len = n;
  __NTC_END(*s, isz);
  return 0;
}
/* `s` with `o`'s items after its own (`o` may be `s` itself). */
static int __ntc_seq_extend(__ntc_seq *s, __ntc_seq o, size_t isz) {
  Py_ssize_t at = s->len;
  size_t sz = __NTC_ISZ(isz);
  int self = o.p == s->p;
  if (!o.len) return 0;
  if (__ntc_seq_reserve(s, at + o.len, isz) < 0) return -1;
  if (__ntc_seq_copyto(__NTC_ITEMS(char, *s) + (size_t)at * sz,
        self ? __NTC_ITEMS(char, *s) : __NTC_ITEMS(char, o), o.len, isz) < 0) return -1;
  s->len = at + o.len;
  __NTC_END(*s, isz);
  return 0;
}
static int __ntc_seq_cat(__ntc_seq *dst, __ntc_seq a, __ntc_seq b, size_t isz) {
  __ntc_seq r = {0};
  size_t sz = __NTC_ISZ(isz);
  if (__ntc_seq_new(&r, a.len + b.len, isz) < 0) return -1;
  if (__ntc_seq_copyto(__NTC_ITEMS(char, r), __NTC_ITEMS(char, a), a.len, isz) < 0 ||
      __ntc_seq_copyto(__NTC_ITEMS(char, r) + (size_t)a.len * sz, __NTC_ITEMS(char, b), b.len,
        isz) < 0) {
    __ntc_seq_free(&r);   /* (each item a copy, or none) */
    return -1;
  }
  __ntc_seq_move(dst, &r);
  return 0;
}
/* `s[a ..< b]`, a copy (empty where `b` is before `a`, as Nim's). */
static int __ntc_seq_slice(__ntc_seq *dst, __ntc_seq s, Py_ssize_t a, Py_ssize_t b, size_t isz) {
  __ntc_seq r = {0};
  if (b < a) b = a;
  if (a < 0 || b > s.len) {
    PyErr_Format(PyExc_IndexError, "index %zd not in 0 .. %zd", a < 0 ? a : b - 1, s.len - 1);
    return -1;
  }
  if (__ntc_seq_new(&r, b - a, isz) < 0) return -1;
  if (__ntc_seq_copyto(__NTC_ITEMS(char, r), __NTC_ITEMS(char, s) + (size_t)a * __NTC_ISZ(isz),
        b - a, isz) < 0) {
    __ntc_seq_free(&r);
    return -1;
  }
  __ntc_seq_move(dst, &r);
  return 0;
}
/* ---- Nim's openArray of C values: a pointer to the first item and their
   number, a view of an array's, a seq's or a string's (see emit.nim) ---- */

/* A seq's items, as an openArray points at them (NULL of none). */
#define __NTC_OAP(s) ((s).p ? (void *)__NTC_ITEMS(char, s) : NULL)
/* Nim's check of `toOpenArray(x, a, b)` of `n` items: 0, or -1 (an
   IndexError), unless it is empty (`b == a - 1`). */
static int __ntc_oa_check(Py_ssize_t a, Py_ssize_t b, Py_ssize_t n) {
  if (__ntc_likely(b - a == -1 || ((size_t)a < (size_t)n && (size_t)b < (size_t)n))) return 0;
  PyErr_Format(PyExc_IndexError, "index out of bounds: %zd .. %zd not in 0 .. %zd", a, b, n - 1);
  return -1;
}
/* A seq of items `a ..< b` of the `n` at `p`, a copy (empty where `b` is
   before `a`, as a seq's slice is). */
static int __ntc_seq_of(__ntc_seq *dst, const void *p, Py_ssize_t n, Py_ssize_t a,
                        Py_ssize_t b, size_t isz) {
  __ntc_seq r = {0};
  if (b < a) b = a;
  if (a < 0 || b > n) {
    PyErr_Format(PyExc_IndexError, "index %zd not in 0 .. %zd", a < 0 ? a : b - 1, n - 1);
    return -1;
  }
  if (__ntc_seq_new(&r, b - a, isz) < 0) return -1;
  if (__ntc_seq_copyto(__NTC_ITEMS(char, r), (const char *)p + (size_t)a * __NTC_ISZ(isz),
        b - a, isz) < 0) {
    __ntc_seq_free(&r);
    return -1;
  }
  __ntc_seq_move(dst, &r);
  return 0;
}

/* `i`, an index of `n` items, or -1 (an IndexError, as Nim's). */
/* A value converted into a range it is not in: Nim's `RangeDefect`. */
static int __ntc_range_err(long long v, long long lo, long long hi) {
  PyErr_Format(PyExc_ValueError, "value out of range: %lld notin %lld .. %lld", v, lo, hi);
  return 1;
}
static Py_ssize_t __ntc_ix(Py_ssize_t i, Py_ssize_t n) {
  if (__ntc_likely((size_t)i < (size_t)n)) return i;
  if (n == 0) PyErr_SetString(PyExc_IndexError, "index out of bounds, the container is empty");
  else PyErr_Format(PyExc_IndexError, "index %zd not in 0 .. %zd", i, n - 1);
  return -1;
}
/* `delete(s, i)`: item `i` out (freed, of seqs), those after it moved
   down, in order. */
static int __ntc_seq_delete(__ntc_seq *s, Py_ssize_t i, size_t isz) {
  size_t sz = __NTC_ISZ(isz);
  char *p;
  if (__ntc_ix(i, s->len) < 0) return -1;
  __ntc_seq_drop(s, i, i + 1);
  p = __NTC_ITEMS(char, *s);
  memmove(p + (size_t)i * sz, p + (size_t)(i + 1) * sz, (size_t)(s->len - i - 1) * sz);
  s->len--;
  __NTC_END(*s, isz);
  return 0;
}
/* `del(s, i)`: item `i` out (freed, of seqs), the last moved to it. */
static int __ntc_seq_del(__ntc_seq *s, Py_ssize_t i, size_t isz) {
  size_t sz = __NTC_ISZ(isz);
  char *p;
  if (__ntc_ix(i, s->len) < 0) return -1;
  __ntc_seq_drop(s, i, i + 1);
  p = __NTC_ITEMS(char, *s);
  if (i != s->len - 1) memcpy(p + (size_t)i * sz, p + (size_t)(s->len - 1) * sz, sz);
  s->len--;
  __NTC_END(*s, isz);
  return 0;
}
/* `insert(s, x, i)`: room at `i` (`0 .. len`), zeroed, those from it on
   moved up; the caller puts `x` there. */
static int __ntc_seq_insert(__ntc_seq *s, Py_ssize_t i, size_t isz) {
  size_t sz = __NTC_ISZ(isz);
  char *p;
  if (i < 0 || i > s->len) {
    PyErr_Format(PyExc_IndexError, "index %zd not in 0 .. %zd", i, s->len);
    return -1;
  }
  if (__ntc_seq_reserve(s, s->len + 1, isz) < 0) return -1;
  p = __NTC_ITEMS(char, *s);
  memmove(p + (size_t)(i + 1) * sz, p + (size_t)i * sz, (size_t)(s->len - i) * sz);
  memset(p + (size_t)i * sz, 0, sz);
  s->len++;
  __NTC_END(*s, isz);
  return 0;
}
/* ---- std/algorithm of C values: of `cmp`, Nim's `system.cmp` of their
   type (see emit.nim's `cmpFunc`), the items moved as their bytes ---- */

typedef int (*__ntc_ccmpf)(const void *, const void *);

/* `sort(a, order)`: Nim's merge sort, step for step (so the same order of
   equal items, and of a `cmp` that is no order, NaN's); `order` 1, or -1
   of Descending. */
/* (A `cmp` that raised gives `__NTC_CMP_ERR`: the merge under way is
   finished as it stands, each item kept once, and the sort fails.) */
#define __NTC_CMP_ERR INT_MIN
typedef int (*__ntc_ccmpx)(const void *, const void *, void *);
static int __ntc_csortx(void *base, Py_ssize_t n, size_t sz, __ntc_ccmpx cmp, void *ctx, int order) {
  char *a = (char *)base, *b;
  Py_ssize_t s, m, lo, hi, i, j, k;
  int c, failed = 0;
  if (n < 2) return 0;
  b = (char *)PyMem_Malloc((size_t)(n / 2 + 1) * sz);
  if (!b) { PyErr_NoMemory(); return -1; }
  for (s = 1; s < n; s *= 2) {
    for (m = n - 1 - s; m >= 0; m -= 2 * s) {
      lo = m - s + 1 > 0 ? m - s + 1 : 0;
      hi = m + s;
      /* (`mergeAlt`: nothing to do where the runs are in order) */
      c = cmp(a + (size_t)m * sz, a + (size_t)(m + 1) * sz, ctx);
      if (c == __NTC_CMP_ERR) { failed = 1; break; }
      if (c * order <= 0) continue;
      memcpy(b, a + (size_t)lo * sz, (size_t)(m - lo + 1) * sz);
      j = m + 1; i = 0; k = lo;
      while (k < j && j <= hi) {
        c = cmp(b + (size_t)i * sz, a + (size_t)j * sz, ctx);
        if (c == __NTC_CMP_ERR) { failed = 1; break; }
        if (c * order <= 0)
          memcpy(a + (size_t)k * sz, b + (size_t)i++ * sz, sz);
        else memcpy(a + (size_t)k * sz, a + (size_t)j++ * sz, sz);
        k++;
      }
      if (k < j) memcpy(a + (size_t)k * sz, b + (size_t)i * sz, (size_t)(j - k) * sz);
      if (failed) break;
    }
    if (failed) break;
  }
  PyMem_Free(b);
  return failed ? -1 : 0;
}
static int __ntc_ccmp_plain(const void *a, const void *b, void *ctx) {
  return (*(__ntc_ccmpf *)ctx)(a, b);
}
static int __ntc_csort(void *base, Py_ssize_t n, size_t sz, __ntc_ccmpf cmp, int order) {
  return __ntc_csortx(base, n, sz, __ntc_ccmp_plain, (void *)&cmp, order);
}
/* `isSorted(a, order)` */
static int __ntc_cis_sorted(const void *base, Py_ssize_t n, size_t sz, __ntc_ccmpf cmp, int order) {
  const char *a = (const char *)base;
  Py_ssize_t i;
  for (i = 0; i < n - 1; i++)
    if (cmp(a + (size_t)i * sz, a + (size_t)(i + 1) * sz) * order > 0) return 0;
  return 1;
}
/* `binarySearch(a, key)`, as Nim's finds it: the same index of equal ones. */
static Py_ssize_t __ntc_cbsearch(const void *base, Py_ssize_t n, size_t sz, __ntc_ccmpf cmp,
                                const void *key) {
  const char *a = (const char *)base;
  Py_ssize_t r = 0, step, i, b, mid;
  int c;
  if (n == 0) return -1;
  if (n == 1) return cmp(a, key) == 0 ? 0 : -1;
  if ((n & (n - 1)) == 0) {
    for (step = n >> 1; step > 0; step >>= 1) {
      i = r | step;
      c = cmp(a + (size_t)i * sz, key);
      if (c == 0) return i;
      if (c < 0) r = i;
    }
    return cmp(a + (size_t)r * sz, key) != 0 ? -1 : r;
  }
  b = n;
  while (r < b) {
    mid = (r + b) >> 1;
    c = cmp(a + (size_t)mid * sz, key);
    if (c == 0) return mid;
    if (c < 0) r = mid + 1; else b = mid;
  }
  return r >= n || cmp(a + (size_t)r * sz, key) != 0 ? -1 : r;
}
/* `lowerBound(a, key)`, of `upper` `upperBound(a, key)`. */
static Py_ssize_t __ntc_cbound(const void *base, Py_ssize_t n, size_t sz, __ntc_ccmpf cmp,
                              const void *key, int upper) {
  const char *a = (const char *)base;
  Py_ssize_t r = 0, count = n, step, pos;
  while (count != 0) {
    step = count >> 1;
    pos = r + step;
    if (cmp(a + (size_t)pos * sz, key) < upper) { r = pos + 1; count -= step + 1; }
    else count = step;
  }
  return r;
}
/* `reverse(a, first, last)` of `n` items: those from `first` to `last`. */
static int __ntc_creverse(void *base, Py_ssize_t n, size_t sz, Py_ssize_t x, Py_ssize_t y) {
  char *a = (char *)base, t[64];
  if (x < y && (__ntc_ix(x, n) < 0 || __ntc_ix(y, n) < 0)) return -1;
  for (; x < y; x++, y--) {
    size_t off = 0;
    while (off < sz) {   /* (swapped in parts of `t`) */
      size_t k = sz - off < sizeof t ? sz - off : sizeof t;
      memcpy(t, a + (size_t)x * sz + off, k);
      memcpy(a + (size_t)x * sz + off, a + (size_t)y * sz + off, k);
      memcpy(a + (size_t)y * sz + off, t, k);
      off += k;
    }
  }
  return 0;
}
/* An item's str or repr for a seq's `$` (of a new reference, which it
   releases). */
static PyObject *__ntc_seq_str(PyObject *x) {
  PyObject *r;
  if (!x) return NULL;
  r = PyObject_Str(x);
  Py_DECREF(x);
  return r;
}
static PyObject *__ntc_seq_repr(PyObject *x) {
  PyObject *r;
  if (!x) return NULL;
  r = PyObject_Repr(x);
  Py_DECREF(x);
  return r;
}
/* `s.pop()`'s index: the last, or -1 (an IndexError). */
/* The collector's visit of the objects a seq holds, or its seqs do. */
static int __ntc_seq_visit(__ntc_seq s, visitproc visit, void *arg) {
  Py_ssize_t i;
  int r;
  if (!s.p || !(s.p->h.isz & __NTC_HOLDS)) return 0;
  for (i = 0; i < s.len; i++) {
    if (s.p->h.isz & __NTC_OBJS) Py_VISIT(__NTC_ITEMS(PyObject *, s)[i]);
    else if (s.p->h.isz & __NTC_ELEM) {
      const __ntc_elem *ops = __NTC_ELEMS(s.p->h.isz);
      if (ops->visit &&
          (r = ops->visit(__NTC_ITEMS(char, s) + (size_t)i * ops->size, visit, arg))) return r;
    }
    else if ((r = __ntc_seq_visit(__NTC_ITEMS(__ntc_seq, s)[i], visit, arg))) return r;
  }
  return 0;
}
/* An object a seq held, its reference taken (None of nil). */
static PyObject *__ntc_obj_take(PyObject **at) {
  PyObject *o = *at;
  *at = NULL;
  return o ? o : Py_NewRef(Py_None);
}
static Py_ssize_t __ntc_seq_pop(__ntc_seq *s) {
  if (!s->len) {
    PyErr_SetString(PyExc_IndexError, "index out of bounds, the container is empty");
    return -1;
  }
  return --s->len;
}

/* ---- Nim's string: a seq of chars, UTF-8 bytes, NUL after the last ---- */

/* A literal: a seq that no one owns, never freed (a variable that holds
   one has a copy). */
#define __NTC_STRLIT(name, n, text) \
  static struct { __ntc_seqp h; char d[(n) + 1]; } name = {{{n, 1}}, text}
#define __NTC_LIT(name, n) ((__ntc_seq){n, &name.h})
#define __NTC_CSTR(s) ((s).p ? __NTC_ITEMS(char, s) : (char *)"")

/* Nim's `getCurrentExceptionMsg()`: Python's `str` of the exception being
   handled, "" where there is none. */
static PyObject *__ntc_handled_msg(void) {
  PyObject *exc = PyErr_GetHandledException(), *r;
  if (!exc || exc == Py_None) {
    Py_XDECREF(exc);
    return PyUnicode_FromStringAndSize("", 0);
  }
  r = PyObject_Str(exc);
  Py_DECREF(exc);
  return r;
}
/* A str of `s`'s bytes, UTF-8, of "surrogateescape": a byte no UTF-8
   decodes is the lone surrogate U+DC80 + it. */
static PyObject *__ntc_nstr_box(__ntc_seq s) {
  return PyUnicode_DecodeUTF8(__NTC_CSTR(s), s.len, "surrogateescape");
}
/* `s` as Nim's `addQuoted` writes it, in `$` of a seq: in quotes, an
   ASCII byte escaped as `addEscapedChar` escapes it. */
static PyObject *__ntc_nstr_quoted(__ntc_seq s) {
  static const char hex[] = "0123456789ABCDEF";
  const unsigned char *p = (const unsigned char *)__NTC_CSTR(s);
  Py_ssize_t i, n = 0;
  char *b, *q;
  PyObject *r;
  if (s.len > (PY_SSIZE_T_MAX - 2) / 4) return PyErr_NoMemory();
  b = (char *)PyMem_Malloc((size_t)s.len * 4 + 2);
  if (!b) return PyErr_NoMemory();
  q = b;
  *q++ = '"';
  for (i = 0; i < s.len; i++) {
    unsigned char c = p[i];
    const char *e = NULL;
    switch (c) {
      case '\a': e = "\\a"; break;   case '\b': e = "\\b"; break;
      case '\t': e = "\\t"; break;   case '\n': e = "\\n"; break;
      case '\v': e = "\\v"; break;   case '\f': e = "\\f"; break;
      case '\r': e = "\\r"; break;   case 27: e = "\\e"; break;
      case '\\': e = "\\\\"; break;  case '\'': e = "\\'"; break;
      case '"': e = "\\\""; break;
      default: break;
    }
    if (e) { *q++ = e[0]; *q++ = e[1]; }
    else if (c < 32 || c == 127) { *q++ = '\\'; *q++ = 'x'; *q++ = hex[c >> 4]; *q++ = hex[c & 15]; }
    else *q++ = (char)c;
  }
  *q++ = '"';
  n = q - b;
  r = PyUnicode_DecodeUTF8(b, n, "surrogateescape");
  PyMem_Free(b);
  return r;
}
/* `*out` becomes the UTF-8 bytes of the str `o` (its lone surrogates of
   "surrogateescape" the bytes they stand for): a TypeError of another
   object. */
static int __ntc_nstr_unbox(PyObject *o, __ntc_seq *out) {
  Py_ssize_t n;
  const char *p;
  PyObject *b = NULL;
  int r;
  if (__ntc_unlikely(!PyUnicode_Check(o))) {
#if __NTC_HAVE_313
    PyErr_Format(PyExc_TypeError, "Expected str, got %T", o);
#else
    PyObject *on = __ntc_tpname((PyObject *)Py_TYPE(o));
    PyErr_Format(PyExc_TypeError, "Expected str, got %U", on);
    Py_XDECREF(on);
#endif
    return -1;
  }
  p = PyUnicode_AsUTF8AndSize(o, &n);
  if (__ntc_unlikely(!p)) {
    if (!PyErr_ExceptionMatches(PyExc_UnicodeEncodeError)) return -1;
    PyErr_Clear();
    b = PyUnicode_AsEncodedString(o, "utf-8", "surrogateescape");
    if (!b) return -1;
    p = PyBytes_AsString(b);
    n = PyBytes_Size(b);
  }
  r = __ntc_seq_new(out, n, 1);
  if (r == 0 && n) memcpy(__NTC_ITEMS(char, *out), p, (size_t)n);
  Py_XDECREF(b);
  return r;
}
/* Of a new reference to a str, which it releases: NULL passes. */
static int __ntc_nstr_unbox_new(PyObject *o, __ntc_seq *out) {
  int r;
  if (!o) return -1;
  r = __ntc_nstr_unbox(o, out);
  Py_DECREF(o);
  return r;
}
/* The bytes of a C string, to its NUL (NULL is ""). */
static int __ntc_nstr_of(__ntc_seq *out, const char *p, Py_ssize_t n) {
  if (n < 0) n = p ? (Py_ssize_t)strlen(p) : 0;
  if (__ntc_seq_new(out, n, 1) < 0) return -1;
  if (n) memcpy(__NTC_ITEMS(char, *out), p, (size_t)n);
  return 0;
}
/* Nim's `allocCStringArray`: C's array of a C string of each, NULL
   after the last; and `deallocCStringArray`, which gives it back. */
static char **__ntc_cstrarr_new(const __ntc_seq *a, Py_ssize_t n) {
  char **r = (char **)calloc((size_t)n + 1, sizeof(char *));
  Py_ssize_t i;
  for (i = 0; r && i < n; i++) {
    r[i] = (char *)calloc((size_t)a[i].len + 1, 1);
    if (!r[i]) {
      while (i > 0) free(r[--i]);
      free(r);
      r = NULL;
      break;
    }
    if (a[i].len) memcpy(r[i], __NTC_ITEMS(char, a[i]), (size_t)a[i].len);
  }
  if (!r) PyErr_NoMemory();
  return r;
}
static void __ntc_cstrarr_free(char **a) {
  char **p;
  if (!a) return;
  for (p = a; *p; p++) free(*p);
  free(a);
}
static int __ntc_nstr_addc(__ntc_seq *s, char c) {
  if (__ntc_unlikely(s->len >= __NTC_CAP(*s)) && __ntc_seq_reserve(s, s->len + 1, 1) < 0)
    return -1;
  __NTC_ITEMS(char, *s)[s->len++] = c;
  __NTC_ITEMS(char, *s)[s->len] = 0;
  return 0;
}
/* A code point's UTF-8 (a str's character, which Nim takes for a char). */
static int __ntc_nstr_addcp(__ntc_seq *s, Py_UCS4 c) {
  char b[4];
  int n = 0, i;
  if (c < 0x80) b[n++] = (char)c;
  else if (c < 0x800) { b[n++] = (char)(0xC0 | (c >> 6)); b[n++] = (char)(0x80 | (c & 0x3F)); }
  else if (c < 0x10000) {
    b[n++] = (char)(0xE0 | (c >> 12)); b[n++] = (char)(0x80 | ((c >> 6) & 0x3F));
    b[n++] = (char)(0x80 | (c & 0x3F));
  } else {
    b[n++] = (char)(0xF0 | (c >> 18)); b[n++] = (char)(0x80 | ((c >> 12) & 0x3F));
    b[n++] = (char)(0x80 | ((c >> 6) & 0x3F)); b[n++] = (char)(0x80 | (c & 0x3F));
  }
  for (i = 0; i < n; i++)
    if (__ntc_nstr_addc(s, b[i]) < 0) return -1;
  return 0;
}
static int __ntc_nstr_adds(__ntc_seq *s, const char *p, Py_ssize_t n) {
  int self = s->p && p >= __NTC_ITEMS(char, *s) && p <= __NTC_ITEMS(char, *s) + s->len;
  Py_ssize_t off = self ? p - __NTC_ITEMS(char, *s) : 0;
  if (!n) return 0;
  if (__ntc_seq_reserve(s, s->len + n, 1) < 0) return -1;
  if (self) p = __NTC_ITEMS(char, *s) + off;
  memmove(__NTC_ITEMS(char, *s) + s->len, p, (size_t)n);
  s->len += n;
  __NTC_ITEMS(char, *s)[s->len] = 0;
  return 0;
}
/* system's `substr(s, first, last)`: `s[first .. last]`, of `first` no
   less than 0 and `last` no more than `s`'s last index (none past them). */
/* Nim's `raise newOSError(code, info)`: Python's `OSError` of the system's
   error `code` (`errno`; on Windows `winerror`, and the `errno` Python
   takes it for) and Nim's message, `msg` (`osErrorMsg(code)`) and `info`:
   the subclass Python has for the code (`FileNotFoundError`). */
static void __ntc_raise_oserror(int code, __ntc_seq msg, __ntc_seq info) {
  static const char more[] = "Additional info: ";
  PyObject *m = NULL, *inst;
  __ntc_seq s = {0};
  if (__ntc_nstr_adds(&s, __NTC_CSTR(msg), msg.len) < 0) goto done;
  if (info.len > 0) {
    if (s.len > 0 && __NTC_CSTR(s)[s.len - 1] != '\n' && __ntc_nstr_addc(&s, '\n') < 0) goto done;
    if (__ntc_nstr_adds(&s, more, sizeof more - 1) < 0 ||
        __ntc_nstr_adds(&s, __NTC_CSTR(info), info.len) < 0) goto done;
  }
  if (s.len == 0 && __ntc_nstr_adds(&s, "unknown OS error", 16) < 0) goto done;
  if (!(m = __ntc_nstr_box(s))) goto done;
#ifdef _WIN32
  inst = PyObject_CallFunction(PyExc_OSError, "iOOi", 0, m, Py_None, code);
#else
  inst = PyObject_CallFunction(PyExc_OSError, "iO", code, m);
#endif
  if (inst) {
    PyErr_SetObject((PyObject *)Py_TYPE(inst), inst);
    Py_DECREF(inst);
  }
done:
  Py_XDECREF(m);
  __ntc_seq_free(&s);
}
static int __ntc_nstr_sub(__ntc_seq *out, __ntc_seq s, Py_ssize_t first, Py_ssize_t last) {
  if (first < 0) first = 0;
  if (last > s.len - 1) last = s.len - 1;
  return __ntc_nstr_of(out, __NTC_CSTR(s) + (last >= first ? first : 0),
                       last >= first ? last - first + 1 : 0);
}
/* system's `parseBiggestFloat(s, number)` (Nim's `nimParseBiggestFloat`,
   step for step): how many of the `n` bytes at `s` the float takes, 0 of
   none, and `*out` its value. */
static Py_ssize_t __ntc_parse_float(const char *s, Py_ssize_t n, double *out) {
  static const double powtens[] = {1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9,
    1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22};
#define __NTC_ID(c) (((c) >= 'a' && (c) <= 'z') || ((c) >= 'A' && (c) <= 'Z') || \
                     ((c) >= '0' && (c) <= '9') || (c) == '_')
#define __NTC_DIG(c) ((c) >= '0' && (c) <= '9')
  Py_ssize_t i = 0, kdigits = 0, fdigits = 0, exponent = 0, fracExponent = 0;
  Py_ssize_t expSign = 1, firstDigit = -1, realExponent, absExponent, digits, endPos;
  Py_ssize_t ti = 0, maxlen, dropped = 0;
  double sign = 1.0;
  uint64_t integer = 0;
  int hasSign = 0, expNegative;
  char t[500];
  if (i < n && (s[i] == '+' || s[i] == '-')) {
    hasSign = 1;
    if (s[i] == '-') sign = -1.0;
    i++;
  }
  if (i + 2 < n && (s[i] == 'N' || s[i] == 'n')) {
    if ((s[i + 1] == 'A' || s[i + 1] == 'a') && (s[i + 2] == 'N' || s[i + 2] == 'n') &&
        (i + 3 >= n || !__NTC_ID(s[i + 3]))) {
      *out = sign < 0 ? -NAN : NAN;
      return i + 3;
    }
    return 0;
  }
  if (i + 2 < n && (s[i] == 'I' || s[i] == 'i')) {
    if ((s[i + 1] == 'N' || s[i + 1] == 'n') && (s[i + 2] == 'F' || s[i + 2] == 'f') &&
        (i + 3 >= n || !__NTC_ID(s[i + 3]))) {
      *out = INFINITY * sign;
      return i + 3;
    }
    return 0;
  }
  if (i < n && __NTC_DIG(s[i])) firstDigit = s[i] - '0';
  while (i < n && __NTC_DIG(s[i])) {
    kdigits++;
    integer = integer * 10u + (uint64_t)(s[i] - '0');
    i++;
    while (i < n && s[i] == '_') i++;
  }
  if (i < n && s[i] == '.') {
    i++;
    if (kdigits <= 0)
      while (i < n && s[i] == '0') {
        fracExponent++;
        i++;
        while (i < n && s[i] == '_') i++;
      }
    if (firstDigit == -1 && i < n && __NTC_DIG(s[i])) firstDigit = s[i] - '0';
    while (i < n && __NTC_DIG(s[i])) {
      fdigits++;
      fracExponent++;
      integer = integer * 10u + (uint64_t)(s[i] - '0');
      i++;
      while (i < n && s[i] == '_') i++;
    }
  }
  if (kdigits + fdigits <= 0 && (i == 0 || (i == 1 && hasSign))) return 0;
  if (i + 1 < n && (s[i] == 'e' || s[i] == 'E')) {
    i++;
    if (s[i] == '+' || s[i] == '-') {
      if (s[i] == '-') expSign = -1;
      i++;
    }
    if (i >= n || !__NTC_DIG(s[i])) return 0;
    while (i < n && __NTC_DIG(s[i])) {
      if (exponent < 100000000) exponent = exponent * 10 + (s[i] - '0');
      i++;
      while (i < n && s[i] == '_') i++;
    }
  }
  realExponent = expSign * exponent - fracExponent;
  expNegative = realExponent < 0;
  absExponent = realExponent < 0 ? -realExponent : realExponent;
  if (absExponent > 999 && kdigits + fdigits <= 19) {
    if (integer == 0) *out = 0.0;
    else if (expNegative) *out = 0.0 * sign;
    else *out = INFINITY * sign;
    return i;
  }
  digits = kdigits + fdigits;
  if (digits <= 15 || (digits <= 16 && firstDigit <= 8)) {
    Py_ssize_t slop;
    if (absExponent <= 22) {
      *out = expNegative ? sign * (double)integer / powtens[absExponent]
                         : sign * (double)integer * powtens[absExponent];
      return i;
    }
    slop = 15 - kdigits - fdigits;
    if (absExponent <= 22 + slop && !expNegative) {
      *out = sign * (double)integer * powtens[slop] * powtens[absExponent - slop];
      return i;
    }
  }
  maxlen = (Py_ssize_t)sizeof t - 1 - 5;
  endPos = i;
  i = 0;
  if (i < endPos && s[i] == '.') i++;
  while (i < endPos && (__NTC_DIG(s[i]) || s[i] == '+' || s[i] == '-')) {
    if (s[i] == '0' && ti == hasSign + 1 && t[hasSign] == '0') {}
    else if (ti < maxlen) t[ti++] = s[i];
    else dropped++;
    i++;
    while (i < endPos && (s[i] == '.' || s[i] == '_')) i++;
  }
  realExponent += dropped;
  if (realExponent < -999) realExponent = -999;
  if (realExponent > 999) realExponent = 999;
  absExponent = realExponent < 0 ? -realExponent : realExponent;
  t[ti++] = 'E';
  t[ti] = realExponent < 0 ? '-' : '+';
  ti += 4;
  t[ti - 1] = (char)('0' + absExponent % 10); absExponent /= 10;
  t[ti - 2] = (char)('0' + absExponent % 10); absExponent /= 10;
  t[ti - 3] = (char)('0' + absExponent % 10);
  t[ti] = 0;
  *out = strtod(t, NULL);
  return endPos;
#undef __NTC_ID
#undef __NTC_DIG
}
/* C's `memmem` (strutils' `find`), which Windows has not. */
static void *__ntc_memmem(const void *h, size_t hn, const void *nd, size_t nn) {
  const char *p = (const char *)h, *q = (const char *)nd;
  size_t i;
  if (!nn) return (void *)p;
  for (i = 0; i + nn <= hn; i++)
    if (p[i] == q[0] && memcmp(p + i, q, nn) == 0) return (void *)(p + i);
  return NULL;
}
/* system's `s[a .. b]` of a string, as Nim's: its `b - a + 1` bytes
   from `a` (a ValueError of fewer than 0, an IndexError of one outside). */
static int __ntc_nstr_slice(__ntc_seq *out, __ntc_seq s, Py_ssize_t a, Py_ssize_t b) {
  Py_ssize_t L = b - a + 1;
  if (L < 0) return __ntc_seq_new(out, L, 1);
  if (L > 0 && (__ntc_ix(a, s.len) < 0 ||
                __ntc_ix(a + L - 1 < s.len ? a + L - 1 : s.len, s.len) < 0))
    return -1;
  return __ntc_nstr_of(out, __NTC_CSTR(s) + (L ? a : 0), L);
}
/* system's `s[a .. b] = r` of a string, as Nim's: `r`'s bytes over those,
   the rest moved where the lengths differ (a splice), each index checked
   as Nim's loops check it. */
static int __ntc_nstr_splice(__ntc_seq *s, Py_ssize_t a, Py_ssize_t b, __ntc_seq r) {
  Py_ssize_t L = b - a + 1, i, shift, n;
  __ntc_seq c = {0};
  char *p;
  int ret = -1;
  if (r.len && r.p == s->p) {   /* (`s[a .. b] = s`: a copy of it) */
    if (__ntc_nstr_of(&c, __NTC_CSTR(r), r.len) < 0) return -1;
    r = c;
  }
  if (L == r.len) {
    for (i = 0; i < L; i++) {
      if (__ntc_ix(i + a, s->len) < 0) goto done;
      __NTC_ITEMS(char, *s)[i + a] = __NTC_ITEMS(char, r)[i];
    }
    ret = 0;
    goto done;
  }
  shift = r.len - (L > 0 ? L : 0);
  n = s->len + shift;
  if (shift > 0) {
    if (__ntc_seq_setlen(s, n, 1) < 0) goto done;
    p = __NTC_ITEMS(char, *s);
    for (i = n - 1; i >= a + r.len; i--) {
      if (__ntc_ix(i, s->len) < 0 || __ntc_ix(i - shift, s->len) < 0) goto done;
      p[i] = p[i - shift];
    }
  } else {
    p = __NTC_CSTR(*s);
    for (i = a + r.len; i < n; i++) {
      if (__ntc_ix(i, s->len) < 0 || __ntc_ix(i - shift, s->len) < 0) goto done;
      p[i] = p[i - shift];
    }
    if (__ntc_seq_setlen(s, n, 1) < 0) goto done;
  }
  for (i = 0; i < r.len; i++) {
    if (__ntc_ix(a + i, s->len) < 0) goto done;
    __NTC_ITEMS(char, *s)[a + i] = __NTC_ITEMS(char, r)[i];
  }
  ret = 0;
done:
  __ntc_seq_free(&c);
  return ret;
}
/* strutils' `toUpperAscii` and `toLowerAscii` of a string: a copy, of
   only its ASCII letters changed. */
static int __ntc_nstr_ascii(__ntc_seq *out, __ntc_seq s, int upper) {
  Py_ssize_t i;
  char *p;
  if (__ntc_nstr_of(out, __NTC_CSTR(s), s.len) < 0) return -1;
  p = __NTC_CSTR(*out);
  for (i = 0; i < s.len; i++) {
    if (upper && p[i] >= 'a' && p[i] <= 'z') p[i] -= 32;
    else if (!upper && p[i] >= 'A' && p[i] <= 'Z') p[i] += 32;
  }
  return 0;
}
/* Nim's `cmp` of strings: by their bytes, unsigned, then their lengths. */
static int __ntc_nstr_cmp(__ntc_seq a, __ntc_seq b) {
  Py_ssize_t n = a.len < b.len ? a.len : b.len;
  int r = n ? memcmp(__NTC_ITEMS(char, a), __NTC_ITEMS(char, b), (size_t)n) : 0;
  if (r) return r < 0 ? -1 : 1;
  return a.len == b.len ? 0 : a.len < b.len ? -1 : 1;
}
static int __ntc_nstr_eq(__ntc_seq a, __ntc_seq b) {
  return a.len == b.len &&
    (!a.len || memcmp(__NTC_ITEMS(char, a), __NTC_ITEMS(char, b), (size_t)a.len) == 0);
}
static int __ntc_nstr_eqc(__ntc_seq a, const char *p, Py_ssize_t n) {
  return a.len == n && (!n || memcmp(__NTC_ITEMS(char, a), p, (size_t)n) == 0);
}
/* Nim's `hiXorLo(a, b)` of std/hashes: the high and the low 64 bits of
   `a * b`, xor'ed. */
static uint64_t __ntc_hixorlo(uint64_t a, uint64_t b) {
#if defined(__SIZEOF_INT128__)
  unsigned __int128 r = (unsigned __int128)a * b;
  return (uint64_t)(r >> 64) ^ (uint64_t)r;
#else
  uint64_t al = a & 0xFFFFFFFFu, ah = a >> 32, bl = b & 0xFFFFFFFFu, bh = b >> 32;
  uint64_t ll = al * bl, lh = al * bh, hl = ah * bl, hh = ah * bh;
  uint64_t mid = (ll >> 32) + (lh & 0xFFFFFFFFu) + (hl & 0xFFFFFFFFu);
  uint64_t lo = (ll & 0xFFFFFFFFu) | (mid << 32);
  uint64_t hi = hh + (lh >> 32) + (hl >> 32) + (mid >> 32);
  return hi ^ lo;
#endif
}
static Py_ssize_t __ntc_nstr_findc(__ntc_seq s, char c) {
  const char *p = s.len > 0 ? (const char *)memchr(__NTC_CSTR(s), c, (size_t)s.len) : NULL;
  return p ? (Py_ssize_t)(p - __NTC_CSTR(s)) : -1;
}
static int __ntc_nstr_hasc(__ntc_seq s, char c) {
  return s.len && memchr(__NTC_ITEMS(char, s), c, (size_t)s.len) != NULL;
}
/* `$x` of an integer, as Nim writes it. */
static int __ntc_nstr_ll(__ntc_seq *out, long long v) {
  char b[32];
  return __ntc_nstr_of(out, b, snprintf(b, sizeof b, "%lld", v));
}
static int __ntc_nstr_ull(__ntc_seq *out, unsigned long long v) {
  char b[32];
  return __ntc_nstr_of(out, b, snprintf(b, sizeof b, "%llu", v));
}
/* `addInt(s, v)`: `s` with `v`'s digits after it. */
static int __ntc_nstr_addll(__ntc_seq *s, long long v) {
  char b[32];
  return __ntc_nstr_adds(s, b, snprintf(b, sizeof b, "%lld", v));
}
static int __ntc_nstr_addull(__ntc_seq *s, unsigned long long v) {
  char b[32];
  return __ntc_nstr_adds(s, b, snprintf(b, sizeof b, "%llu", v));
}
/* A float's text, after the string's: what Python's `str` of it is, as
   `$x` gives here. */
static int __ntc_nstr_addf(__ntc_seq *s, double v) {
  char *b = PyOS_double_to_string(v, 'r', 0, Py_DTSF_ADD_DOT_0, NULL);
  int r;
  if (!b) return -1;
  r = __ntc_nstr_adds(s, b, (Py_ssize_t)strlen(b));
  PyMem_Free(b);
  return r;
}
/* A `float32`'s: the fewest digits that give it back, as Nim writes one. */
static int __ntc_nstr_addf32(__ntc_seq *s, float v) {
  int p, r;
  double d = (double)v;
  char *b;
  for (p = 1; p <= 9 && v == v && v - v == 0; p++) {
    /* (a finite one: the double that its fewest digits name) */
    double t;
    b = PyOS_double_to_string((double)v, 'e', p - 1, 0, NULL);
    if (!b) return -1;
    t = PyOS_string_to_double(b, NULL, NULL);
    PyMem_Free(b);
    if ((float)t == v) { d = t; break; }
  }
  b = PyOS_double_to_string(d, 'r', 0, Py_DTSF_ADD_DOT_0, NULL);
  if (!b) return -1;
  r = __ntc_nstr_adds(s, b, (Py_ssize_t)strlen(b));
  PyMem_Free(b);
  return r;
}


/* ---- boxes: C data that Python's memory management owns --------------- */

typedef struct {
  void *data;
  int (*traverse)(void *, visitproc, void *);
  void (*clear)(void *);     /* drops what the data refers to */
} __ntc_box;

#define __NTC_BOX(o) ((__ntc_box *)((char *)(o) + __ntc_obj_off))

__NTC_SHARED int __ntc_box_traverse(PyObject *o, visitproc visit, void *arg) {
  __ntc_box *b = __NTC_BOX(o);
  Py_VISIT(Py_TYPE(o));
  return b->data && b->traverse ? b->traverse(b->data, visit, arg) : 0;
}
__NTC_SHARED int __ntc_box_clear(PyObject *o) {
  __ntc_box *b = __NTC_BOX(o);
  if (b->data && b->clear) b->clear(b->data);
  return 0;
}
__NTC_SHARED void __ntc_box_dealloc(PyObject *o) {
  PyTypeObject *tp = Py_TYPE(o);
  __ntc_box *b = __NTC_BOX(o);
  PyObject_GC_UnTrack(o);
  if (b->data) { if (b->clear) b->clear(b->data); PyMem_Free(b->data); b->data = NULL; }
  ((freefunc)PyType_GetSlot(tp, Py_tp_free))(o);
  Py_DECREF(tp);
}
static PyType_Slot __ntc_box_slots[] = {
  {Py_tp_traverse, __ntc_box_traverse}, {Py_tp_clear, __ntc_box_clear},
  {Py_tp_dealloc, __ntc_box_dealloc}, {0, 0}};
static PyType_Spec __ntc_box_spec = {"nimext.closure", -(int)sizeof(__ntc_box), 0,
  Py_TPFLAGS_DEFAULT | Py_TPFLAGS_HAVE_GC | Py_TPFLAGS_DISALLOW_INSTANTIATION, __ntc_box_slots};

/* A box of `size` zeroed bytes. */
static PyObject *__ntc_box_new(size_t size, int (*traverse)(void *, visitproc, void *),
                               void (*clear)(void *)) {
  PyObject *o;
  void *data = PyMem_Calloc(1, size ? size : 1);
  __ntc_box *b;
  if (!data) return PyErr_NoMemory();
  o = ((allocfunc)PyType_GetSlot((PyTypeObject *)__ntc_BoxType, Py_tp_alloc))((PyTypeObject *)__ntc_BoxType, 0);
  if (!o) { PyMem_Free(data); return NULL; }
  b = __NTC_BOX(o);
  b->data = data; b->traverse = traverse; b->clear = clear;
  return o;
}

/* Nim's `ref` of a tuple or an object that is no class (`TableRef`): a
   box of it, after what frees and visits what it holds. */
typedef union { const __ntc_elem *ops; long long __align_ll; double __align_d; void *__align_p[2]; } __ntc_refhead;
#define __NTC_REF(T, o) ((T *)((char *)__NTC_BOX(o)->data + sizeof(__ntc_refhead)))
static int __ntc_ref_tr(void *d, visitproc visit, void *arg) {
  const __ntc_elem *ops = ((__ntc_refhead *)d)->ops;
  return ops->visit ? ops->visit((char *)d + sizeof(__ntc_refhead), visit, arg) : 0;
}
static void __ntc_ref_cl(void *d) {
  const __ntc_elem *ops = ((__ntc_refhead *)d)->ops;
  if (ops->drop) ops->drop((char *)d + sizeof(__ntc_refhead));
}
static PyObject *__ntc_ref_new(const __ntc_elem *ops) {
  PyObject *o = __ntc_box_new(sizeof(__ntc_refhead) + ops->size, __ntc_ref_tr, __ntc_ref_cl);
  if (o) ((__ntc_refhead *)__NTC_BOX(o)->data)->ops = ops;
  return o;
}

/* A Nim closure (nimext's): its C function, which takes `env` last, and the
   environment of the variables it shares with the proc that made it. */
typedef struct { void *fn; PyObject *env; } __ntc_nclo;
#define __NTC_NCLO(o) ((__ntc_nclo *)__NTC_BOX(o)->data)
static int __ntc_nclo_tr(void *d, visitproc visit, void *arg) {
  Py_VISIT(((__ntc_nclo *)d)->env);
  return 0;
}
static void __ntc_nclo_cl(void *d) { Py_CLEAR(((__ntc_nclo *)d)->env); }
static PyObject *__ntc_nclo_new(void *fn, PyObject *env) {
  PyObject *o = __ntc_box_new(sizeof(__ntc_nclo), __ntc_nclo_tr, __ntc_nclo_cl);
  if (o) { __NTC_NCLO(o)->fn = fn; __NTC_NCLO(o)->env = Py_XNewRef(env); }
  return o;
}
/* Nim's `addExitProc(p)`: `p` called as the process ends, by Python's
   `atexit` (the last added first, as Nim's are), while Python still runs.
   Of a closure, its box; of a C function (`{.noconv.}`), its address. */
static PyObject *__ntc_exitproc_call(PyObject *self, PyObject *unused) {
  __ntc_nclo *f = __NTC_NCLO(self);
  (void)unused;
  if (((int (*)(PyObject *))f->fn)(f->env) < 0) return NULL;
  Py_RETURN_NONE;
}
static PyObject *__ntc_exitfn_call(PyObject *self, PyObject *unused) {
  void *fn = PyCapsule_GetPointer(self, NULL);
  (void)unused;
  if (!fn) return NULL;
  ((void (*)(void))fn)();
  if (PyErr_Occurred()) return NULL;
  Py_RETURN_NONE;
}
static PyMethodDef __ntc_exitproc_def = {"exitproc", __ntc_exitproc_call, METH_NOARGS, NULL};
static PyMethodDef __ntc_exitfn_def = {"exitproc", __ntc_exitfn_call, METH_NOARGS, NULL};
static int __ntc_at_exit(PyObject *f) {   /* (`f` is taken over) */
  PyObject *m, *r;
  if (!f) return -1;
  m = PyImport_ImportModule("atexit");
  r = m ? PyObject_CallMethod(m, "register", "O", f) : NULL;
  Py_XDECREF(m);
  Py_DECREF(f);
  if (!r) return -1;
  Py_DECREF(r);
  return 0;
}
static int __ntc_add_exitproc(PyObject *clo) {
  return __ntc_at_exit(PyCFunction_New(&__ntc_exitproc_def, clo));
}
static int __ntc_add_exitfn(void *fn) {
  PyObject *cap = PyCapsule_New(fn, NULL, NULL), *f;
  if (!cap) return -1;
  f = PyCFunction_New(&__ntc_exitfn_def, cap);
  Py_DECREF(cap);
  return __ntc_at_exit(f);
}

/* ---- std/algorithm's procs of a comparison (see pyalgorithm.nim) ------- */

/* a `cmp(x, y)`: a C function of two objects (fn), or else an object, a
   closure of nimext's or a Python callable (o); an int, -1 with an
   exception if it raised */
typedef struct { Py_ssize_t (*fn)(PyObject *, PyObject *); PyObject *o; } __ntc_cmpf;
static Py_ssize_t __ntc_cmpf_call(const __ntc_cmpf *c, PyObject *x, PyObject *y) {
  PyObject *args[2], *r;
  Py_ssize_t v;
  if (c->fn) return c->fn(x, y);
  if (Py_IS_TYPE(c->o, (PyTypeObject *)__ntc_BoxType))
    return ((Py_ssize_t (*)(PyObject *, PyObject *, PyObject *))__NTC_NCLO(c->o)->fn)(
      x, y, __NTC_NCLO(c->o)->env);
  args[0] = x; args[1] = y;
  r = PyObject_Vectorcall(c->o, args, 2, NULL);
  if (!r) return -1;
  v = PyLong_AsSsize_t(r);
  Py_DECREF(r);
  return v;
}

/* (a comparison as a Python function, for Python's sort to call: in a box
   of its own) */
static int __ntc_cmpf_tr(void *d, visitproc visit, void *arg) {
  Py_VISIT(((__ntc_cmpf *)d)->o);
  return 0;
}
static void __ntc_cmpf_cl(void *d) { Py_CLEAR(((__ntc_cmpf *)d)->o); }
static PyObject *__ntc_cmpf_tramp(PyObject *self, PyObject *const *args, Py_ssize_t n) {
  Py_ssize_t v;
  if (n != 2) {
    PyErr_SetString(PyExc_TypeError, "a comparison takes 2 arguments");
    return NULL;
  }
  v = __ntc_cmpf_call((__ntc_cmpf *)__NTC_BOX(self)->data, args[0], args[1]);
  if (v == -1 && PyErr_Occurred()) return NULL;
  return PyLong_FromSsize_t(v);
}
static PyMethodDef __ntc_cmpf_def = {"cmp", (PyCFunction)(void (*)(void))__ntc_cmpf_tramp,
  METH_FASTCALL, NULL};

/* list.sort(key=functools.cmp_to_key(cmp), reverse=...) */
static int __ntc_sort_cmp(PyObject *l, void *fn, PyObject *o, int ascending) {
  PyObject *f, *mod, *tokey, *key, *meth, *kw, *r;
  if (!fn && !Py_IS_TYPE(o, (PyTypeObject *)__ntc_BoxType)) f = Py_NewRef(o);
  else {
    PyObject *box = __ntc_box_new(sizeof(__ntc_cmpf), __ntc_cmpf_tr, __ntc_cmpf_cl);
    if (!box) return -1;
    ((__ntc_cmpf *)__NTC_BOX(box)->data)->fn = (Py_ssize_t (*)(PyObject *, PyObject *))fn;
    ((__ntc_cmpf *)__NTC_BOX(box)->data)->o = Py_XNewRef(o);
    f = PyCFunction_New(&__ntc_cmpf_def, box);
    Py_DECREF(box);
    if (!f) return -1;
  }
  mod = PyImport_ImportModule("functools");
  tokey = mod ? PyObject_GetAttrString(mod, "cmp_to_key") : NULL;
  Py_XDECREF(mod);
  key = tokey ? PyObject_CallFunctionObjArgs(tokey, f, NULL) : NULL;
  Py_XDECREF(tokey);
  Py_DECREF(f);
  if (!key) return -1;
  meth = PyObject_GetAttrString(l, "sort");
  kw = meth ? PyDict_New() : NULL;
  r = NULL;
  if (kw && PyDict_SetItemString(kw, "key", key) == 0 &&
      PyDict_SetItemString(kw, "reverse", ascending ? Py_False : Py_True) == 0)
    r = PyObject_Call(meth, __ntc_empty_tuple, kw);
  Py_XDECREF(meth); Py_XDECREF(kw); Py_DECREF(key);
  if (!r) return -1;
  Py_DECREF(r);
  return 0;
}

static PyObject *__ntc_sorted_cmp(PyObject *a, void *fn, PyObject *o, int ascending) {
  PyObject *l = PySequence_List(a);
  if (l && __ntc_sort_cmp(l, fn, o, ascending) < 0) Py_CLEAR(l);
  return l;
}

/* cmp of each item and the next not above 0 (below, of Descending): 1, 0,
   or -1 */
static int __ntc_is_sorted_cmp(PyObject *a, void *fn, PyObject *o, int ascending) {
  __ntc_cmpf c;
  Py_ssize_t n = PySequence_Size(a), i, v;
  PyObject *x, *y;
  int r = 1;
  c.fn = (Py_ssize_t (*)(PyObject *, PyObject *))fn; c.o = o;
  if (n < 0) return -1;
  if (n < 2) return 1;
  if (!(x = PySequence_GetItem(a, 0))) return -1;
  for (i = 1; i < n && r == 1; i++) {
    if (!(y = PySequence_GetItem(a, i))) { r = -1; break; }
    v = __ntc_cmpf_call(&c, x, y);
    if (v == -1 && PyErr_Occurred()) r = -1;
    else if (ascending ? v > 0 : v < 0) r = 0;
    Py_DECREF(x);
    x = y;
  }
  Py_DECREF(x);
  return r;
}

/* the first index whose item's cmp with key is not below 0 (above 0,
   upper); -1 if it raised */
static Py_ssize_t __ntc_bound_cmp(PyObject *a, PyObject *key, void *fn, PyObject *o, int upper) {
  __ntc_cmpf c;
  Py_ssize_t lo = 0, hi = PySequence_Size(a);
  c.fn = (Py_ssize_t (*)(PyObject *, PyObject *))fn; c.o = o;
  if (hi < 0) return -1;
  while (lo < hi) {
    Py_ssize_t mid = lo + (hi - lo) / 2, v;
    PyObject *x = PySequence_GetItem(a, mid);
    if (!x) return -1;
    v = __ntc_cmpf_call(&c, x, key);
    Py_DECREF(x);
    if (v == -1 && PyErr_Occurred()) return -1;
    if (upper ? v <= 0 : v < 0) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

/* the first index whose item's cmp with key is 0, or -1 (with no
   exception) */
static Py_ssize_t __ntc_bsearch_cmp(PyObject *a, PyObject *key, void *fn, PyObject *o) {
  __ntc_cmpf c;
  Py_ssize_t i = __ntc_bound_cmp(a, key, fn, o, 0), n, v;
  PyObject *x;
  c.fn = (Py_ssize_t (*)(PyObject *, PyObject *))fn; c.o = o;
  if (i < 0) return -1;
  n = PySequence_Size(a);
  if (n < 0 || i >= n) return -1;
  if (!(x = PySequence_GetItem(a, i))) return -1;
  v = __ntc_cmpf_call(&c, x, key);
  Py_DECREF(x);
  return v == 0 ? i : -1;
}

/* ---- functions that bind as methods ---------------------------------- */

typedef struct {
  vectorcallfunc vc;
  __ntc_fastfn fn;
  PyObject *name, *qualname, *doc, *module, *dict, *closure, *weakrefs;
} __ntc_func;

#define __NTC_FUNC(o) ((__ntc_func *)((char *)(o) + __ntc_obj_off))

__NTC_SHARED PyObject *__ntc_func_vc(PyObject *f, PyObject *const *args, size_t nargsf, PyObject *kwnames) {
  return __NTC_FUNC(f)->fn(f, args, PyVectorcall_NARGS(nargsf), kwnames);
}
__NTC_SHARED int __ntc_func_traverse(PyObject *o, visitproc visit, void *arg) {
  __ntc_func *f = __NTC_FUNC(o);
  Py_VISIT(Py_TYPE(o));
  Py_VISIT(f->name); Py_VISIT(f->qualname); Py_VISIT(f->doc); Py_VISIT(f->module);
  Py_VISIT(f->dict); Py_VISIT(f->closure);
  return 0;
}
__NTC_SHARED int __ntc_func_clear(PyObject *o) {
  __ntc_func *f = __NTC_FUNC(o);
  Py_CLEAR(f->name); Py_CLEAR(f->qualname); Py_CLEAR(f->doc); Py_CLEAR(f->module);
  Py_CLEAR(f->dict); Py_CLEAR(f->closure);
  return 0;
}
__NTC_SHARED void __ntc_func_dealloc(PyObject *o) {
  PyTypeObject *tp = Py_TYPE(o);
  PyObject_GC_UnTrack(o);
  if (__NTC_FUNC(o)->weakrefs) PyObject_ClearWeakRefs(o);
  __ntc_func_clear(o);
  ((freefunc)PyType_GetSlot(tp, Py_tp_free))(o);
  Py_DECREF(tp);
}
__NTC_SHARED PyObject *__ntc_func_get(PyObject *f, PyObject *obj, PyObject *type) {
  if (!obj || obj == Py_None) return Py_NewRef(f);
  return PyObject_CallFunctionObjArgs(__ntc_MethodType, f, obj, NULL);
}
__NTC_SHARED PyObject *__ntc_func_repr(PyObject *o) {
  return PyUnicode_FromFormat("<function %U at %p>", __NTC_FUNC(o)->qualname, (void *)o);
}
#if !__NTC_HAVE_314
/* 3.12's and 3.13's PyType_FromSpec resolve a relative `__dictoffset__`
   wrong for the default tp_getattro: with no instance dict yet, it raises
   a SystemError instead of continuing to the usual AttributeError (fixed
   by 3.14). No dictoffset member here, then: the dict is managed by hand. */
static PyObject *__ntc_func_getattro(PyObject *o, PyObject *name) {
  PyObject *v = PyObject_GenericGetAttr(o, name);
  PyObject *dict;
  if (v || !PyErr_ExceptionMatches(PyExc_AttributeError)) return v;
  dict = __NTC_FUNC(o)->dict;
  if (dict) {
    PyObject *r = PyDict_GetItemWithError(dict, name);
    if (r) { PyErr_Clear(); return Py_NewRef(r); }
    if (PyErr_Occurred()) return NULL;
  }
  return NULL;   /* (the AttributeError above is still the one set) */
}
static int __ntc_func_setattro(PyObject *o, PyObject *name, PyObject *value) {
  __ntc_func *f = __NTC_FUNC(o);
  if (!f->dict && !(f->dict = PyDict_New())) return -1;
  if (value) return PyDict_SetItem(f->dict, name, value);
  if (PyDict_DelItem(f->dict, name) < 0) {
    if (!PyErr_ExceptionMatches(PyExc_KeyError)) return -1;
    PyErr_Clear();
    PyErr_Format(PyExc_AttributeError, "%U", name);
    return -1;
  }
  return 0;
}
#endif
static PyMemberDef __ntc_func_members[] = {
  {"__name__", Py_T_OBJECT_EX, offsetof(__ntc_func, name), Py_RELATIVE_OFFSET, 0},
  {"__qualname__", Py_T_OBJECT_EX, offsetof(__ntc_func, qualname), Py_RELATIVE_OFFSET, 0},
  {"__doc__", Py_T_OBJECT_EX, offsetof(__ntc_func, doc), Py_RELATIVE_OFFSET, 0},
  {"__module__", Py_T_OBJECT_EX, offsetof(__ntc_func, module), Py_RELATIVE_OFFSET, 0},
#if __NTC_HAVE_314
  {"__dictoffset__", Py_T_PYSSIZET, offsetof(__ntc_func, dict), Py_READONLY | Py_RELATIVE_OFFSET, 0},
#endif
  {"__weaklistoffset__", Py_T_PYSSIZET, offsetof(__ntc_func, weakrefs), Py_READONLY | Py_RELATIVE_OFFSET, 0},
  /* (a relative one is 3.13's, gh-118600: before it, made absolute by
     hand, as `__weaklistoffset__` is; see __ntc_fix_relative_member) */
  {"__vectorcalloffset__", Py_T_PYSSIZET, offsetof(__ntc_func, vc), Py_READONLY | Py_RELATIVE_OFFSET, 0},
  {0}};
static PyType_Slot __ntc_func_slots[] = {
  {Py_tp_traverse, __ntc_func_traverse}, {Py_tp_clear, __ntc_func_clear},
  {Py_tp_dealloc, __ntc_func_dealloc}, {Py_tp_descr_get, __ntc_func_get},
  {Py_tp_call, PyVectorcall_Call},
#if !__NTC_HAVE_314
  {Py_tp_getattro, __ntc_func_getattro}, {Py_tp_setattro, __ntc_func_setattro},
#endif
  {Py_tp_repr, __ntc_func_repr},
  {Py_tp_members, __ntc_func_members}, {0, 0}};
static PyType_Spec __ntc_func_spec = {"nimext.function", -(int)sizeof(__ntc_func), 0,
  Py_TPFLAGS_DEFAULT | Py_TPFLAGS_HAVE_GC | Py_TPFLAGS_HAVE_VECTORCALL
  | Py_TPFLAGS_DISALLOW_INSTANTIATION | Py_TPFLAGS_METHOD_DESCRIPTOR, __ntc_func_slots};

/* closure may be NULL; the others are borrowed */
static PyObject *__ntc_func_new(__ntc_fastfn fn, PyObject *name, PyObject *qualname,
                                PyObject *doc, PyObject *closure) {
  PyObject *o = ((allocfunc)PyType_GetSlot((PyTypeObject *)__ntc_FuncType, Py_tp_alloc))((PyTypeObject *)__ntc_FuncType, 0);
  __ntc_func *f;
  if (!o) return NULL;
  f = __NTC_FUNC(o);
  f->vc = __ntc_func_vc; f->fn = fn;
  f->name = Py_NewRef(name); f->qualname = Py_NewRef(qualname);
  f->doc = Py_NewRef(doc ? doc : Py_None);
  f->module = Py_NewRef(__ntc_modname);
  f->closure = Py_XNewRef(closure);
  return o;
}

/* A module's functions, made as its exec starts: each a function of the
   wrapper `fn`, by the names of its constants (a table ended by a NULL fn). */
typedef struct { __ntc_fastfn fn; PyObject **name, **qualname, **doc; } __ntc_fdef;
static int __ntc_defs(const __ntc_fdef *x) {
  for (; x->fn; x++) {
    PyObject *f = __ntc_func_new(x->fn, *x->name, *x->qualname, x->doc ? *x->doc : NULL, NULL);
    if (!f || PyDict_SetItem(__ntc_d, *x->name, f) < 0) { Py_XDECREF(f); return -1; }
    Py_DECREF(f);
  }
  return 0;
}
#define __NTC_CLOSURE(f) (__NTC_BOX(__NTC_FUNC(f)->closure)->data)

/* Gives an extension type the static method f (a reference it takes):
   `staticmethod(f)`, of a function that knows its module, as Cython's
   does. (One of the method table's has a `__module__` of None.) */
static int __ntc_add_static(PyObject *type, PyObject *f) {
  PyObject *sm = NULL, *cls;
  int r = -1;
  if (!f) return -1;
  cls = PyObject_GetAttrString(__ntc_builtins, "staticmethod");
  if (cls) sm = __ntc_call1(cls, f);
  if (sm) r = PyObject_SetAttr(type, __NTC_FUNC(f)->name, sm);
  Py_XDECREF(sm); Py_XDECREF(cls); Py_DECREF(f);
  return r;
}

/* The module's `__test__`, as Cython's autotestdict makes it: n keys and
   values, in turn. */
static int __ntc_set_tests(PyObject *const *kv, Py_ssize_t n) {
  PyObject *t = PyDict_New();
  Py_ssize_t i;
  int r = 0;
  if (!t) return -1;
  for (i = 0; i + 1 < n && r == 0; i += 2) r = PyDict_SetItem(t, kv[i], kv[i + 1]);
  if (r == 0) r = PyDict_SetItemString(__ntc_d, "__test__", t);
  Py_DECREF(t);
  return r;
}

/* ---- generators ------------------------------------------------------ */

/* resume(frame, sent): the next value, or NULL: it raised, or has ended
   (with StopIteration set if it returned a value). sent is NULL when an
   exception was thrown in, which is then set. */
typedef PyObject *(*__ntc_resume)(void *frame, PyObject *sent);
typedef struct {
  __ntc_resume resume;
  void *frame;
  int (*traverse)(void *, visitproc, void *);
  void (*clear)(void *);
  PyObject *name, *qualname, *weakrefs;
  char running, started, finished;
} __ntc_gen;

#define __NTC_GEN(o) ((__ntc_gen *)((char *)(o) + __ntc_obj_off))

__NTC_SHARED void __ntc_gen_finish(__ntc_gen *g) {
  g->finished = 1;
  if (g->frame) {
    void *f = g->frame;
    g->frame = NULL;
    if (g->clear) g->clear(f);
    PyMem_Free(f);
  }
}
__NTC_SHARED PyObject *__ntc_gen_step(PyObject *o, PyObject *sent) {
  __ntc_gen *g = __NTC_GEN(o);
  PyObject *r;
  if (g->running) {
    PyErr_SetString(PyExc_ValueError, "generator already executing");
    return NULL;
  }
  if (g->finished) return NULL;
  if (!g->started && sent && sent != Py_None) {
    PyErr_SetString(PyExc_TypeError, "can't send non-None value to a just-started generator");
    return NULL;
  }
  g->running = 1; g->started = 1;
  r = g->resume(g->frame, sent);
  g->running = 0;
  if (!r) {
    __ntc_gen_finish(g);
    /* PEP 479 */
    if (PyErr_ExceptionMatches(PyExc_StopIteration) && sent) {
      /* (its own `return value` is told apart by the frame's state) */
    }
  }
  return r;
}
__NTC_SHARED PyObject *__ntc_gen_next(PyObject *o) {
  PyObject *r = __ntc_gen_step(o, Py_None);
  if (!r && PyErr_ExceptionMatches(PyExc_StopIteration)) {
    /* tp_iternext may end without it, but its value must not be lost */
  }
  return r;
}
__NTC_SHARED PyObject *__ntc_gen_send(PyObject *o, PyObject *v) {
  PyObject *r = __ntc_gen_step(o, v);
  if (!r && !PyErr_Occurred()) PyErr_SetNone(PyExc_StopIteration);
  return r;
}
__NTC_SHARED PyObject *__ntc_gen_throw(PyObject *o, PyObject *const *args, Py_ssize_t nargs) {
  __ntc_gen *g = __NTC_GEN(o);
  PyObject *r;
  if (nargs < 1 || nargs > 3) {
    PyErr_SetString(PyExc_TypeError, "throw expected 1 to 3 arguments");
    return NULL;
  }
  if (g->running) {
    PyErr_SetString(PyExc_ValueError, "generator already executing");
    return NULL;
  }
  if (nargs >= 2 && args[1] != Py_None && PyType_Check(args[0])) {
    PyObject *inst = PyObject_TypeCheck(args[1], (PyTypeObject *)args[0]) ? Py_NewRef(args[1])
      : __ntc_call1(args[0], args[1]);
    if (!inst) return NULL;
    __ntc_raise(inst, NULL);
    Py_DECREF(inst);
  } else __ntc_raise(args[0], NULL);
  if (g->finished || !g->started) {
    __ntc_gen_finish(g);
    return NULL;
  }
  g->running = 1;
  r = g->resume(g->frame, NULL);
  g->running = 0;
  if (!r) {
    __ntc_gen_finish(g);
    if (!PyErr_Occurred()) PyErr_SetNone(PyExc_StopIteration);
  }
  return r;
}
__NTC_SHARED PyObject *__ntc_gen_close(PyObject *o, PyObject *unused) {
  __ntc_gen *g = __NTC_GEN(o);
  PyObject *r;
  if (g->running) {
    PyErr_SetString(PyExc_ValueError, "generator already executing");
    return NULL;
  }
  if (g->finished || !g->started) {
    __ntc_gen_finish(g);
    Py_RETURN_NONE;
  }
  PyErr_SetNone(PyExc_GeneratorExit);
  g->running = 1;
  r = g->resume(g->frame, NULL);
  g->running = 0;
  if (r) {
    Py_DECREF(r);
    PyErr_SetString(PyExc_RuntimeError, "generator ignored GeneratorExit");
    return NULL;
  }
  __ntc_gen_finish(g);
  if (PyErr_Occurred()) {
    if (PyErr_ExceptionMatches(PyExc_GeneratorExit) || PyErr_ExceptionMatches(PyExc_StopIteration))
      PyErr_Clear();
    else return NULL;
  }
  Py_RETURN_NONE;
}
__NTC_SHARED void __ntc_gen_finalize(PyObject *o) {
  __ntc_gen *g = __NTC_GEN(o);
  PyObject *exc, *r;
  if (g->finished || !g->started || g->running) return;
  exc = PyErr_GetRaisedException();
  r = __ntc_gen_close(o, NULL);
  if (!r) PyErr_WriteUnraisable(o);
  Py_XDECREF(r);
  PyErr_SetRaisedException(exc);
}
__NTC_SHARED int __ntc_gen_traverse(PyObject *o, visitproc visit, void *arg) {
  __ntc_gen *g = __NTC_GEN(o);
  Py_VISIT(Py_TYPE(o));
  Py_VISIT(g->name); Py_VISIT(g->qualname);
  return g->frame && g->traverse && !g->running ? g->traverse(g->frame, visit, arg) : 0;
}
__NTC_SHARED int __ntc_gen_clear(PyObject *o) {
  __ntc_gen *g = __NTC_GEN(o);
  if (!g->running) __ntc_gen_finish(g);
  return 0;
}
__NTC_SHARED void __ntc_gen_dealloc(PyObject *o) {
  PyTypeObject *tp = Py_TYPE(o);
  __ntc_gen *g = __NTC_GEN(o);
  if (PyObject_CallFinalizerFromDealloc(o) < 0) return;
  PyObject_GC_UnTrack(o);
  if (g->weakrefs) PyObject_ClearWeakRefs(o);
  __ntc_gen_finish(g);
  Py_CLEAR(g->name); Py_CLEAR(g->qualname);
  ((freefunc)PyType_GetSlot(tp, Py_tp_free))(o);
  Py_DECREF(tp);
}
__NTC_SHARED PyObject *__ntc_gen_repr(PyObject *o) {
  return PyUnicode_FromFormat("<generator object %U at %p>", __NTC_GEN(o)->qualname, (void *)o);
}
static PyMethodDef __ntc_gen_methods[] = {
  {"send", (PyCFunction)__ntc_gen_send, METH_O, 0},
  {"throw", (PyCFunction)(void (*)(void))__ntc_gen_throw, METH_FASTCALL, 0},
  {"close", (PyCFunction)__ntc_gen_close, METH_NOARGS, 0}, {0}};
static PyMemberDef __ntc_gen_members[] = {
  {"__name__", Py_T_OBJECT_EX, offsetof(__ntc_gen, name), Py_RELATIVE_OFFSET, 0},
  {"__qualname__", Py_T_OBJECT_EX, offsetof(__ntc_gen, qualname), Py_RELATIVE_OFFSET, 0},
  {"__weaklistoffset__", Py_T_PYSSIZET, offsetof(__ntc_gen, weakrefs), Py_READONLY | Py_RELATIVE_OFFSET, 0},
  {0}};
static PyType_Slot __ntc_gen_slots[] = {
  {Py_tp_traverse, __ntc_gen_traverse}, {Py_tp_clear, __ntc_gen_clear},
  {Py_tp_dealloc, __ntc_gen_dealloc}, {Py_tp_finalize, __ntc_gen_finalize},
  {Py_tp_iter, PyObject_SelfIter}, {Py_tp_iternext, __ntc_gen_next},
  {Py_tp_repr, __ntc_gen_repr}, {Py_tp_methods, __ntc_gen_methods},
  {Py_tp_members, __ntc_gen_members}, {0, 0}};
static PyType_Spec __ntc_gen_spec = {"nimext.generator", -(int)sizeof(__ntc_gen), 0,
  Py_TPFLAGS_DEFAULT | Py_TPFLAGS_HAVE_GC | Py_TPFLAGS_DISALLOW_INSTANTIATION, __ntc_gen_slots};

/* Takes over `frame` (PyMem memory), also when it fails. */
static PyObject *__ntc_gen_new(__ntc_resume resume, void *frame,
    int (*traverse)(void *, visitproc, void *), void (*clear)(void *),
    PyObject *name, PyObject *qualname) {
  PyObject *o = ((allocfunc)PyType_GetSlot((PyTypeObject *)__ntc_GenType, Py_tp_alloc))((PyTypeObject *)__ntc_GenType, 0);
  __ntc_gen *g;
  if (!o) { if (clear) clear(frame); PyMem_Free(frame); return NULL; }
  g = __NTC_GEN(o);
  g->resume = resume; g->frame = frame; g->traverse = traverse; g->clear = clear;
  g->name = Py_NewRef(name); g->qualname = Py_NewRef(qualname);
  return o;
}

/* `return value` in a generator. */
static void __ntc_stop(PyObject *value) {
  PyObject *e;
  if (value == Py_None) { PyErr_SetNone(PyExc_StopIteration); return; }
  e = __ntc_call1(PyExc_StopIteration, value);
  if (e) { PyErr_SetObject(PyExc_StopIteration, e); Py_DECREF(e); }
}
/* PEP 479: a StopIteration that escapes a generator's code is an error. */
__NTC_SHARED void __ntc_gen_error(void) {
  if (PyErr_ExceptionMatches(PyExc_StopIteration)) {
    PyObject *cause = PyErr_GetRaisedException(), *e;
    PyErr_SetString(PyExc_RuntimeError, "generator raised StopIteration");
    e = PyErr_GetRaisedException();
    PyException_SetCause(e, Py_NewRef(cause));
    PyException_SetContext(e, cause);
    PyErr_SetRaisedException(e);
  }
}
static PyObject *__ntc_class_annotations(PyObject *ns) {
  PyObject *key = PyUnicode_InternFromString("__annotations__"), *d;
  if (!key) return NULL;
  d = PyObject_GetItem(ns, key);
  if (!d && PyErr_ExceptionMatches(PyExc_KeyError)) {
    PyErr_Clear();
    d = PyDict_New();
    if (d && PyObject_SetItem(ns, key, d) < 0) Py_CLEAR(d);
  }
  Py_DECREF(key);
  return d;
}

/* ---- classes --------------------------------------------------------- */

/* The start of a `class` statement of the module `modname`: its
   metaclass, its namespace, and the bases as they are after
   __mro_entries__. kwds may be NULL. */
__NTC_SHARED int __ntc_class_prepare(PyObject *modname, PyObject *name, PyObject *qualname,
    PyObject *bases, PyObject *kwds,
    PyObject **meta, PyObject **ns, PyObject **resolved, PyObject **kwds_out) {
  PyObject *types = PyImport_ImportModule("types"), *r = NULL;
  *meta = *ns = *resolved = *kwds_out = NULL;
  if (!types) return -1;
  *resolved = PyObject_CallMethod(types, "resolve_bases", "(O)", bases);
  if (!*resolved) goto fail;
  if (!PyTuple_Check(*resolved)) {
    PyObject *t = PySequence_Tuple(*resolved);
    Py_DECREF(*resolved);
    *resolved = t;
    if (!t) goto fail;
  }
  r = PyObject_CallMethod(types, "prepare_class", "(OOO)", name, *resolved, kwds ? kwds : Py_None);
  if (!r) goto fail;
  *meta = Py_NewRef(PyTuple_GetItem(r, 0));
  *ns = Py_NewRef(PyTuple_GetItem(r, 1));
  *kwds_out = Py_NewRef(PyTuple_GetItem(r, 2));
  Py_DECREF(r);
  Py_DECREF(types);
  if (PyMapping_SetItemString(*ns, "__module__", modname) < 0) return -1;
  if (PyMapping_SetItemString(*ns, "__qualname__", qualname) < 0) return -1;
  if (*resolved != bases && PyObject_RichCompareBool(*resolved, bases, Py_NE) == 1)
    if (PyMapping_SetItemString(*ns, "__orig_bases__", bases) < 0) return -1;
  return 0;
fail:
  Py_XDECREF(types);
  return -1;
}

__NTC_SHARED PyObject *__ntc_class_finish(PyObject *name, PyObject *meta, PyObject *ns,
                                    PyObject *resolved, PyObject *kwds) {
  PyObject *args = PyTuple_Pack(3, name, resolved, ns), *cls;
  if (!args) return NULL;
  cls = PyObject_Call(meta, args, kwds);
  Py_DECREF(args);
  return cls;
}

/* A class of no body of its own (but its docstring, if any, `doc`), of
   the `bases` it takes: made, as `class` makes it, and the module's. */
static PyObject *__ntc_class_new(PyObject *name, PyObject *qualname, PyObject *bases, PyObject *doc) {
  PyObject *meta, *ns, *res, *kw, *cls = NULL;
  if (!bases) return NULL;
  if (__ntc_class_prepare(__ntc_modname, name, qualname, bases, NULL, &meta, &ns, &res, &kw) == 0 &&
      (!doc || PyMapping_SetItemString(ns, "__doc__", doc) == 0))
    cls = __ntc_class_finish(name, meta, ns, res, kw);
  Py_DECREF(bases); Py_XDECREF(meta); Py_XDECREF(ns); Py_XDECREF(res); Py_XDECREF(kw);
  if (cls && PyDict_SetItem(__ntc_d, name, cls) < 0) Py_CLEAR(cls);
  return cls;
}

/* a name in a class body: the namespace, then the module, then builtins */
static PyObject *__ntc_class_name(PyObject *ns, PyObject *name) {
  PyObject *v = PyObject_GetItem(ns, name);
  if (v) return v;
  if (!PyErr_ExceptionMatches(PyExc_KeyError)) return NULL;
  PyErr_Clear();
  return __ntc_global(name);
}

/* `super()` in a method of `cls`, called on `self` */
static PyObject *__ntc_super(PyObject *cls, PyObject *self) {
  return PyObject_CallFunctionObjArgs((PyObject *)&PySuper_Type, cls, self, NULL);
}

/* ---- extension types ------------------------------------------------- */

/* A class's tp_new: its slot, or, of a `{.noPythonNew.}` class (whose
   slot Python leaves empty), the one its module exports as `new C` */
__NTC_SHARED newfunc __ntc_tp_new(PyTypeObject *t) {
  newfunc f = (newfunc)PyType_GetSlot(t, Py_tp_new);
  PyObject *m, *name;
  const char *s;
  char key[256];
  if (f) return f;
  m = PyType_GetModule(t);
  if (!m) return NULL;
  name = PyObject_GetAttrString((PyObject *)t, "__name__");
  if (!name) return NULL;
  s = PyUnicode_AsUTF8AndSize(name, NULL);
  if (!s) { Py_DECREF(name); return NULL; }
  PyOS_snprintf(key, sizeof key, "new %s", s);
  Py_DECREF(name);
  return (newfunc)__ntc_import_c(m, key, "newfunc");
}

/* tp_new of a class whose base is not one of ours: the base's own */
__NTC_SHARED PyObject *__ntc_base_new(PyTypeObject *base, PyTypeObject *t, PyObject *args, PyObject *kwds) {
  newfunc f;
  if (base == &PyBaseObject_Type) return ((allocfunc)PyType_GetSlot(t, Py_tp_alloc))(t, 0);
  f = __ntc_tp_new(base);
  return f ? f(t, args, kwds) : NULL;
}

/* `new(C)`, Nim's: the class's tp_new of no arguments at all (not even an
   empty tuple), which makes the object and runs no `=cinit` (see
   `classDef`) */
static PyObject *__ntc_nim_new(PyObject *t) {
  newfunc f = __ntc_tp_new((PyTypeObject *)t);
  return f ? f((PyTypeObject *)t, NULL, NULL) : NULL;
}

__NTC_SHARED void __ntc_base_dealloc(PyTypeObject *base, PyObject *o) {
  PyTypeObject *tp = Py_TYPE(o);
  if (base == &PyBaseObject_Type) {
    ((freefunc)PyType_GetSlot(tp, Py_tp_free))(o);
    Py_DECREF(tp);
  } else ((destructor)PyType_GetSlot(base, Py_tp_dealloc))(o);
}

/* Is `name` of `self` another function than `own`: has a Python subclass
   overridden the cpdef method? Gives its bound method then. */
__NTC_SHARED PyObject *__ntc_override(PyObject *self, PyObject *type, PyObject *name, PyCFunction own) {
  PyObject *m;
  (void)type;   /* (self is of a subclass: its caller looked) */
  m = PyObject_GetAttr(self, name);
  if (!m) return NULL;
  if (PyCFunction_Check(m) && PyCFunction_GetFunction(m) == own) {
    Py_DECREF(m);
    return NULL;
  }
  return m;
}

/* ---- start ----------------------------------------------------------- */

typedef struct { PyObject **dst; char kind; const char *s; Py_ssize_t n; } __ntc_const;

/* kinds: 'n' an interned name, 's' a str, 'b' bytes, 'i' an int (decimal),
   'f' a float (repr), 'B' a builtin of that name, as Cython takes one once
   (NULL where this Python has none: see __ntc_builtin_at), 'U' a builtin
   type's method (NULL where it has none: see __ntc_call_meth), 'T' a tuple
   and 'F' a frozenset of other constants */
__NTC_SHARED int __ntc_make_consts(__ntc_const *c) {
  for (; c->dst; c++) {
    PyObject *o = NULL;
    switch (c->kind) {
      case 'n': o = PyUnicode_DecodeUTF8(c->s, c->n, NULL);
        if (o) PyUnicode_InternInPlace(&o);
        break;
      case 's': o = PyUnicode_DecodeUTF8(c->s, c->n, "surrogatepass"); break;
      case 'b': o = PyBytes_FromStringAndSize(c->s, c->n); break;
      case 'i': o = PyLong_FromString(c->s, NULL, 10); break;
      case 'f': o = PyFloat_FromDouble(PyOS_string_to_double(c->s, NULL, NULL)); break;
      case 't': o = PyTuple_New(0); break;   /* (nimext's: `()`) */
      case 'B':
        if (PyObject_GetOptionalAttrString(__ntc_builtins, c->s, &o) < 0) return -1;
        *c->dst = o;
        continue;
      case 'U': {   /* (a builtin type's method: its code, then its name) */
        PyTypeObject *tp = c->s[0] == 's' ? &PyUnicode_Type : c->s[0] == 'l' ? &PyList_Type
          : c->s[0] == 'd' ? &PyDict_Type : c->s[0] == 'S' ? &PySet_Type
          : c->s[0] == 'b' ? &PyBytes_Type : &PyTuple_Type;
        if (PyObject_GetOptionalAttrString((PyObject *)tp, c->s + 1, &o) < 0) return -1;
        *c->dst = o;
        continue;
      }
      case 'T': {   /* (nimext's: a tuple of the constants made before it) */
        PyObject **const *xs = (PyObject **const *)(const void *)c->s;
        Py_ssize_t i;
        o = PyTuple_New(c->n);
        for (i = 0; o && i < c->n; i++)
          if (PyTuple_SetItem(o, i, Py_NewRef(*xs[i])) < 0) Py_CLEAR(o);
        break;
      }
      case 'L': {   /* (nimext's: a slice of the two constants made before it) */
        PyObject **const *xs = (PyObject **const *)(const void *)c->s;
        o = PySlice_New(*xs[0], *xs[1], NULL);
        break;
      }
      case 'F': {   /* (nimext's: a frozenset of the constants made before it,
                       for `x in {"a", "b"}`, as Cython has one) */
        PyObject **const *xs = (PyObject **const *)(const void *)c->s;
        Py_ssize_t i;
        o = PyFrozenSet_New(NULL);
        for (i = 0; o && i < c->n; i++)
          if (PySet_Add(o, *xs[i]) < 0) Py_CLEAR(o);
        break;
      }
    }
    if (!o) return -1;
    *c->dst = o;
  }
  return 0;
}

/* Whether `assert` checks, as Python's: not under `-O` (read as the module
   starts), nor in C built with NIMEXT_WITHOUT_ASSERTIONS. */
#ifdef NIMEXT_WITHOUT_ASSERTIONS
#define __ntc_assertions_on() 0
#else
__NTC_SHARED_DATA int __ntc_assertions = 1;
#define __ntc_assertions_on() __ntc_assertions
#endif
static int __ntc_start(PyObject *m, const char *filename) {
  PyObject *types;
#ifdef Py_TARGET_ABI3T
  __ntc_none = Py_GetConstantBorrowed(Py_CONSTANT_NONE);
  __ntc_true = Py_GetConstantBorrowed(Py_CONSTANT_TRUE);
  __ntc_false = Py_GetConstantBorrowed(Py_CONSTANT_FALSE);
  __ntc_notimpl = Py_GetConstantBorrowed(Py_CONSTANT_NOT_IMPLEMENTED);
#else
  __ntc_none = Py_None;
#endif
#if !__NTC_HAVE_312
  /* None, True, False, NotImplemented and Ellipsis are immortal from 3.12
     on, and the C here counts on it (a reference to one is taken and
     given back of no call: see `__NTC_SET`). 3.11 counts them as any
     object: each is given, once, more references than can be given back,
     which is what immortal is there. */
  {
    PyObject *im[] = {Py_None, Py_True, Py_False, Py_NotImplemented, Py_Ellipsis};
    size_t i;
    for (i = 0; i < sizeof(im) / sizeof(im[0]); i++)
      if (Py_REFCNT(im[i]) < PY_SSIZE_T_MAX / 4)
        Py_SET_REFCNT(im[i], Py_REFCNT(im[i]) + PY_SSIZE_T_MAX / 4);
  }
#endif
  __ntc_m = Py_NewRef(m);
  __ntc_d = PyModule_GetDict(m);
  __ntc_filename = filename;
  if (!__ntc_d) return -1;
  __ntc_builtins = PyImport_ImportModule("builtins");
  if (!__ntc_builtins) return -1;
#ifndef NIMEXT_WITHOUT_ASSERTIONS
  {
    PyObject *flags = PySys_GetObject("flags"), *opt;   /* (borrowed) */
    if (!flags) { PyErr_SetString(PyExc_RuntimeError, "no sys.flags"); return -1; }
    opt = PyObject_GetAttrString(flags, "optimize");
    if (!opt) return -1;
    __ntc_assertions = PyObject_IsTrue(opt) == 0;
    Py_DECREF(opt);
  }
#endif
#ifdef Py_TARGET_ABI3T
  {
    PyObject *sys = PyImport_ImportModule("sys"), *flags = NULL;
    if (!sys) return -1;
    if (PyObject_GetOptionalAttrString(sys, "abiflags", &flags) < 0) {
      Py_DECREF(sys);
      return -1;
    }
    if (flags && PyUnicode_Check(flags)) {
      Py_ssize_t at = PyUnicode_FindChar(flags, 't', 0, PyUnicode_GetLength(flags), 1);
      if (at == -2) { Py_DECREF(flags); Py_DECREF(sys); return -1; }
      __ntc_ft = at >= 0;
    }
    Py_XDECREF(flags);
    Py_DECREF(sys);
  }
#endif
  if (PyDict_SetItemString(__ntc_d, "__builtins__", __ntc_builtins) < 0) return -1;
  __ntc_modname = PyObject_GetAttrString(m, "__name__");
  __ntc_empty_tuple = PyTuple_New(0);
  __ntc_tb_cache = PyDict_New();
  if (!__ntc_modname || !__ntc_empty_tuple || !__ntc_tb_cache) return -1;
  /* (what a traceback's entry is made with: sys._getframe, of the module's
     name, which an entry goes without where Python has none) */
  {
    PyObject *getframe = PySys_GetObject("_getframe");   /* (borrowed) */
    if (getframe) {
      __ntc_tb_globals = PyDict_New();
      if (!__ntc_tb_globals ||
          PyDict_SetItemString(__ntc_tb_globals, "_getframe", getframe) < 0 ||
          PyDict_SetItemString(__ntc_tb_globals, "__name__", __ntc_modname) < 0) return -1;
    }
  }
  types = PyImport_ImportModule("types");
  if (!types) return -1;
  __ntc_MethodType = PyObject_GetAttrString(types, "MethodType");
  Py_DECREF(types);
  if (!__ntc_MethodType) return -1;
#if !__NTC_HAVE_314 && __NTC_HAVE_312
  if (__ntc_fix_relative_members(__ntc_func_members) < 0) return -1;
  if (__ntc_fix_relative_members(__ntc_gen_members) < 0) return -1;
#endif
  __ntc_BoxType = __ntc_type_new(NULL, &__ntc_box_spec, NULL);
  __ntc_FuncType = __ntc_type_new(NULL, &__ntc_func_spec, NULL);
  __ntc_GenType = __ntc_type_new(NULL, &__ntc_gen_spec, NULL);
  if (!__ntc_BoxType || !__ntc_FuncType || !__ntc_GenType) return -1;
  __ntc_obj_off = __ntc_data_offset(__ntc_BoxType);
  return __ntc_obj_off < 0 ? -1 : 0;
}
