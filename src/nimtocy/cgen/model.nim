## What the C backend knows of a program: C and Python types, the names a
## module declares (from its `.pxd`), and Cython's own modules (`libc`,
## `cpython`), which it has as `.pxd` text of its own.

import std/[strutils, tables, sequtils]
import ./pyast, ./pxdparse, ./stdpxd

type
  TyKind* = enum
    tVoid, tInt, tFloat, tBool, tPtr, tArray, tFunc, tStruct, tEnum,
    tObj,       ## a Python object: any (`cls` nil, `builtin` ""), an exact
                ## builtin (`list`), or an instance of an extension type
    tNull,      ## `cython.NULL`
    tMemView

  ExcKind* = enum
    xNone,      ## `noexcept`: nothing is reported
    xValue,     ## `except v`: v says an exception is set
    xCheck,     ## `except? v`: v says one may be
    xStar,      ## `except *`: ask Python after every call
    xObject     ## returns an object: NULL

  FParam* = object
    name*: string
    ty*: Ty
    hasDefault*: bool

  Ty* = ref object
    kind*: TyKind
    c*: string          ## C spelling: a scalar, struct, enum or typedef name
    rank*: int          ## tInt/tFloat: C's conversion rank (by size)
    unsigned*: bool
    isConst*: bool
    base*: Ty           ## tPtr, tArray, tMemView: the item; tFunc: the result
    size*: string       ## tArray
    params*: seq[FParam]
    varargs*, nogil*, withGil*: bool
    exc*: ExcKind
    excVal*: string
    extTypedef*: bool   ## a header's own typedef: only its name is sure
    nopt*: int          ## tFunc: parameters with a default, which a caller
                        ## may leave out: it says how many it gives
    cpdef*: bool        ## tFunc: takes `skip_dispatch` last
    cls*: ClassInfo
    builtin*: string
    st*: StructInfo
    orNone*: bool       ## an annotation `T | None`
    contiguous*: bool
    items*: seq[Ty]     ## a `tuple` of C scalars (Cython's ctuple): their
                        ## types, which each item is converted to

  Field* = ref object
    name*, c*: string
    ty*: Ty
    vis*: string        ## "", "public", "readonly"
    doc*: string

  StructInfo* = ref object
    name*: string
    fields*: OrderedTable[string, Field]
    isUnion*, complete*: bool

  CMethod* = ref object
    name*: string
    ty*: Ty             ## a tFunc whose first parameter is the object
    intro*: ClassInfo   ## the class whose vtable first has it
    owner*: ClassInfo   ## the class this implementation is of

  ClassInfo* = ref object
    name*, module*, mang*: string
    base*: ClassInfo
    fields*: OrderedTable[string, Field]
    cmethods*: OrderedTable[string, CMethod]   ## declared at this level
    final*, noGcClear*, defined*, external*: bool
    ty*: Ty
    pyNames*: seq[string]   ## def methods and properties (the module's own)
    note*: RootRef

  EntKind* = enum
    enVar,      ## a C variable, constant or enum member: `c` reads it
    enFunc,     ## a C function: `c` calls it
    enType,     ## a C type's name
    enClass,    ## an extension type
    enModule    ## a cimported module: `mod.name`

  Entity* = ref object
    kind*: EntKind
    name*, c*: string
    ty*: Ty
    cls*: ClassInfo
    module*: ModuleInfo
    home*: string       ## the module that declares it
    isExtern*: bool
    writable*: bool

  ModuleInfo* = ref object
    name*, mang*: string
    ents*: OrderedTable[string, Entity]
    classes*: seq[ClassInfo]
    funcs*: seq[Entity]         ## its C functions that others may call
    vars*: seq[Entity]          ## its C variables that others may use
    cdecls*: seq[string]        ## C for its includes, types and structs
    builtin*, loading*, loaded*: bool
    pending*: seq[(string, string, ModuleInfo)]  ## (name, as, from) to import
    deps*: seq[ModuleInfo]

  Loader* = proc(module: string): string
    ## The `.pxd` text of a module, "" when there is none.

  Program* = ref object
    modules*: OrderedTable[string, ModuleInfo]
    order*: seq[ModuleInfo]     ## as loaded: what a module needs comes first
    loader*: Loader
    cStringStr*: bool           ## Cython's c_string_type=str: a `char *`
                                ## becomes a str, not bytes
    cStringUtf8*: bool          ## c_string_encoding=utf8: and a str a `char *`
    noTestDict*: bool           ## autotestdict=False: no `__test__`
    testDictCdef*, testDictAll*: bool  ## autotestdict.cdef, autotestdict.all

  CgenError* = object of CatchableError

proc fail*(msg: string) {.noreturn.} =
  raise newException(CgenError, msg)

# ---------------------------------------------------------------------------
# types

proc intTy*(c: string; rank: int; unsigned = false): Ty =
  Ty(kind: tInt, c: c, rank: rank, unsigned: unsigned)

let
  voidTy* = Ty(kind: tVoid, c: "void")
  objTy* = Ty(kind: tObj)
  nullTy* = Ty(kind: tNull)
  boolTy* = Ty(kind: tBool, c: "int")          ## Cython's `bint`
  cboolTy* = Ty(kind: tBool, c: "bool")        ## C99's
  charTy* = intTy("char", 1)
  intT* = intTy("int", 4)
  longTy* = intTy("long", 5)
  ssizeTy* = intTy("Py_ssize_t", 7)
  ucs4Ty* = intTy("Py_UCS4", 4, true)
  sizeTy* = intTy("size_t", 7, true)
  doubleTy* = Ty(kind: tFloat, c: "double", rank: 20)
  floatTy* = Ty(kind: tFloat, c: "float", rank: 19)

proc builtinTy*(name: string): Ty = Ty(kind: tObj, builtin: name)

proc isUcs4*(t: Ty): bool =
  ## Cython's `Py_UCS4`: a character, which is a str of one as an object.
  t != nil and t.kind == tInt and t.c == "Py_UCS4"

proc soleChar*(s: string): int =
  ## The code point of UTF-8 text of one character; -1 for any other.
  if s.len == 0: return -1
  let c = ord(s[0])
  let n = if c < 0x80: 1 elif c < 0xE0: 2 elif c < 0xF0: 3 else: 4
  if s.len != n: return -1
  if n == 1: return c
  result = c and (0xFF shr (n + 1))
  for i in 1 ..< n: result = (result shl 6) or (ord(s[i]) and 0x3F)

let
  strTy* = builtinTy("str")
  bytesTy* = builtinTy("bytes")
  listTy* = builtinTy("list")
  dictTy* = builtinTy("dict")
  tupleTy* = builtinTy("tuple")
  setTy* = builtinTy("set")

const exactBuiltins* = ["list", "dict", "str", "bytes", "tuple", "set",
  "frozenset", "bytearray"]
  ## Python types a variable can be declared as: it holds one, or None.

proc scalarTy*(name: string): Ty =
  ## A C scalar by its C name, nil if it is none.
  case name
  of "void": voidTy
  of "char": charTy
  of "signed char": intTy(name, 1)
  of "unsigned char": intTy(name, 1, true)
  of "short", "short int", "signed short": intTy("short", 2)
  of "unsigned short", "unsigned short int": intTy("unsigned short", 2, true)
  of "int", "signed", "signed int": intT
  of "unsigned", "unsigned int": intTy("unsigned int", 4, true)
  of "long", "long int", "signed long": longTy
  of "unsigned long", "unsigned long int": intTy("unsigned long", 5, true)
  of "long long", "long long int", "signed long long":
    intTy("long long", 8)
  of "unsigned long long", "unsigned long long int":
    intTy("unsigned long long", 8, true)
  of "Py_ssize_t", "ssize_t", "ptrdiff_t", "Py_hash_t": intTy(name, 7)
  of "size_t", "Py_uhash_t": intTy(name, 7, true)
  of "Py_UCS4": intTy(name, 4, true)
  of "float": floatTy
  of "double": doubleTy
  of "long double": Ty(kind: tFloat, c: "long double", rank: 21)
  of "bint": boolTy
  else: nil

proc cythonTy*(name: string): Ty =
  ## `cython.name` in an annotation.
  case name
  of "int", "char", "short", "long", "float", "double", "void", "bint",
      "Py_ssize_t", "size_t", "ptrdiff_t", "Py_hash_t", "Py_UCS4":
    scalarTy(name)
  of "uint": scalarTy("unsigned int")
  of "ushort": scalarTy("unsigned short")
  of "ulong": scalarTy("unsigned long")
  of "longlong": scalarTy("long long")
  of "ulonglong": scalarTy("unsigned long long")
  of "schar": scalarTy("signed char")
  of "uchar": scalarTy("unsigned char")
  of "longdouble": scalarTy("long double")
  of "ssize_t": intTy("Py_ssize_t", 7)
  of "p_void": Ty(kind: tPtr, base: voidTy)
  of "p_char": Ty(kind: tPtr, base: charTy)
  of "p_int": Ty(kind: tPtr, base: intT)
  else: nil

proc ptrTo*(t: Ty): Ty = Ty(kind: tPtr, base: t)

proc constOf*(t: Ty): Ty =
  result = Ty()
  result[] = t[]
  result.isConst = true

proc isObj*(t: Ty): bool = t != nil and t.kind == tObj
proc isNum*(t: Ty): bool = t != nil and t.kind in {tInt, tFloat, tBool, tEnum}
proc isIntLike*(t: Ty): bool = t != nil and t.kind in {tInt, tBool, tEnum}
proc isPtrLike*(t: Ty): bool = t != nil and t.kind in {tPtr, tArray, tNull, tFunc}
proc isCStr*(t: Ty): bool =
  t != nil and t.kind in {tPtr, tArray} and t.base.kind == tInt and
    t.base.rank == 1
proc isGeneric*(t: Ty): bool = t.isObj and t.cls == nil and t.builtin.len == 0

proc cDecl*(t: Ty; name = ""): string =
  ## A C declaration of `name` as a `t`.
  let q = if t.isConst: "const " else: ""
  case t.kind
  of tPtr:
    let star = if t.isConst: "*const " else: "*"
    if t.base.kind in {tArray, tFunc}: cDecl(t.base, "(" & star & name & ")")
    else: cDecl(t.base, star & name)
  of tArray: cDecl(t.base, name & "[" & t.size & "]")
  of tFunc:
    var ps: seq[string]
    for p in t.params: ps.add cDecl(p.ty)
    if t.nopt > 0: ps.add "unsigned int"
    if t.cpdef: ps.add "int"
    if t.varargs: ps.add "..."
    if ps.len == 0: ps.add "void"
    cDecl(t.base, name & "(" & ps.join(", ") & ")")
  of tObj, tNull:
    if name.len == 0: "PyObject *" else: "PyObject *" & name
  of tMemView:
    if name.len == 0: "__ntc_memview" else: "__ntc_memview " & name
  else:
    if name.len == 0: q & t.c else: q & t.c & " " & name

proc `$`*(t: Ty): string =
  ## As an error message names it.
  if t == nil: return "?"
  case t.kind
  of tObj:
    if t.cls != nil: t.cls.name
    elif t.builtin.len > 0: t.builtin
    else: "object"
  of tNull: "NULL"
  of tMemView: $t.base & "[:]"
  else: cDecl(t)

proc sameTy*(a, b: Ty): bool =
  if a == nil or b == nil: return a == b
  if a.kind != b.kind: return false
  case a.kind
  of tPtr, tArray, tMemView: sameTy(a.base, b.base)
  of tObj: a.cls == b.cls and a.builtin == b.builtin
  of tFunc: cDecl(a) == cDecl(b)
  else: a.c == b.c

proc subclassOf*(c, base: ClassInfo): bool =
  var c = c
  while c != nil:
    if c == base: return true
    c = c.base
  false

proc root*(c: ClassInfo): ClassInfo =
  result = c
  while result.base != nil: result = result.base

proc findField*(c: ClassInfo; name: string): (ClassInfo, Field) =
  var c = c
  while c != nil:
    if name in c.fields: return (c, c.fields[name])
    c = c.base
  (nil, nil)

proc findCMethod*(c: ClassInfo; name: string): CMethod =
  ## The implementation an instance of exactly `c` runs.
  var c = c
  while c != nil:
    if name in c.cmethods: return c.cmethods[name]
    c = c.base
  nil

proc vtable*(c: ClassInfo): seq[CMethod] =
  ## Every entry of `c`'s vtable, base first, each with the implementation
  ## `c` runs.
  if c.base != nil: result = vtable(c.base)
  for name, m in c.cmethods:
    var at = -1
    for i, r in result:
      if r.name == name: at = i
    if at >= 0: result[at] = m
    else: result.add m

proc defaultExc*(ret: Ty): (ExcKind, string) =
  ## What Cython takes for a C function of its own that says nothing.
  case ret.kind
  of tObj: (xObject, "NULL")
  of tInt, tEnum, tBool:
    (xCheck, "((" & cDecl(ret) & ")-1)")
  of tFloat: (xCheck, "((" & cDecl(ret) & ")-1)")
  of tPtr: (xCheck, "NULL")
  else: (xStar, "")

proc mangle*(s: string): string =
  for ch in s:
    result.add (if ch in {'a'..'z', 'A'..'Z', '0'..'9'}: ch else: '_')

# ---------------------------------------------------------------------------
# modules

proc lookup*(m: ModuleInfo; dotted: string): Entity =
  ## `name` or `alias.name`, as the module's `.pxd` reads it.
  var m = m
  let parts = dotted.split('.')
  for i, p in parts:
    if p notin m.ents: return nil
    let e = m.ents[p]
    if i == parts.high: return e
    if e.kind != enModule: return nil
    m = e.module
  nil

proc resolve*(m: ModuleInfo; te: TypeExpr): Ty

proc namedTy*(m: ModuleInfo; name: string): Ty =
  let s = scalarTy(name)
  if s != nil: return s
  if name == "object": return objTy
  if name notin m.ents:
    if name in exactBuiltins: return builtinTy(name)
    if name in ["type", "complex", "slice"]: return objTy
  let e = m.lookup(name)
  if e == nil: fail "unknown type `" & name & "` in " & m.name & ".pxd"
  case e.kind
  of enType: e.ty
  of enClass: e.cls.ty
  else: fail "`" & name & "` is not a type (" & m.name & ".pxd)"

proc funcTy*(m: ModuleInfo; ret: TypeExpr; params: seq[PxdParam];
             varargs: bool; sig: FuncSig; isExtern: bool;
             self: ClassInfo = nil): Ty =
  result = Ty(kind: tFunc, varargs: varargs, nogil: sig.nogil,
    withGil: sig.withGil)
  result.base = if ret == nil: objTy else: m.resolve(ret)
  for i, p in params:
    var ty: Ty
    if p.typ == nil:
      ty = if i == 0 and self != nil: self.ty else: objTy
    else: ty = m.resolve(p.typ)
    if ty.kind == tVoid: continue   # `(void)`
    if ty.kind == tArray: ty = ptrTo(ty.base)
    result.params.add FParam(name: p.name, ty: ty, hasDefault: p.hasDefault)
    if p.hasDefault and not isExtern: inc result.nopt
  if sig.noexcept: result.exc = xNone
  elif sig.exceptVal == "*": result.exc = xStar
  elif sig.exceptVal.len > 0:
    result.exc = if sig.exceptCheck: xCheck else: xValue
    result.excVal = sig.exceptVal
    if result.excVal.len > 0 and result.excVal[0] in IdentStartChars:
      # a named constant: by its C name
      var scope = m
      var found: Entity
      for part in result.excVal.split('.'):
        found = if scope != nil: scope.ents.getOrDefault(part) else: nil
        scope = if found != nil and found.kind == enModule: found.module else: nil
      if found != nil and found.kind == enVar: result.excVal = found.c
  elif result.base.isObj: (result.exc, result.excVal) = (xObject, "NULL")
  elif isExtern: result.exc = xNone
  else: (result.exc, result.excVal) = defaultExc(result.base)

proc resolve*(m: ModuleInfo; te: TypeExpr): Ty =
  case te.kind
  of tyName: m.namedTy(te.name)
  of tyPtr: ptrTo(m.resolve(te.base))
  of tyConst: constOf(m.resolve(te.base))
  of tyArray: Ty(kind: tArray, base: m.resolve(te.base), size: te.size)
  of tyFunc: m.funcTy(te.base, te.params, te.varargs, te.sig, true)
  of tyMemView:
    Ty(kind: tMemView, base: m.resolve(te.base), contiguous: te.contiguous)

proc newModule(p: Program; name: string): ModuleInfo =
  result = ModuleInfo(name: name, mang: mangle(name))
  p.modules[name] = result

proc load*(p: Program; name: string): ModuleInfo

proc addEnt(m: ModuleInfo; e: Entity) =
  if e.home.len == 0: e.home = m.name
  m.ents[e.name] = e

proc importName(m: ModuleInfo; src: ModuleInfo; name, asname: string) =
  let e = src.ents.getOrDefault(name)
  let local = if asname.len > 0: asname else: name
  if e == nil:
    if src.loading: src.pending.add (name, local, m)
    else: fail "`" & name & "` is not declared in " & src.name & ".pxd"
  else: m.ents[local] = e

proc cimport*(p: Program; m: ModuleInfo; d: PxdDecl) =
  ## `cimport a.b as c` or `from a.b cimport x`, into `m`'s names.
  if d.kind == pdCimport:
    let src = p.load(d.module)
    if src notin m.deps: m.deps.add src
    if d.asname.len > 0 or '.' notin d.module:
      let local = if d.asname.len > 0: d.asname else: d.module
      m.ents[local] = Entity(kind: enModule, name: local, module: src)
    else:
      # `cimport a.b`: `a.b.x`
      var cur = m
      let parts = d.module.split('.')
      for i, part in parts:
        if i == parts.high:
          cur.ents[part] = Entity(kind: enModule, name: part, module: src)
        else:
          if part notin cur.ents:
            cur.ents[part] = Entity(kind: enModule, name: part,
              module: ModuleInfo(name: part, builtin: true, loaded: true))
          cur = cur.ents[part].module
  else:
    let src = p.load(d.module)
    if src notin m.deps: m.deps.add src
    for a in d.aliases:
      # `from pkg cimport module`
      if a.name notin src.ents and p.loader != nil and
          (d.module & "." & a.name in p.modules or
           p.loader(d.module & "." & a.name).len > 0):
        let sub = p.load(d.module & "." & a.name)
        if sub notin m.deps: m.deps.add sub
        let local = if a.asname.len > 0: a.asname else: a.name
        m.ents[local] = Entity(kind: enModule, name: local, module: sub)
      else: m.importName(src, a.name, a.asname)

proc structDef(m: ModuleInfo; ty: Ty): string =
  var lines = @[ty.c & " {"]
  for f in ty.st.fields.values: lines.add "  " & cDecl(f.ty, f.c) & ";"
  if ty.st.fields.len == 0: lines.add "  char __ntc_empty;"
  lines.add "};"
  lines.join("\n")

proc declare*(p: Program; m: ModuleInfo; decls: seq[PxdDecl]; header = "";
              isExtern = false; pass: int) =
  ## Pass 1 names the types; pass 2, with what is cimported at hand, reads
  ## what they hold and the functions and variables.
  for d in decls:
    case d.kind
    of pdCimport, pdFromCimport, pdInclude: discard
    of pdExtern:
      if pass == 1:
        if d.verbatim.len > 0: m.cdecls.add d.verbatim
        if d.header.len > 0 and d.header != "*":
          m.cdecls.add "#include " & (if d.header.startsWith("<"): d.header
                                      else: "\"" & d.header & "\"")
      p.declare(m, d.body, d.header, true, pass)
    of pdCtypedef:
      if pass == 2:
        let target = m.resolve(d.typ)
        var ty = Ty()
        ty[] = target[]
        if target.kind notin {tObj}:
          # A typedef is its own name in C, and its target's kind.
          if not isExtern:
            m.cdecls.add "typedef " & cDecl(target, "__ntc_t_" & m.mang & "_" &
              d.name) & ";"
            ty = Ty(kind: target.kind, c: "__ntc_t_" & m.mang & "_" & d.name,
              rank: target.rank, unsigned: target.unsigned, base: target.base,
              size: target.size, params: target.params, varargs: target.varargs,
              nogil: target.nogil, exc: target.exc, excVal: target.excVal,
              st: target.st)
            if target.kind in {tPtr, tArray, tFunc}: ty = target
          elif target.kind in {tInt, tFloat, tBool, tEnum, tStruct}:
            ty.c = if d.cname.len > 0: d.cname else: d.name
            ty.extTypedef = true
          else:
            # (a pointer or function typedef of a header: used by its name)
            ty = target
        m.addEnt Entity(kind: enType, name: d.name, ty: ty, isExtern: isExtern)
    of pdStruct:
      if pass == 1:
        let key = if d.isUnion: "union " else: "struct "
        var c: string
        if isExtern:
          c = if d.cname.len > 0: d.cname
              elif d.isTypedef: d.name else: key & d.name
        else: c = key & "__ntc_s_" & m.mang & "_" & d.name
        if not (d.name in m.ents and m.ents[d.name].kind == enType and
            m.ents[d.name].ty.kind == tStruct and m.ents[d.name].ty.c == c):
          # (unless a forward declaration has made it already)
          let ty = Ty(kind: tStruct, c: c,
            st: StructInfo(name: d.name, isUnion: d.isUnion))
          m.addEnt Entity(kind: enType, name: d.name, ty: ty, isExtern: isExtern)
          if not isExtern: m.cdecls.add c & ";"
      elif not d.forward:
        let ty = m.ents[d.name].ty
        for f in d.fields:
          ty.st.fields[f.name] = Field(name: f.name, ty: m.resolve(f.typ),
            c: (if f.cname.len > 0: f.cname else: f.name))
        ty.st.complete = true
        if not isExtern: m.cdecls.add m.structDef(ty)
    of pdEnum:
      if pass == 1:
        var ty = intT
        if d.name.len > 0:
          var c: string
          if isExtern:
            c = if d.cname.len > 0: d.cname
                elif d.isTypedef: d.name else: "enum " & d.name
          else: c = "enum __ntc_e_" & m.mang & "_" & d.name
          ty = Ty(kind: tEnum, c: c, rank: 4)
          m.addEnt Entity(kind: enType, name: d.name, ty: ty,
            isExtern: isExtern)
        var items: seq[string]
        for it in d.items:
          let c = if isExtern: (if it.cname.len > 0: it.cname else: it.name)
                  else: "__ntc_e_" & m.mang & "_" & it.name
          m.addEnt Entity(kind: enVar, name: it.name, c: c, ty: ty,
            isExtern: isExtern)
          if not isExtern:
            var v = it.value
            # (a value may name an earlier member)
            for prev in d.items:
              if prev.name == it.name: break
              if v == prev.name: v = "__ntc_e_" & m.mang & "_" & prev.name
            items.add c & (if v.len > 0: " = " & v else: "")
        if not isExtern:
          m.cdecls.add (if d.name.len > 0: ty.c else: "enum") & " { " &
            items.join(", ") & " };"
    of pdClass:
      if pass == 1:
        let cls = ClassInfo(name: d.name, module: m.name,
          mang: m.mang & "_" & d.name)
        cls.ty = Ty(kind: tObj, cls: cls)
        m.classes.add cls
        m.addEnt Entity(kind: enClass, name: d.name, cls: cls, ty: cls.ty)
      else:
        let cls = m.ents[d.name].cls
        if d.base.len > 0 and d.base != "object":
          let b = m.lookup(d.base)
          if b == nil or b.kind != enClass:
            fail "base class `" & d.base & "` of " & d.name & " is unknown"
          cls.base = b.cls
        for f in d.fields:
          cls.fields[f.name] = Field(name: f.name, ty: m.resolve(f.typ),
            c: "f_" & f.name, vis: f.visibility, doc: f.doc)
        for fn in d.methods:
          let ty = m.funcTy(fn.ret, fn.params, fn.varargs, fn.sig, false, cls)
          ty.cpdef = fn.cpdef
          cls.cmethods[fn.name] = CMethod(name: fn.name, ty: ty, owner: cls)
    of pdFunc:
      if pass == 2:
        let fn = d.fn
        let ty = m.funcTy(fn.ret, fn.params, fn.varargs, fn.sig, isExtern)
        let c = if isExtern: (if fn.cname.len > 0: fn.cname else: fn.name)
                else: "__ntc_f_" & m.mang & "_" & fn.name
        let e = Entity(kind: enFunc, name: fn.name, c: c, ty: ty,
          isExtern: isExtern)
        m.addEnt e
        if not isExtern: m.funcs.add e
    of pdVar:
      if pass == 2:
        let c = if isExtern: (if d.cname.len > 0: d.cname else: d.name)
                else: "__ntc_g_" & m.mang & "_" & d.name
        let e = Entity(kind: enVar, name: d.name, c: c, ty: m.resolve(d.typ),
          isExtern: isExtern, writable: true)
        m.addEnt e
        if not isExtern: m.vars.add e

proc cimports(p: Program; m: ModuleInfo; decls: seq[PxdDecl]) =
  for d in decls:
    if d.kind in {pdCimport, pdFromCimport}: p.cimport(m, d)

proc settle*(m: ModuleInfo) =
  ## Each method's place: the class whose vtable first had it.
  for cls in m.classes:
    for name, cm in cls.cmethods:
      cm.intro = cls
      var b = cls.base
      while b != nil:
        if name in b.cmethods: cm.intro = b
        b = b.base

proc expand(p: Program; m: ModuleInfo; decls: seq[PxdDecl]): seq[PxdDecl] =
  ## `include "x.pxd"`: that file's declarations, in its place.
  for d in decls:
    if d.kind != pdInclude:
      result.add d
      continue
    var stem = d.name
    if stem.endsWith(".pxd") or stem.endsWith(".pxi"): stem.setLen stem.len - 4
    stem = stem.replace('/', '.')
    var text = ""
    if p.loader != nil:
      let dot = m.name.rfind('.')
      if dot >= 0: text = p.loader(m.name[0 .. dot] & stem)
      if text.len == 0: text = p.loader(stem)
    if text.len == 0:
      fail "cannot find `" & d.name & "`, which " & m.name & ".pxd includes"
    result.add p.expand(m, parsePxd(text, d.name).decls)

proc loadText*(p: Program; m: ModuleInfo; text: string) =
  var pxd = parsePxd(text, m.name.replace('.', '/') & ".pxd")
  pxd.decls = p.expand(m, pxd.decls)
  m.loading = true
  p.declare(m, pxd.decls, pass = 1)
  p.cimports(m, pxd.decls)
  p.declare(m, pxd.decls, pass = 2)
  m.loading = false
  m.loaded = true
  for (name, local, dest) in m.pending:
    if name notin m.ents:
      fail "`" & name & "` is not declared in " & m.name & ".pxd"
    dest.ents[local] = m.ents[name]
  m.pending.setLen 0
  p.order.add m

proc load*(p: Program; name: string): ModuleInfo =
  if name in p.modules: return p.modules[name]
  result = p.newModule(name)
  var text = stdPxd(name)
  if text.len > 0: result.builtin = true
  elif p.loader != nil: text = p.loader(name)
  if text.len == 0 and not result.builtin:
    # A package, or a module with nothing to declare.
    result.loaded = true
    p.order.add result
    return
  p.loadText(result, text)

proc settleAll*(p: Program) =
  ## Bases are read by then: a method's first class may be another module's.
  var left = toSeq(p.modules.values)
  for m in left: m.settle()
