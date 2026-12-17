## Cython type model and its two renderings: C declarator syntax for the
## `.pxd` file and `cython.*` annotations for the pure-Python `.py` file.

import std/strutils

type
  TypeKind* = enum
    tkPrim    ## C scalar: cython.int, cython.double, cython.bint, ...
    tkVoid
    tkPy      ## Python object type: object, dict, list, str, ...
    tkNamed   ## C type by name: struct, enum, typedef, external type
    tkClass   ## extension type (cdef class)
    tkPtr
    tkConst
    tkArray
    tkFunc    ## C function type (function pointers are `ptr`-free in Nim)
    tkMemView ## typed memoryview `T[:]` / `T[::1]`

  CyType* = ref object
    kind*: TypeKind
    cName*: string     ## spelling in a .pxd declaration
    pyName*: string    ## spelling in a pure-Python annotation
    isInt*: bool       ## integral C scalar (affects `and`/`or`/`not`)
    isFloat*: bool
    base*: CyType      ## tkPtr, tkConst, tkArray, tkMemView; alias target
    size*: string      ## tkArray length expression
    params*: seq[CyType]  ## tkFunc
    paramNames*: seq[string]
    varargs*: bool     ## tkFunc
    contiguous*: bool  ## tkMemView: `T[::1]`
    orNone*: bool      ## Python annotation `T | None`
    byRef*: bool       ## tkPtr: a `var T` parameter, passed as a pointer
    outVar*: bool      ## a `var T` parameter of a Python type: the proc gives
                       ## its new value back, which the caller stores
    hasRaises*: bool   ## tkFunc: `{.raises: [...].}` given
    raises*: seq[string]  ## tkFunc: its exceptions, by Python name
    elem*: CyType      ## tkPy: the item type of `PyListOf[T]`, `PySetOf[T]`
                       ## or `PyTupleOf[T]`
    elems*: seq[CyType]  ## tkPy: the item types of a tuple type `(A, B)`
    flags*: seq[string]
      ## `set[E]` of an enum: E's members (normalized), member `i` being
      ## bit `1 shl i` of this unsigned integer
    flagNames*: seq[string]   ## and their names, as declared
    flagEnum*: string         ## and E's name
    valueSeq*: bool
      ## tkPy: a list that is Nim's `seq[T]`, a value (copied where stored);
      ## a `PyList` is a reference, as Python's list is

proc prim(c, py: string; isInt = false; isFloat = false): CyType =
  CyType(kind: tkPrim, cName: c, pyName: py, isInt: isInt, isFloat: isFloat)

proc newPtr*(base: CyType): CyType = CyType(kind: tkPtr, base: base)
proc newConst*(base: CyType): CyType = CyType(kind: tkConst, base: base)
proc newArray*(base: CyType; size: string): CyType =
  CyType(kind: tkArray, base: base, size: size)
proc newNamed*(name: string): CyType =
  CyType(kind: tkNamed, cName: name, pyName: name)
proc newClass*(name: string): CyType =
  CyType(kind: tkClass, cName: name, pyName: name)
proc newPy*(name: string): CyType = CyType(kind: tkPy, cName: name, pyName: name)
proc newFunc*(ret: CyType; params: seq[CyType]; names: seq[string];
              varargs = false): CyType =
  CyType(kind: tkFunc, base: ret, params: params, paramNames: names,
    varargs: varargs)
proc newMemView*(base: CyType; contiguous = false): CyType =
  CyType(kind: tkMemView, base: base, contiguous: contiguous)

proc orNoneOf*(t: CyType): CyType =
  ## `T | None`: behaves like `T` (member lookup), annotated with `| None`.
  result = CyType()
  result[] = t[]
  result.orNone = true

let
  voidType* = CyType(kind: tkVoid, cName: "void", pyName: "cython.void")
  intType* = prim("Py_ssize_t", "cython.Py_ssize_t", isInt = true)
  floatType* = prim("double", "cython.double", isFloat = true)
  boolType* = prim("c_bool", "c_bool")
    ## Nim's `bool` is C99's (`<stdbool.h>`), cimported from Cython's
    ## `libc.stdbool` under this name so Python's `bool` stays visible.
  bintType* = prim("bint", "cython.bint")   ## Cython's `bint`: a C int
  charType* = prim("char", "cython.char", isInt = true)
  strType* = newPy("str")
  listType* = newPy("list")
  dictType* = newPy("dict")
  setType* = newPy("set")

proc primitive*(normalized: string): CyType =
  ## Maps a Nim scalar type name (already `nimIdentNormalize`d) to Cython.
  case normalized
  of "int", "Pyssizet": intType
  of "uint", "csizet": prim("size_t", "cython.size_t", isInt = true)
  of "cint": prim("int", "cython.int", isInt = true)
  of "cuint": prim("unsigned int", "cython.uint", isInt = true)
  of "clong": prim("long", "cython.long", isInt = true)
  of "culong": prim("unsigned long", "cython.ulong", isInt = true)
  of "clonglong": prim("long long", "cython.longlong", isInt = true)
  of "culonglong":
    prim("unsigned long long", "cython.ulonglong", isInt = true)
  # Exact widths, which `char`, `int` and `long long` do not promise: C's
  # `int8_t` ... `uint64_t`, cimported from Cython's `libc.stdint`.
  of "int8", "uint8", "int16", "uint16", "int32", "uint32", "int64", "uint64":
    CyType(kind: tkNamed, cName: normalized & "_t", pyName: normalized & "_t",
           isInt: true)
  of "cshort": prim("short", "cython.short", isInt = true)
  of "cushort": prim("unsigned short", "cython.ushort", isInt = true)
  of "cschar": prim("signed char", "cython.schar", isInt = true)
  of "cuchar", "byte":
    prim("unsigned char", "cython.uchar", isInt = true)
  of "char", "cchar": charType
  of "float", "float64", "cdouble": floatType
  of "float32", "cfloat": prim("float", "cython.float", isFloat = true)
  of "clongdouble":
    prim("long double", "cython.longdouble", isFloat = true)
  of "bool": boolType
  of "bint": bintType
  else: nil

proc libcType*(name: string): CyType =
  ## Integer typedefs from libc (`from libc/stdint import int64_t`).
  case name
  of "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t",
      "uint32_t", "uint64_t", "intptr_t", "uintptr_t", "intmax_t",
      "uintmax_t":
    CyType(kind: tkNamed, cName: name, pyName: name, isInt: true)
  of "ptrdiff_t", "ssize_t", "size_t":
    # Cython's own: a `ptrdiff_t` cimported from `libc.stddef` is another
    # type to it than the one a .pxd names.
    prim(name, "cython." & name, isInt = true)
  else: nil

proc pythonType*(normalized: string): CyType =
  ## Python object types, spelled the Nim way (`PyDict`) or the Python way.
  case normalized
  of "Pyobject", "object": newPy("object")
  of "Pydict": dictType
  of "Pylist": listType
  of "Pytuple": newPy("tuple")
  of "Pystr", "string": strType
  of "Pybytes": newPy("bytes")
  of "Pyset": setType
  of "Pyint": newPy("int")
  of "Pyfloat": newPy("float")
  of "Pybool": newPy("bool")
  else: nil

proc stripConst*(t: CyType): CyType =
  result = t
  while result != nil and result.kind == tkConst:
    result = result.base

proc newAlias*(name: string; target: CyType): CyType =
  ## A C typedef: spelled by its own name, but behaves like `target`.
  CyType(kind: tkNamed, cName: name, pyName: name, base: target,
    isInt: target.isInt, isFloat: target.isFloat)

proc isPtr*(t: CyType): bool =
  let s = stripConst(t)
  if s == nil: false
  elif s.kind == tkNamed and s.base != nil: isPtr(s.base)
  else: s.kind in {tkPtr, tkFunc}   # a proc type is a function pointer

proc isIntLike*(t: CyType): bool =
  let s = stripConst(t)
  s != nil and s.kind in {tkPrim, tkNamed} and s.isInt

proc isPyObject*(t: CyType): bool =
  t != nil and t.kind in {tkPy, tkClass}

proc cDecl*(t: CyType; name = ""; held = false): string

const cythonBuiltins = ["object", "list", "dict", "set", "frozenset", "tuple",
  "str", "bytes", "bytearray", "complex", "slice", "type"]
  ## Python types a C declaration spells as an annotation does. (`bool` is
  ## Python's there, but a truth value, converted, in an annotation.)

proc cSpelling(t: CyType): string =
  ## A named type as a C declaration spells it. A Python annotation means
  ## something else there: `int` is C's, not Python's, and a class Cython
  ## does not know (`Iterator[T]`, a plain Python class, a union) is no
  ## type at all. Those are `object`, as Cython reads the annotation; `float`
  ## is a C `double`, as it reads that one.
  if t.kind == tkPrim and t.orNone: return "object"
  if t.kind != tkPy: return t.cName
  var depth = 0
  for c in t.cName:
    if c == '[': inc depth
    elif c == ']': dec depth
    elif c == '|' and depth == 0: return "object"
  let head = t.cName.split('[')[0]
  if head in cythonBuiltins: t.cName
  elif head == "float" and not t.orNone: "double"
  else: "object"

proc isCharPrim*(t: CyType): bool =
  ## Whether `t` is Nim's `char`.
  t.kind == tkPrim and t.cName == "char" and not t.orNone

proc pyAnn*(t: CyType; held = false): string =
  ## Pure-Python annotation, e.g. `cython.pointer[cython.const[lib.AVCodec]]`.
  ## Nim's `char` is unsigned, `0 .. 255`, as Nim compares and converts it:
  ## C's `unsigned char`, but C's `char` where memory `held` by a pointer
  ## or an array is (a `cstring`'s, C's strings').
  result =
    case t.kind
    of tkPtr: "cython.pointer[" & pyAnn(t.base, true) & "]"
    of tkConst: "cython.const[" & pyAnn(t.base, held) & "]"
    of tkArray: pyAnn(t.base, true) & "[" & t.size & "]"
    of tkMemView: pyAnn(t.base, true) & (if t.contiguous: "[::1]" else: "[:]")
    of tkFunc: "cython.typeof(" & cDecl(t) & ")"
    elif not held and isCharPrim(t): "cython.uchar"
    else: t.pyName
  if t.orNone: result.add " | None"

proc declaredAnn*(t: CyType): string =
  ## The annotation of a parameter or result whose function is declared in
  ## the .pxd: it must say what the declaration does. `object` where that
  ## is all a C declaration can say (`int`, `bool`, a Python class).
  let s = stripConst(t)
  if s != nil and s.kind == tkPy and cDecl(s) == "object": "object"
  else: pyAnn(t)

proc cDecl*(t: CyType; name = ""; held = false): string =
  ## C declarator for a .pxd file, e.g. `const lib.AVCodec *c_codec`. (A
  ## `char` as `pyAnn` has it.)
  case t.kind
  of tkPtr:
    let inner = if t.base.kind == tkArray: "(*" & name & ")" else: "*" & name
    cDecl(t.base, inner, true)
  of tkConst:
    if t.base.kind == tkPtr:
      # a const pointer: `T *const name`
      let inner = if t.base.base.kind == tkArray: "(*const " & name & ")"
                  else: "*const " & name
      cDecl(t.base.base, inner, true)
    else: "const " & cDecl(t.base, name, held)
  of tkArray: cDecl(t.base, name & "[" & t.size & "]", true)
  of tkMemView:
    let view = cDecl(t.base, "", true) & (if t.contiguous: "[::1]" else: "[:]")
    if name.len == 0: view else: view & " " & name
  of tkFunc:
    var ps: seq[string]
    for i, p in t.params:
      ps.add cDecl(p, if i < t.paramNames.len: t.paramNames[i] else: "")
    if t.varargs: ps.add "..."
    # A Nim proc type is already a pointer: `int (*name)(...)`.
    # (`size` holds a suffix such as " noexcept nogil".)
    cDecl(t.base, "(*" & name & ")(" & ps.join(", ") & ")") & t.size
  else:
    # (`T | None` is a Python annotation; C declarations spell `T`.)
    let spelled = if not held and isCharPrim(t): "unsigned char"
                  else: cSpelling(t)
    if name.len == 0: spelled else: spelled & " " & name

proc `==`*(a, b: CyType): bool =
  if a.isNil or b.isNil: return a.isNil and b.isNil
  pyAnn(a, true) == pyAnn(b, true)   # (`char` is not `unsigned char`)

proc defaultValue*(t: CyType): string =
  ## Nim zero-initialises everything; this mirrors that for `result`.
  let s = stripConst(t)
  if s == nil: return ""
  case s.kind
  of tkPtr: "cython.NULL"
  of tkPrim:
    if s == boolType or s == bintType: "False"
    elif s.isFloat: "0.0"
    else: "0"
  of tkPy:
    if s.orNone: return "None"   # `OrNone[T]`: nil, as Nim starts it
    # Nim's containers and strings start out empty, not nil.
    var depth = 0
    for c in s.pyName:
      if c == '[': inc depth
      elif c == ']': dec depth
      elif c == '|' and depth == 0: return "None"   # OrNone[T], a union
    case s.pyName.split('[')[0]
    of "list": "[]"
    of "dict": "{}"
    of "set": "set()"
    of "str": "\"\""
    else: "None"
  of tkClass:
    # (Nim's `seq[T]` of a C type starts out empty)
    if s.valueSeq: "_ntc_seq_new" & s.cName["_ntc_Seq".len .. ^1] & "(0)" else: "None"
  of tkNamed:
    # (`int64_t` and C's other typedefs of a number)
    if s.isFloat: "0.0" elif s.isInt: "0" else: ""
  else: ""

proc isPythonConvertible*(t: CyType): bool =
  ## Whether Cython can expose an attribute of this type as `public`.
  let s = stripConst(t)
  s == nil or s.kind in {tkPrim, tkPy, tkClass, tkNamed}

proc dottedTail*(s: string): string =
  let i = s.rfind('.')
  if i < 0: s else: s[i+1 .. ^1]
