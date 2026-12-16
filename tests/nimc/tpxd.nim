## Parses every `.pxd` in the test and PyAV corpora (must not raise), then
## runs focused field assertions against a hand-written sample covering
## every `.pxd` form `pxdparse.nim` is meant to handle. Run with:
##   nim r --hints:off tests/nimc/tpxd.nim
import std/[os, strutils]
import "../../src/nimtocy/nimc/pxdparse"

const pyavDir = "/Users/wyatt/projects/PyAV/generated"

var failures = 0
var total = 0

proc checkParses(path: string) =
  inc total
  let src = readFile(path)
  try:
    discard parsePxd(src, path)
  except ParseError as e:
    echo "FAIL (parse error) ", path, ": ", e.msg
    inc failures

template check(cond: bool; msg: string) =
  inc total
  if not cond:
    echo "FAIL (assertion) ", msg
    inc failures

for f in walkFiles(currentSourcePath.parentDir / "../expected/*.pxd"):
  checkParses(f)
if dirExists(pyavDir):
  for f in walkDirRec(pyavDir):
    if f.endsWith(".pxd"): checkParses(f)
else:
  echo "(PyAV corpus absent; skipping)"

# ---------------------------------------------------------------------------
# a hand-written sample exercising every form

const q3 = "\"\"\""  ## a Nim triple-quoted string can't literally contain
                     ## `"""`; splice it in from a plain escaped string.

const sample = """
cimport libav as lib
from libc.stdint cimport uint8_t, int64_t as i64
include "other.pxd"

cdef extern from "foo/bar.h" nogil:
    """ & q3 & """

    #include <foo/bar.h>
    #define FOO 1
    """ & q3 & """

    struct AVFoo "struct AVFoo":
        int x
        const char *name

    ctypedef struct Py_buffer:
        pass

    enum:
        FOO_FLAG_A
        FOO_FLAG_B

    cpdef enum AVThing:
        THING_A = 1
        THING_B

    unsigned int version "avfilter_version"()
    void callback_taker(void (*cb)(void *opaque, int code) noexcept, void *opaque)
    int sum3(int a, int b, int c)
    void no_args(void)
    int varfn(int a, ...)

cdef extern from *:
    enum:
        ANON_A
        ANON_B

ctypedef int MyInt
ctypedef int (*Tick)(int x) noexcept

cdef struct Point:
    double x
    double y

cdef struct Incomplete

cdef union Variant:
    int i
    double d

cdef enum Color:
    red
    green = 5
    blue

cdef class Shape:
    cdef double scale
    cdef public str name
    cdef readonly int sides
    cdef int a, b
    cdef int tagged
    """ & q3 & """a tagged field""" & q3 & """

    cpdef double area(self)
    cdef void grow(self, double amount=*) noexcept nogil
    cdef int risky(self) except -1
    cdef int maybe(self) except? -1
    cdef int anything(self) except *
    cdef int shared(self) with gil

cdef class Square(Shape):
    cdef double side

cdef inline int helper(int x) noexcept

cpdef Square newSquare(double side, str name=*)
cdef object bump(object x)
cdef int counter

cdef lib.AVCodecContext *ptr_field_holder(lib.AVCodecContext *ctx)

cdef struct Arrays:
    uint8_t small[3]
    int grid[3][4]
    int (*fp_field)(void *opaque, int64_t offset) noexcept nogil

cdef const char *dotted_const(const lib.AVCodec *codec)
cdef unsigned long long wide(long double x, signed char y, unsigned z)
cdef list[Stream] by_list(dict[str, tuple[int, str]] table)
cdef object unioned(N[A | B] n)
cdef object bare_union(A | B n)
cdef tuple[int, ...] variadic_tuple()
cdef object memview_fns(double[:] a, double[::1] b)
"""

let pxd = parsePxd(sample, "<sample>")

proc find(name: string): PxdDecl =
  for d in pxd.decls:
    if d.name == name or (d.kind == pdFunc and d.fn.name == name): return d
  nil

# cimport / from cimport / include
check(pxd.decls[0].kind == pdCimport and pxd.decls[0].module == "libav" and
  pxd.decls[0].asname == "lib", "cimport ... as ...")
check(pxd.decls[1].kind == pdFromCimport and pxd.decls[1].module == "libc.stdint" and
  pxd.decls[1].aliases.len == 2 and pxd.decls[1].aliases[1].asname == "i64",
  "from ... cimport a, b as c")
check(pxd.decls[2].kind == pdInclude and pxd.decls[2].name == "other.pxd",
  "include \"x.pxd\"")

# extern block
let ext = pxd.decls[3]
check(ext.kind == pdExtern and ext.header == "foo/bar.h" and ext.nogil,
  "cdef extern from \"h\" nogil:")
check("#include <foo/bar.h>" in ext.verbatim and "#define FOO 1" in ext.verbatim,
  "extern block's leading verbatim C docstring")

proc findIn(body: seq[PxdDecl]; name: string): PxdDecl =
  for d in body:
    if d.name == name or (d.kind == pdFunc and d.fn.name == name): return d
  nil

let structFoo = findIn(ext.body, "AVFoo")
check(structFoo != nil and structFoo.kind == pdStruct and
  structFoo.cname == "struct AVFoo" and structFoo.fields.len == 2 and
  structFoo.fields[1].typ.kind == tyPtr and structFoo.fields[1].typ.base.kind == tyConst,
  "struct with a C-name string and a `const char *` field")

let pybuf = findIn(ext.body, "Py_buffer")
check(pybuf != nil and pybuf.kind == pdStruct and pybuf.isTypedef and
  pybuf.fields.len == 0, "ctypedef struct X: pass, inside an extern block")

let anonEnum = ext.body[2]
check(anonEnum.kind == pdEnum and anonEnum.name == "" and anonEnum.items.len == 2,
  "an anonymous enum: (two flag items, no explicit values)")

let thingEnum = findIn(ext.body, "AVThing")
check(thingEnum != nil and thingEnum.cpdef and thingEnum.items[0].value == "1" and
  thingEnum.items[1].value == "", "cpdef enum AVThing: with an explicit value")

let verFn = findIn(ext.body, "version")
check(verFn != nil and verFn.kind == pdFunc and verFn.fn.cname == "avfilter_version",
  "a function with a C-name string")

let cbFn = findIn(ext.body, "callback_taker")
check(cbFn != nil and cbFn.fn.params[0].typ.kind == tyPtr and
  cbFn.fn.params[0].typ.base.kind == tyFunc and
  cbFn.fn.params[0].typ.base.sig.noexcept,
  "a function-pointer parameter, noexcept")

let noArgsFn = findIn(ext.body, "no_args")
check(noArgsFn != nil and noArgsFn.fn.params.len == 0, "a `(void)` parameter list")

let varFn = findIn(ext.body, "varfn")
check(varFn != nil and varFn.fn.varargs, "a `...` varargs function")

let externStar = pxd.decls[4]
check(externStar.kind == pdExtern and externStar.header == "*",
  "cdef extern from *:")

# ctypedef (simple alias) and function-pointer ctypedef
let myInt = find("MyInt")
check(myInt != nil and myInt.kind == pdCtypedef and myInt.typ.kind == tyName and
  myInt.typ.name == "int", "ctypedef int MyInt")
let tick = find("Tick")
check(tick != nil and tick.typ.kind == tyPtr and tick.typ.base.kind == tyFunc and
  tick.typ.base.sig.noexcept, "ctypedef int (*Tick)(int x) noexcept")

# struct / forward decl / union
let point = find("Point")
check(point != nil and point.kind == pdStruct and not point.isUnion and
  point.fields.len == 2, "cdef struct Point:")
let incomplete = find("Incomplete")
check(incomplete != nil and incomplete.forward and incomplete.fields.len == 0,
  "cdef struct Incomplete (forward declaration, no body)")
let variant = find("Variant")
check(variant != nil and variant.isUnion, "cdef union Variant:")

# enum with values
let color = find("Color")
check(color != nil and color.items.len == 3 and color.items[0].value == "" and
  color.items[1].value == "5" and color.items[2].value == "",
  "cdef enum Color: with one explicit value")

# class: visibility, multi-name fields, docstring, methods
let shape = find("Shape")
check(shape != nil and shape.kind == pdClass, "cdef class Shape:")
check(shape.fields[1].visibility == "public" and shape.fields[1].name == "name",
  "cdef public str name")
check(shape.fields[2].visibility == "readonly", "cdef readonly int sides")
check(shape.fields[3].name == "a" and shape.fields[4].name == "b",
  "cdef int a, b (two names on one line)")
check(shape.fields[5].name == "tagged" and "a tagged field" in shape.fields[5].doc,
  "a docstring following a field")
check(shape.methods[0].name == "area" and shape.methods[0].cpdef and
  shape.methods[0].params[0].name == "self" and shape.methods[0].params[0].typ == nil,
  "cpdef double area(self): self is untyped")
check(shape.methods[1].name == "grow" and shape.methods[1].params[1].hasDefault and
  shape.methods[1].sig.noexcept and shape.methods[1].sig.nogil,
  "cdef void grow(self, double amount=*) noexcept nogil")
check(shape.methods[2].sig.exceptVal == "-1" and not shape.methods[2].sig.exceptCheck,
  "except -1")
check(shape.methods[3].sig.exceptVal == "-1" and shape.methods[3].sig.exceptCheck,
  "except? -1")
check(shape.methods[4].sig.exceptVal == "*", "except *")
check(shape.methods[5].sig.withGil, "with gil")

let square = find("Square")
check(square != nil and square.base == "Shape", "cdef class Square(Shape):")

let helper = find("helper")
check(helper != nil and helper.kind == pdFunc and helper.fn.inline,
  "cdef inline int helper(...)")

let newSquare = find("newSquare")
check(newSquare != nil and newSquare.fn.cpdef and newSquare.fn.ret.name == "Square" and
  newSquare.fn.params[1].hasDefault, "cpdef Square newSquare(..., str name=*)")

let counter = find("counter")
check(counter != nil and counter.kind == pdVar and counter.typ.name == "int",
  "cdef int counter (a module-level variable)")

# pointers, const, dotted names
let ptrHolder = find("ptr_field_holder")
check(ptrHolder != nil and ptrHolder.fn.ret.kind == tyPtr and
  ptrHolder.fn.ret.base.name == "lib.AVCodecContext", "a dotted pointer return type")

let arrays = find("Arrays")
check(arrays.fields[0].typ.kind == tyArray and arrays.fields[0].typ.size == "3",
  "uint8_t small[3]")
check(arrays.fields[1].typ.kind == tyArray and arrays.fields[1].typ.size == "3" and
  arrays.fields[1].typ.base.kind == tyArray and arrays.fields[1].typ.base.size == "4",
  "int grid[3][4]: nested tyArray, outer size first")
check(arrays.fields[2].typ.kind == tyPtr and arrays.fields[2].typ.base.kind == tyFunc and
  arrays.fields[2].typ.base.sig.nogil, "a function-pointer struct field")

let dottedConst = find("dotted_const")
check(dottedConst != nil and dottedConst.fn.ret.kind == tyPtr and
  dottedConst.fn.ret.base.kind == tyConst and
  dottedConst.fn.params[0].typ.base.kind == tyConst and
  dottedConst.fn.params[0].typ.base.base.name == "lib.AVCodec",
  "const char *dotted_const(const lib.AVCodec *codec)")

let wide = find("wide")
check(wide != nil and wide.fn.ret.name == "unsigned long long" and
  wide.fn.params[1].typ.name == "signed char" and
  wide.fn.params[2].typ.name == "unsigned", "multiword base types")

let byList = find("by_list")
check(byList != nil and byList.fn.ret.name == "list" and
  byList.fn.params[0].typ.name == "dict", "generics keep only the head name")

let unioned = find("unioned")
check(unioned != nil and unioned.fn.params[0].typ.name == "N",
  "N[A | B]: a generic keeps only its own head name, union and all")

let bareUnion = find("bare_union")
check(bareUnion != nil and bareUnion.fn.params[0].typ.name == "object",
  "a bare (unbracketed) `A | B` union, with no generic of its own, is object")

let variadicTuple = find("variadic_tuple")
check(variadicTuple != nil and variadicTuple.fn.ret.name == "tuple",
  "tuple[int, ...] keeps only the head name")

let memviewFns = find("memview_fns")
check(memviewFns != nil and memviewFns.fn.params[0].typ.kind == tyMemView and
  not memviewFns.fn.params[0].typ.contiguous and
  memviewFns.fn.params[1].typ.kind == tyMemView and
  memviewFns.fn.params[1].typ.contiguous,
  "T[:] is a non-contiguous memoryview, T[::1] is contiguous")

echo "tpxd: ", total - failures, "/", total, " passed"
if failures > 0: quit(1)
