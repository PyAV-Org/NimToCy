## The C backend: compiles what the translator wrote, a pure-Python `.py`
## and its `.pxd`, to one C file for Python 3.15's limited API with opaque
## objects (abi3t), as Cython would for an API it has no support for.
##
## The module's `.pxd` and those it cimports give the C-level names; the
## `.py` is compiled statement by statement. A Python value lives in a
## `PyObject *` that owns its reference; a C value is a C expression.

import std/[strutils, tables, sets, sequtils]
import ./pyast, ./pyparse, ./pxdparse, ./model

const runtimeH = staticRead("runtime.h")

type
  Val = object
    c: string           ## a C expression without side effects
    ty: Ty
    tmp: string         ## the temporary to give back, "" if none
    owned: bool         ## an object: `tmp` holds a reference of ours
    lit: string         ## a string or bytes literal: its content
    litKind: char       ## 'i', 'f', 's', 'b', 'N' (None), or '\0'

  Local = ref object
    name, c: string
    ty: Ty
    isParam, declared, overflow, nullable: bool
    rebound: bool       ## a parameter the body assigns to
    borrowed: bool      ## a parameter that is the caller's reference still
    seen: seq[Ty]       ## what is assigned to it, while its type is inferred

  ScopeKind = enum scModule, scFunc, scClass

  Cleanup = ref object
    ## What a `return`, `break` or `continue` must run on its way out: a
    ## `finally`, the end of an `except` branch or of a `with`.
    label, why: string
    loops: int          ## the loops around it
    usesRet, usesBrk, usesCont: bool

  Loop = object
    brk, cont: string
    cleanups: int       ## the cleanups around it

  FnKind = enum fkDef, fkCfunc, fkCcall

  PInfo = object
    name: string
    ty: Ty
    default: Expr
    orNone, annotated: bool
    kind: int           ## 0 positional-only, 1 normal, 2 keyword-only

  FuncInfo = ref object
    node: Stmt
    name, qual, cbody, cwrap: string
    kind: FnKind
    cls: ClassInfo      ## a method of this extension type
    pyclass: string     ## a method of this plain class: its C variable
    ty: Ty              ## how C calls it
    params: seq[PInfo]
    vararg, kwarg: string
    isGen, isStatic, isClassMethod, isProperty, nogil: bool
    inline, nested: bool
    setterOf: string
    others: seq[Expr]   ## decorators that are applied as Python does
    captures: seq[Local]
    cells: Table[string, string]   ## of its captures, those that are cells:
                                   ## each one's C struct (see `cellsOf`)
    ent: Entity

  Fn = ref object
    kind: ScopeKind
    info: FuncInfo
    qual: string
    locals: Table[string, Local]
    order: seq[Local]
    globals: HashSet[string]
    cells: Table[string, string]
      ## its variables that a nested function declares `nonlocal`: each
      ## kept in a box (its cell, `__ntc_cl_<name>`), whose C struct this is
    ret: Ty
    exc: ExcKind
    excVal: string
    body, decls: seq[string]
    freeTmps: Table[string, seq[string]]
    tmpKey: Table[string, string]   ## each temporary's declared type
    objTmps: seq[string]
    builders: Table[string, string]   ## a `str` local that `+=` builds: the
                                      ## C list of what it has yet to join
    touched: seq[HashSet[string]]
    deferred: seq[Val]
    flushBase: int      ## `flush` leaves the first so many of them
    labels, tmps: int
    errLabel: string
    cleanups: seq[Cleanup]
    loops: seq[Loop]
    cls: ClassInfo
    ns: string          ## scClass: the namespace
    pyclassVar: string  ## a method of a plain class: where the class is
    isGen: bool
    resumes: int
    nogil: int          ## > 0: the GIL is released
    nogilFn: bool
    ind: int
    dry: bool
    parent: Fn
    handling: int       ## > 0: in an `except` branch
    selfName: string
    bound: HashSet[string]   ## locals surely bound here: read with no check
    unsure: int         ## > 0: in a `try` or `with`, where what its body
                        ## binds may not be (an exception's way out)

  Gen* = ref object
    prog: Program
    addressing: bool    ## the value being made is `cython.address`'s
    m: ModuleInfo
    modName, pyFile: string
    srcLines: seq[string]
    consts: OrderedTable[string, string]
    constDefs: seq[string]
    setup: seq[string]      ## C run once, after the constants are made
    top: seq[string]        ## C at file level: functions
    protos: seq[string]
    fn: Fn
    funcs: Table[string, FuncInfo]     ## the module's functions, by name
    methods: Table[string, FuncInfo]   ## "Class.name"
    pyGlobals: HashSet[string]         ## names the module itself binds
    classes: seq[ClassInfo]            ## its extension types, in order
    classNodes: Table[string, Stmt]
    statics: Table[string, seq[FuncInfo]]  ## an extension type's static
                                           ## methods, by its name
    modVars: seq[Entity]               ## C variables the .py alone declares
    counter: int
    structConv: HashSet[string]
    inferring: bool
    pinned: Table[pointer, Val]   ## expressions already evaluated

const
  objBuiltinTypes = {"list": "PyList_Type", "dict": "PyDict_Type",
    "str": "PyUnicode_Type", "bytes": "PyBytes_Type", "tuple": "PyTuple_Type",
    "set": "PySet_Type", "frozenset": "PyFrozenSet_Type",
    "bytearray": "PyByteArray_Type", "int": "PyLong_Type",
    "float": "PyFloat_Type", "bool": "PyBool_Type", "type": "PyType_Type",
    "object": "PyBaseObject_Type", "complex": "PyComplex_Type",
    "memoryview": "PyMemoryView_Type", "slice": "PySlice_Type",
    "range": "PyRange_Type"}.toTable

proc cstr(s: string): string =
  ## A C string literal of these bytes.
  result = "\""
  for ch in s:
    case ch
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of ' ', '!', '#'..'>', '@'..'[', ']'..'~': result.add ch
    else: result.add "\\" & toOct(ord(ch), 3)
  result.add "\""

proc isIdent(s: string): bool =
  s.len > 0 and s[0] notin {'0'..'9'} and s.allIt(it in {'a'..'z', 'A'..'Z',
    '0'..'9', '_'})

proc err(e: Expr | Stmt; msg: string) {.noreturn.} =
  fail "(" & $e.line & ", " & $e.col & ") Error: " & msg

# ---------------------------------------------------------------------------
# constants

proc konst(g: Gen; kind: char; s: string): string =
  ## The C variable of a constant made when the module starts.
  let key = kind & s
  if key in g.consts: return g.consts[key]
  result =
    if kind == 'n' and isIdent(s) and s.len < 60: "__ntc_n_" & s
    else: "__ntc_k" & $g.consts.len
  g.consts[key] = result
  g.constDefs.add "{&" & result & ", '" & kind & "', " & cstr(s) & ", " &
    $s.len & "},"

proc name(g: Gen; s: string): string = g.konst('n', s)

const builtinTypeObjs = {"list": "PyList_Type", "dict": "PyDict_Type",
  "str": "PyUnicode_Type", "bytes": "PyBytes_Type", "set": "PySet_Type",
  "tuple": "PyTuple_Type", "bytearray": "PyByteArray_Type"}

proc typeMethod(g: Gen; builtin, meth: string): string =
  ## A builtin type's own method, looked up once when the module starts (or
  ## NULL, for one the type has not: the call then asks by name)
  let key = "M" & builtin & "." & meth
  if key in g.consts: return g.consts[key]
  result = "__ntc_k" & $g.consts.len
  g.consts[key] = result
  var tobj = ""
  for (b, t) in builtinTypeObjs:
    if b == builtin: tobj = t
  g.setup.add result & " = PyObject_GetAttr((PyObject *)&" & tobj & ", " &
    g.name(meth) & "); if (!" & result & ") PyErr_Clear();"

proc kwTuple(g: Gen; names: seq[string]): string =
  let key = "T" & names.join(",")
  if key in g.consts: return g.consts[key]
  result = "__ntc_k" & $g.consts.len
  g.consts[key] = result
  g.setup.add result & " = PyTuple_Pack(" & $names.len & ", " &
    names.mapIt(g.name(it)).join(", ") & "); if (!" & result & ") return -1;"

proc constTuple(g: Gen; e: Expr): string =
  ## A tuple of literals (and of such tuples), made once when the module
  ## starts, as Python and Cython make one; "" for any other.
  var items: seq[string]
  for a in e.list:
    let item =
      case a.kind
      of ekInt: g.konst('i', a.s)
      of ekFloat: g.konst('f', a.s)
      of ekStr: g.konst('s', a.s)
      of ekBytes: g.konst('b', a.s)
      of ekConst:
        case a.s
        of "None": "Py_None"
        of "True": "Py_True"
        of "False": "Py_False"
        else: "Py_Ellipsis"
      of ekTuple:
        if a.list.len == 0: "__ntc_empty_tuple" else: g.constTuple(a)
      else: ""
    if item.len == 0: return ""
    items.add item
  let key = "K" & items.join(",")
  if key in g.consts: return g.consts[key]
  result = "__ntc_k" & $g.consts.len
  g.consts[key] = result
  g.setup.add result & " = PyTuple_Pack(" & $items.len & ", " &
    items.join(", ") & "); if (!" & result & ") return -1;"

# ---------------------------------------------------------------------------
# output and temporaries

proc ln(g: Gen; s: string) =
  g.fn.body.add repeat("  ", g.fn.ind) & s

proc open(g: Gen; s: string) =
  g.ln s
  inc g.fn.ind

proc close(g: Gen; s = "}") =
  dec g.fn.ind
  g.ln s

proc label(g: Gen; stem: string): string =
  inc g.fn.labels
  "__ntc_L" & stem & $g.fn.labels

proc slot(g: Gen; decl, name: string; init = ""): string =
  ## Declares a variable of the function; in a generator, one of its frame.
  if g.fn.isGen:
    g.fn.decls.add decl & ";"
    "__ntc_F->" & name
  else:
    g.fn.decls.add decl & (if init.len > 0: " = " & init else: "") & ";"
    name

proc newTmp(g: Gen; ty: Ty): string =
  let key = cDecl(ty)
  if key in g.fn.freeTmps and g.fn.freeTmps[key].len > 0:
    result = g.fn.freeTmps[key].pop()
  else:
    inc g.fn.tmps
    let n = "__ntc_t" & $g.fn.tmps
    result = g.slot(cDecl(ty, n), n, (if ty.kind in {tObj, tNull}: "NULL" else: ""))
    g.fn.tmpKey[result] = key
    if ty.kind == tObj: g.fn.objTmps.add result
  if ty.kind == tObj:
    for t in g.fn.touched.mitems: t.incl result

proc freeTmp(g: Gen; tmp: string; ty: Ty) =
  ## (by the type it was declared with, whatever it was last read as)
  g.fn.freeTmps.mgetOrPut(g.fn.tmpKey.getOrDefault(tmp, cDecl(ty)), @[]).add tmp

proc release(g: Gen; v: Val) =
  ## Done with a value: gives its temporary back, and its reference.
  if v.tmp.len == 0: return
  if v.owned: g.ln "Py_DECREF(" & v.tmp & "); " & v.tmp & " = NULL;"
  g.freeTmp(v.tmp, (if v.owned: objTy else: v.ty))

proc later(g: Gen; v: Val) =
  ## Done with it when the statement is: something still points into it.
  if v.tmp.len > 0: g.fn.deferred.add v

proc flush(g: Gen) =
  while g.fn.deferred.len > g.fn.flushBase: g.release(g.fn.deferred.pop())

proc enter(g: Gen): int =
  ## The start of C that may not run (a branch of `a if c else b`, say):
  ## what it holds on to, it must give back before it ends.
  result = g.fn.flushBase
  g.fn.flushBase = g.fn.deferred.len

proc leave(g: Gen; base: int) =
  g.flush()
  g.fn.flushBase = base

proc fail(g: Gen; line: int): string =
  ## C that leaves for the place errors are handled.
  "{ __ntc_ln = " & $line & "; goto " & g.fn.errLabel & "; }"

proc chk(g: Gen; cond: string; line: int) =
  g.ln "if (__ntc_unlikely(" & cond & ")) " & g.fail(line)

proc objTmp(g: Gen; code: string; line: int; ty: Ty = nil): Val =
  ## A new reference that `code` gives (NULL if it raised), in a temporary.
  let t = g.newTmp(objTy)
  g.ln t & " = " & code & ";"
  g.chk("!" & t, line)
  Val(c: t, ty: (if ty == nil: objTy else: ty), tmp: t, owned: true)

proc cTmp(g: Gen; code: string; ty: Ty): Val =
  let t = g.newTmp(ty)
  g.ln t & " = " & code & ";"
  Val(c: t, ty: ty, tmp: t)

proc errOccurred(g: Gen): string =
  if g.fn.nogil > 0 or g.fn.nogilFn: "__ntc_occurred_nogil()"
  else: "PyErr_Occurred()"

# ---------------------------------------------------------------------------
# names of an extension type's C side

proc tyVar(c: ClassInfo): string = "__ntc_T_" & c.mang
proc offVar(c: ClassInfo): string = "__ntc_O_" & c.mang
proc data(c: ClassInfo; obj: string): string =
  "__ntc_D_" & c.mang & "(" & obj & ")"
proc vtab(c: ClassInfo; obj: string): string =
  data(c.root, obj) & "->__ntc_vtab"

proc typeObj(g: Gen; ty: Ty): string =
  ## The type object of a declared Python type, "" for any object.
  if ty.cls != nil: "(PyObject *)" & tyVar(ty.cls)
  elif ty.builtin.len > 0: "(PyObject *)&" & objBuiltinTypes[ty.builtin]
  else: ""

proc cref(g: Gen; ent: Entity): string =
  ## How this module's C reaches a C function or variable: its own by
  ## name, another module's through the pointer it is given at import.
  if ent.isExtern or ent.home == g.m.name: return ent.c
  if ent.c.startsWith("__ntc_f_"): "(*__ntc_pf_" & ent.c[8 .. ^1] & ")"
  elif ent.c.startsWith("__ntc_g_"): "(*__ntc_pg_" & ent.c[8 .. ^1] & ")"
  else: ent.c


include ./gexpr
include ./gstmt
include ./gdecl
