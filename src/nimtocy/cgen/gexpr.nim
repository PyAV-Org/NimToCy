## Expressions. (Included by gen.nim.)

proc expr(g: Gen; e: Expr; want: Ty = nil): Val
proc cond(g: Gen; e: Expr): Val
proc stmts(g: Gen; body: seq[Stmt])
proc assignTo(g: Gen; target: Expr; v: Val; line: int)
proc forLoop(g: Gen; target, iter: Expr; line: int; body: proc ();
             orelse: seq[Stmt] = @[])
proc makeFunction(g: Gen; node: Stmt; lambda: Expr = nil): Val
proc structToPy(g: Gen; ty: Ty): string
proc structFromPy(g: Gen; ty: Ty): string

proc findLocal(g: Gen; name: string): Local =
  if g.fn.kind == scFunc and name notin g.fn.globals:
    return g.fn.locals.getOrDefault(name)
  nil

proc entity(g: Gen; e: Expr): Entity =
  ## The C-level thing an expression names, nil if it names none.
  case e.kind
  of ekName:
    if g.findLocal(e.s) != nil: nil else: g.m.ents.getOrDefault(e.s)
  of ekAttr:
    let b = g.entity(e.a)
    if b != nil and b.kind == enModule: b.module.ents.getOrDefault(e.s)
    elif b != nil and b.kind == enType and b.ty.kind == tEnum:
      # `Color.red`: the item, which its module declares beside the type
      let home =
        if e.a.kind == ekAttr:
          let pm = g.entity(e.a.a)
          if pm != nil and pm.kind == enModule: pm.module else: g.m
        else: g.m
      let item = home.ents.getOrDefault(e.s)
      if item != nil and item.kind == enVar and item.ty == b.ty: item else: nil
    else: nil
  else: nil

proc isCython(e: Expr; name: string): bool =
  e.kind == ekAttr and e.s == name and e.a.kind == ekName and e.a.s == "cython"

proc annTy(g: Gen; e: Expr): Ty =
  ## The type an annotation names, nil when it names none the backend knows
  ## (a Python class, say: any object then).
  if e == nil: return nil
  case e.kind
  of ekName:
    case e.s
    of "object": return objTy
    of "float": return doubleTy
    of "int", "bool", "complex", "type": return nil
    else: discard
    let ent = g.entity(e)
    if ent != nil:
      if ent.kind == enType: return ent.ty
      if ent.kind == enClass: return ent.cls.ty
      return nil
    if e.s in exactBuiltins and e.s notin g.pyGlobals: return builtinTy(e.s)
    nil
  of ekAttr:
    if e.a.kind == ekName and e.a.s == "cython": return cythonTy(e.s)
    let ent = g.entity(e)
    if ent != nil and ent.kind == enType: ent.ty
    elif ent != nil and ent.kind == enClass: ent.cls.ty
    else: nil
  of ekSubscript:
    if e.a.isCython("pointer"):
      let b = g.annTy(e.b)
      if b == nil: err(e, "pointer to an unknown type")
      return ptrTo(b)
    if e.a.isCython("const"):
      let b = g.annTy(e.b)
      if b == nil: err(e, "const of an unknown type")
      return constOf(b)
    let b = g.annTy(e.a)
    if b == nil: return nil
    if b.kind == tObj and b.builtin == "tuple" and b.cls == nil and
        e.b.kind == ekTuple and e.b.list.len > 0:
      # `tuple[cython.int, cython.double]`: a ctuple, when each is a scalar
      var items: seq[Ty]
      for it in e.b.list:
        let t = g.annTy(it)
        if t == nil or t.kind notin {tInt, tFloat, tBool}: return b
        items.add t
      return Ty(kind: tObj, builtin: "tuple", items: items)
    if b.kind == tObj: return b            # `list[T]`
    if e.b.kind == ekSlice:
      return Ty(kind: tMemView, base: b,
        contiguous: e.b.c != nil)
    if e.b.kind == ekInt: return Ty(kind: tArray, base: b, size: e.b.s)
    let n = g.entity(e.b)
    if n != nil and n.kind == enVar:
      return Ty(kind: tArray, base: b, size: n.c)
    nil
  of ekBin:
    if e.s != "|": return nil
    let noneL = e.a.kind == ekConst and e.a.s == "None"
    let noneR = e.b.kind == ekConst and e.b.s == "None"
    if noneL or noneR:
      let t = g.annTy(if noneL: e.b else: e.a)
      if t == nil: return nil
      result = Ty()
      result[] = t[]
      result.orNone = true
      return
    nil
  else: nil

proc promote(a, b: Ty): Ty =
  ## C's result type of an arithmetic operator.
  if a.kind == tFloat or b.kind == tFloat:
    if a.kind != tFloat: return b
    if b.kind != tFloat: return a
    return if a.rank >= b.rank: a else: b
  let ra = if a.kind == tInt: a.rank else: 4
  let rb = if b.kind == tInt: b.rank else: 4
  if ra < 4 and rb < 4: return intT
  if ra > rb: (if a.kind == tInt: a else: intT)
  elif rb > ra: (if b.kind == tInt: b else: intT)
  elif a.kind == tInt and a.unsigned: a
  elif b.kind == tInt: b
  elif a.kind == tInt: a
  else: intT

proc truthFn(ty: Ty): string =
  ## The function that says whether an object of `ty` is true.
  case ty.builtin
  of "str", "list", "tuple", "dict": "__ntc_truth_" & ty.builtin
  else: "__ntc_truth"

proc intLit(s: string): Val =
  ## An integer literal: C's, when C has such a number.
  var ty = intT
  var c = s
  if s.len > 19 or (s.len == 19 and s > "9223372036854775807"):
    if s.len < 20 or (s.len == 20 and s <= "18446744073709551615"):
      ty = intTy("unsigned long long", 8, true)
      c = s & "ULL"
    else:
      return Val(c: "", ty: objTy, lit: s, litKind: 'I')
  elif s.len > 10 or (s.len == 10 and s > "2147483647"):
    ty = intTy("long long", 8)
    c = s & "LL"
  Val(c: c, ty: ty, lit: s, litKind: 'i')

proc own(g: Gen; v: Val): Val =
  ## The value in a temporary that holds a reference of its own.
  if v.owned: return v
  let t = g.newTmp(objTy)
  g.ln t & " = Py_NewRef(" & v.c & ");"
  Val(c: t, ty: v.ty, tmp: t, owned: true)

proc move(g: Gen; v: Val; dst: string) =
  ## `dst` takes the value over, with a reference of its own.
  if v.owned:
    g.ln dst & " = " & v.c & "; " & v.tmp & " = NULL;"
    g.freeTmp(v.tmp, objTy)
  else:
    g.ln dst & " = Py_NewRef(" & v.c & ");"
    g.release(v)

proc toObj(g: Gen; v: Val; line: int): Val =
  ## The value as a Python object.
  case v.ty.kind
  of tObj:
    if v.litKind == 'I': return Val(c: g.konst('i', v.lit), ty: objTy)
    return v
  of tInt, tEnum:
    if v.litKind == 'i': return Val(c: g.konst('i', v.lit), ty: objTy)
    if v.ty.isUcs4:
      return g.objTmp("PyUnicode_FromOrdinal((int)" & v.c & ")", line)
    result = g.objTmp("__NTC_FROM_INT(" & cDecl(v.ty) & ", " & v.c & ")", line)
  of tFloat:
    if v.litKind == 'f': return Val(c: g.konst('f', v.lit), ty: objTy)
    result = g.objTmp("PyFloat_FromDouble((double)" & v.c & ")", line)
  of tBool:
    if v.c == "1": return Val(c: "Py_True", ty: objTy)
    if v.c == "0": return Val(c: "Py_False", ty: objTy)
    result = g.objTmp("PyBool_FromLong(" & v.c & ")", line)
  of tPtr, tArray:
    if not v.ty.isCStr:
      fail "(" & $line & ", 0) Error: cannot convert `" & $v.ty &
        "` to a Python object"
    if g.prog.cStringStr:
      result = g.objTmp("__ntc_str_from((const char *)" & v.c & ", -1)", line,
        strTy)
    else:
      result = g.objTmp("PyBytes_FromString((const char *)" & v.c & ")", line,
        bytesTy)
  of tStruct:
    result = g.objTmp(g.structToPy(v.ty) & "(&" & v.c & ")", line)
  of tMemView:
    result = g.objTmp("__ntc_mv_object(&" & v.c & ")", line)
  else:
    fail "(" & $line & ", 0) Error: cannot convert `" & $v.ty &
      "` to a Python object"
  g.release(v)

proc compatible(v: Val; to: Ty): bool =
  ## An object known to be what `to` asks for, without asking it.
  if to.isGeneric or v.litKind == 'N': return true
  if to.cls != nil: return v.ty.cls != nil and subclassOf(v.ty.cls, to.cls)
  v.ty.builtin == to.builtin

proc cstrTo(g: Gen; s, n, kind: string; line: int): Val =
  ## A C string (`n` bytes of it, or "" for all up to its NUL) as the Python
  ## string type asked for.
  let size = if n.len > 0: n else: "(Py_ssize_t)strlen((const char *)" & s & ")"
  case kind
  of "str":
    g.objTmp("__ntc_str_from((const char *)" & s & ", " &
      (if n.len > 0: n else: "-1") & ")", line, strTy)
  of "bytearray":
    g.objTmp("PyByteArray_FromStringAndSize((const char *)" & s & ", " & size &
      ")", line, builtinTy("bytearray"))
  else:
    g.objTmp("PyBytes_FromStringAndSize((const char *)" & s & ", " & size & ")",
      line, bytesTy)

proc coerce(g: Gen; v: Val; to: Ty; line: int): Val =
  ## The value as a `to`, converted as Cython converts.
  if to == nil: return v
  let at = "(" & $line & ", 0) Error: "
  case to.kind
  of tObj:
    if to.items.len > 0:
      # a ctuple: a tuple of its size, each item converted as Cython does
      let o = g.toObj(v, line)
      g.chk("__ntc_ctuple_check(" & o.c & ", " & $to.items.len & ") < 0", line)
      var items: seq[Val]
      for i, t in to.items:
        let item = Val(c: "PyTuple_GetItem(" & o.c & ", " & $i & ")", ty: objTy)
        items.add g.toObj(g.coerce(item, t, line), line)
      result = g.objTmp("PyTuple_Pack(" & $items.len & ", " &
        items.mapIt(it.c).join(", ") & ")", line, to)
      for it in items: g.release(it)
      g.release(o)
      return
    if v.ty.kind == tPtr and v.ty.isCStr and
        to.builtin in ["bytes", "str", "bytearray"]:
      result = g.cstrTo(v.c, "", to.builtin, line)
      g.release(v)
      return
    result = g.toObj(v, line)
    if not compatible(result, to):
      g.chk((if to.cls != nil: "__ntc_typetest(" else: "__ntc_exacttest(") &
        result.c & ", " & g.typeObj(to) & ") < 0", line)
    result.ty = to
  of tInt, tEnum:
    case v.ty.kind
    of tInt, tEnum, tBool, tFloat:
      if sameTy(v.ty, to): return v
      result = Val(c: "((" & cDecl(to) & ")" & v.c & ")", ty: to, tmp: v.tmp,
        lit: v.lit, litKind: v.litKind)
      if v.litKind == 'i': result.c = v.c
    of tObj:
      let o = g.toObj(v, line)
      let t = g.newTmp(to)
      if to.isUcs4:
        g.chk("__ntc_as_ucs4(" & o.c & ", &" & t & ") < 0", line)
      else:
        g.ln "__NTC_AS_INT(" & cDecl(to) & ", " & o.c & ", " & t & ", " &
          g.fail(line) & ");"
      g.release(o)
      result = Val(c: t, ty: to, tmp: t)
    else: fail at & "cannot convert `" & $v.ty & "` to `" & $to & "`"
  of tFloat:
    case v.ty.kind
    of tInt, tEnum, tBool, tFloat:
      if sameTy(v.ty, to): return v
      result = Val(c: "((" & cDecl(to) & ")" & v.c & ")", ty: to, tmp: v.tmp)
    of tObj:
      let o = g.toObj(v, line)
      let t = g.newTmp(to)
      g.ln t & " = (" & cDecl(to) & ")PyFloat_AsDouble(" & o.c & ");"
      g.chk(t & " == (" & cDecl(to) & ")-1 && PyErr_Occurred()", line)
      g.release(o)
      result = Val(c: t, ty: to, tmp: t)
    else: fail at & "cannot convert `" & $v.ty & "` to `" & $to & "`"
  of tBool:
    case v.ty.kind
    of tBool: result = v
    of tInt, tEnum, tFloat:
      result = Val(c: "(" & v.c & " != 0)", ty: to, tmp: v.tmp)
    of tPtr, tArray, tFunc:
      result = Val(c: "(" & v.c & " != NULL)", ty: to, tmp: v.tmp)
    of tNull: result = Val(c: "0", ty: to)
    of tObj:
      let o = g.toObj(v, line)
      let t = g.newTmp(intT)
      g.ln t & " = " & truthFn(v.ty) & "(" & o.c & ");"
      g.chk(t & " < 0", line)
      g.release(o)
      result = Val(c: t, ty: to, tmp: t)
    else: fail at & "cannot convert `" & $v.ty & "` to a bool"
    result.ty = to
  of tPtr, tFunc:
    case v.ty.kind
    of tNull: result = Val(c: "NULL", ty: to)
    of tPtr, tArray, tFunc:
      if sameTy(v.ty, to): return v
      result = Val(c: "((" & cDecl(to) & ")" & v.c & ")", ty: to, tmp: v.tmp)
    of tObj:
      if v.litKind in {'s', 'b'}:
        return Val(c: "((" & cDecl(to) & ")" & cstr(v.lit) & ")", ty: to)
      if not to.isCStr and to.base.kind != tVoid:
        fail at & "cannot convert a Python object to `" & $to & "`"
      # The pointer is into the object: it must live as long.
      let t = g.newTmp(to)
      g.ln t & " = (" & cDecl(to) & ")" & (if g.prog.cStringUtf8 and
        to.isCStr: "__ntc_as_cstring_u(" else: "__ntc_as_cstring(") & v.c & ");"
      g.chk("!" & t, line)
      g.later(v)
      result = Val(c: t, ty: to, tmp: t)
    of tInt:
      if v.litKind == 'i' and v.lit == "0": result = Val(c: "NULL", ty: to)
      else: fail at & "cannot convert `" & $v.ty & "` to `" & $to & "`"
    else: fail at & "cannot convert `" & $v.ty & "` to `" & $to & "`"
  of tStruct:
    if v.ty.kind == tStruct: return v
    if v.ty.kind != tObj:
      fail at & "cannot convert `" & $v.ty & "` to `" & $to & "`"
    let t = g.newTmp(to)
    g.chk(g.structFromPy(to) & "(" & v.c & ", &" & t & ") < 0", line)
    g.release(v)
    result = Val(c: t, ty: to, tmp: t)
  of tArray:
    if v.ty.kind in {tArray, tPtr}: return v
    fail at & "cannot convert `" & $v.ty & "` to `" & $to & "`"
  of tMemView:
    if v.ty.kind == tMemView: return v
    let o = g.toObj(v, line)
    let t = g.newTmp(to)
    g.chk("__ntc_mv_get(" & o.c & ", &" & t & ", sizeof(" & cDecl(to.base) &
      "), " & (if to.base.isConst: "0" else: "1") & ") < 0", line)
    g.release(o)
    # (a view for the statement: what keeps it takes its own reference)
    let keep = g.newTmp(objTy)
    g.ln keep & " = " & t & ".obj;"
    g.later(Val(c: keep, ty: objTy, tmp: keep, owned: true))
    g.later(Val(c: t, ty: to, tmp: t))
    result = Val(c: t, ty: to)
  of tVoid:
    result = v
  of tNull:
    result = v

proc truthOf(g: Gen; v: Val; line: int): Val = g.coerce(v, boolTy, line)

# ---------------------------------------------------------------------------
# names

proc loadName(g: Gen; e: Expr): Val =
  # (Cython's names for Python 2's string types are still its builtins)
  let name = if e.s in ["basestring", "unicode"] and g.findLocal(e.s) == nil and
      e.s notin g.m.ents and e.s notin g.pyGlobals: "str" else: e.s
  let l = g.findLocal(name)
  if l != nil:
    if l.ty.isObj and l.nullable and name notin g.fn.bound:
      g.ln "if (__ntc_unlikely(!" & l.c & ")) { __ntc_unbound(" & cstr(name) &
        "); " & g.fail(e.line)[2 .. ^1]
    return Val(c: l.c, ty: l.ty)
  if g.fn.kind == scClass and name notin g.m.ents:
    return g.objTmp("__ntc_class_name(" & g.fn.ns & ", " & g.name(name) & ")",
      e.line)
  let ent = g.m.ents.getOrDefault(name)
  if ent != nil:
    case ent.kind
    of enVar:
      if ent.ty.isObj:
        let v = Val(c: g.cref(ent), ty: ent.ty)
        g.ln "if (__ntc_unlikely(!" & g.cref(ent) & ")) { __ntc_unbound(" &
          cstr(name) & "); " & g.fail(e.line)[2 .. ^1]
        return g.own(v)
      return Val(c: g.cref(ent), ty: ent.ty)
    of enFunc: return Val(c: g.cref(ent), ty: ent.ty)
    of enClass:
      return Val(c: "(PyObject *)" & tyVar(ent.cls), ty: objTy)
    of enType, enModule:
      err(e, "`" & name & "` is a C type or module, not a value")
  if name in objBuiltinTypes and name notin g.pyGlobals:
    return Val(c: "(PyObject *)&" & objBuiltinTypes[name], ty: objTy)
  if name in g.pyGlobals or g.fn.kind != scFunc:
    return g.objTmp("__ntc_global(" & g.name(name) & ")", e.line)
  g.objTmp("__ntc_global(" & g.name(name) & ")", e.line)

# ---------------------------------------------------------------------------
# operators

const
  numOps = {"+": "PyNumber_Add", "-": "PyNumber_Subtract",
    "*": "PyNumber_Multiply", "/": "PyNumber_TrueDivide",
    "//": "PyNumber_FloorDivide", "%": "PyNumber_Remainder",
    "<<": "PyNumber_Lshift", ">>": "PyNumber_Rshift", "&": "PyNumber_And",
    "|": "PyNumber_Or", "^": "PyNumber_Xor",
    "@": "PyNumber_MatrixMultiply"}.toTable
  cmpOps = {"==": "Py_EQ", "!=": "Py_NE", "<": "Py_LT", "<=": "Py_LE",
    ">": "Py_GT", ">=": "Py_GE"}.toTable

proc zeroCheck(g: Gen; b: Val; line: int; msg: string) =
  if (b.litKind in {'i', 'f'} and b.lit.strip(chars = {'0', '.'}).len > 0):
    return
  g.ln "if (__ntc_unlikely(" & b.c & " == 0)) { __ntc_zero_div(" & cstr(msg) &
    "); " & g.fail(line)[2 .. ^1]

proc intWithC(g: Gen; o, c: Val): bool =
  ## `o` an object that may be an int, and `c` a C integer that fits a long long
  o.ty.isObj and o.ty.cls == nil and o.ty.builtin in ["", "int"] and
    c.ty.kind == tInt and not c.ty.isUcs4 and (not c.ty.unsigned or c.ty.rank < 8)

proc binop(g: Gen; op: string; a, b: Val; line: int; inplace = false;
           cdiv = false): Val =
  ## `a op b`. Gives back what `a` and `b` held. With `cdiv`, `//` and `%`
  ## of numbers are C's: they truncate, and check nothing.
  let at = "(" & $line & ", 0) Error: "
  if a.ty.isNum and b.ty.isNum and op != "@":
    var ty = promote(a.ty, b.ty)
    var c: string
    case op
    of "+", "-", "*":
      c = "(" & a.c & " " & op & " " & b.c & ")"
    of "/":
      g.zeroCheck(b, line, "float division")
      if ty.kind != tFloat: ty = doubleTy
      c = "((" & cDecl(ty) & ")" & a.c & " / (" & cDecl(ty) & ")" & b.c & ")"
    of "//":
      if not cdiv: g.zeroCheck(b, line, "integer division or modulo by zero")
      if ty.kind == tFloat: c = "floor(" & a.c & " / " & b.c & ")"
      elif ty.unsigned or cdiv:
        c = "((" & cDecl(ty) & ")" & a.c & " / (" & cDecl(ty) & ")" & b.c & ")"
      else:
        c = "((" & cDecl(ty) & ")__ntc_fdiv(" & a.c & ", " & b.c & "))"
    of "%":
      if not cdiv: g.zeroCheck(b, line, "integer division or modulo by zero")
      if ty.kind == tFloat:
        c = if cdiv: "fmod(" & a.c & ", " & b.c & ")"
            else: "__ntc_dmod(" & a.c & ", " & b.c & ")"
      elif ty.unsigned or cdiv:
        c = "((" & cDecl(ty) & ")" & a.c & " % (" & cDecl(ty) & ")" & b.c & ")"
      else:
        c = "((" & cDecl(ty) & ")__ntc_fmod(" & a.c & ", " & b.c & "))"
    of "**":
      if ty.kind != tFloat and b.litKind == 'i':
        c = "((" & cDecl(ty) & ")__ntc_ipow(" & a.c & ", " & b.c & "))"
      else:
        ty = doubleTy
        c = "pow((double)" & a.c & ", (double)" & b.c & ")"
    of "<<", ">>", "&", "|", "^":
      if ty.kind == tFloat: fail at & "`" & op & "` of a float"
      c = "(" & a.c & " " & op & " " & b.c & ")"
    else: fail at & "unknown operator " & op
    # One temporary carries the result when both operands had one.
    result = Val(c: c, ty: ty, tmp: a.tmp)
    if a.tmp.len > 0 and b.tmp.len > 0:
      let r = g.cTmp(c, ty)
      g.release(a)
      g.release(b)
      return r
    if a.tmp.len == 0: result.tmp = b.tmp
    return
  if op in ["+", "-"] and a.ty.kind in {tPtr, tArray} and b.ty.isIntLike:
    let ty = if a.ty.kind == tArray: ptrTo(a.ty.base) else: a.ty
    result = g.cTmp("(" & a.c & " " & op & " " & b.c & ")", ty)
    g.release(a)
    g.release(b)
    return
  if op == "-" and a.ty.kind in {tPtr, tArray} and b.ty.kind in {tPtr, tArray}:
    result = g.cTmp("(" & a.c & " - " & b.c & ")", ssizeTy)
    g.release(a)
    g.release(b)
    return
  # an object and a C integer: an int's in C, as Cython has it
  if op in ["+", "-"] and (g.intWithC(a, b) or g.intWithC(b, a)):
    let cFirst = not a.ty.isObj
    let (o, c) = if cFirst: (b, a) else: (a, b)
    result = g.objTmp("__ntc_add_ll(" & o.c & ", (long long)" & c.c & ", " &
      (if op == "-": "1" else: "0") & ", " & (if cFirst: "1" else: "0") & ")", line)
    g.release(b)
    g.release(a)
    return
  let oa = g.toObj(a, line)
  let ob = g.toObj(b, line)
  var fn: string
  if op == "**":
    fn = if inplace: "PyNumber_InPlacePower" else: "PyNumber_Power"
    result = g.objTmp(fn & "(" & oa.c & ", " & ob.c & ", Py_None)", line)
  elif op == "+" and not inplace and oa.ty.builtin == "str" and
      ob.ty.builtin == "str":
    result = g.objTmp("PyUnicode_Concat(" & oa.c & ", " & ob.c & ")", line, strTy)
  else:
    if op notin numOps: fail at & "unknown operator " & op
    fn = numOps[op]
    if inplace: fn = fn.replace("PyNumber_", "PyNumber_InPlace")
    result = g.objTmp(fn & "(" & oa.c & ", " & ob.c & ")", line)
  if oa.ty.builtin == "str" and ob.ty.builtin == "str" and op == "+":
    result.ty = strTy
  g.release(ob)
  g.release(oa)

proc cmp2(g: Gen; op: string; a, b: Val; line: int; asObj = false): Val =
  ## One comparison, as a C truth value (or, `asObj`, what Python's gives).
  ## `a` and `b` are still the caller's.
  let at = "(" & $line & ", 0) Error: "
  let cop = case op
    of "is": "=="
    of "is not": "!="
    else: op
  let pa = a.ty.kind in {tPtr, tArray, tNull, tFunc}
  let pb = b.ty.kind in {tPtr, tArray, tNull, tFunc}
  if op in ["is", "is not"]:
    if (a.ty.isObj or pa) and (b.ty.isObj or pb):
      return Val(c: "((void *)" & (if a.ty.kind == tNull: "NULL" else: a.c) &
        " " & cop & " (void *)" & (if b.ty.kind == tNull: "NULL" else: b.c) &
        ")", ty: boolTy)
    if a.ty.isNum and b.ty.isNum:
      return Val(c: "(" & a.c & " " & cop & " " & b.c & ")", ty: boolTy)
    # (a C value and an object: as objects, which are then never the same
    # one unless Python keeps one of each, as for small numbers)
    let oa = g.toObj(a, line)
    let ob = g.toObj(b, line)
    result = g.cTmp("(" & oa.c & " " & cop & " " & ob.c & ")", boolTy)
    if oa.tmp != a.tmp: g.release(oa)
    if ob.tmp != b.tmp: g.release(ob)
    return
  if op in ["in", "not in"]:
    let oa = g.toObj(a, line)
    let ob = g.toObj(b, line)
    let t = g.newTmp(intT)
    let contains = case b.ty.builtin
      of "dict": "__ntc_dict_contains"
      of "set", "frozenset": "__ntc_set_contains"
      of "str": "__ntc_str_contains"
      else: "PySequence_Contains"
    g.ln t & " = " & contains & "(" & ob.c & ", " & oa.c & ");"
    g.chk(t & " < 0", line)
    if oa.tmp != a.tmp: g.release(oa)
    if ob.tmp != b.tmp: g.release(ob)
    return Val(c: (if op == "in": t else: "(!" & t & ")"), ty: boolTy, tmp: t)
  if op notin cmpOps: fail at & "unknown comparison " & op
  # a character and a str literal of one: their code points
  if a.ty.isUcs4 and b.litKind == 's' and soleChar(b.lit) >= 0:
    return Val(c: "(" & a.c & " " & op & " " & $soleChar(b.lit) & "U)", ty: boolTy)
  if b.ty.isUcs4 and a.litKind == 's' and soleChar(a.lit) >= 0:
    return Val(c: "(" & $soleChar(a.lit) & "U " & op & " " & b.c & ")", ty: boolTy)
  if a.ty.isNum and b.ty.isNum:
    return Val(c: "(" & a.c & " " & op & " " & b.c & ")", ty: boolTy)
  if pa and pb:
    return Val(c: "((void *)" & (if a.ty.kind == tNull: "NULL" else: a.c) &
      " " & op & " (void *)" & (if b.ty.kind == tNull: "NULL" else: b.c) & ")",
      ty: boolTy)
  if (pa and b.litKind == 'N') or (pb and a.litKind == 'N'):
    fail at & "a pointer is compared with None; compare it with cython.NULL"
  if not asObj and op in cmpOps and (g.intWithC(a, b) or g.intWithC(b, a)):
    let cFirst = not a.ty.isObj
    let (o, c) = if cFirst: (b, a) else: (a, b)
    let t = g.newTmp(intT)
    g.ln t & " = __ntc_cmp_ll(" & o.c & ", (long long)" & c.c & ", " & cmpOps[op] &
      ", " & (if cFirst: "1" else: "0") & ");"
    g.chk(t & " < 0", line)
    return Val(c: t, ty: boolTy, tmp: t)
  let oa = g.toObj(a, line)
  let ob = g.toObj(b, line)
  if asObj:
    result = g.objTmp("PyObject_RichCompare(" & oa.c & ", " & ob.c & ", " &
      cmpOps[op] & ")", line)
  else:
    let t = g.newTmp(intT)
    g.ln t & " = __ntc_cmp(" & oa.c & ", " & ob.c & ", " & cmpOps[op] & ");"
    g.chk(t & " < 0", line)
    result = Val(c: t, ty: boolTy, tmp: t)
  if oa.tmp != a.tmp: g.release(oa)
  if ob.tmp != b.tmp: g.release(ob)

proc borrowField(g: Gen; e: Expr): Val =
  ## `x.f` or `x.f.g`, object fields of extension types read through a
  ## local: the field itself, with no reference of its own, for a use that
  ## runs no Python code before it is done with it (`is`, or reading a
  ## field through it). Its `c` is "" for anything else, and nothing is
  ## emitted then.
  if e.kind != ekAttr: return
  var base: Val
  if e.a.kind == ekName:
    let l = g.findLocal(e.a.s)
    if l == nil or not l.ty.isObj or (l.nullable and e.a.s notin g.fn.bound):
      return
    base = Val(c: l.c, ty: l.ty)
  else:
    base = g.borrowField(e.a)
    if base.c.len == 0: return
  if base.ty.kind != tObj or base.ty.cls == nil: return Val()
  let (owner, f) = base.ty.cls.findField(e.s)
  if f == nil or not f.ty.isObj: return Val()
  Val(c: data(owner, base.c) & "->" & f.c, ty: f.ty)

proc compare(g: Gen; e: Expr; asObj: bool): Val =
  ## `a < b < c`: each operand once, and no more of them than needed.
  let identity = e.list.len == 1 and e.names[0] in ["is", "is not"]
  # (the left one only when the right one runs no Python code that could
  # free it)
  let bl = if identity and (e.list[0].kind in {ekName, ekConst} or
      g.borrowField(e.list[0]).c.len > 0): g.borrowField(e.a)
    else: Val()
  let left = if bl.c.len > 0: bl else: g.expr(e.a)
  if e.list.len == 1 and e.list[0].kind notin {ekTuple, ekList, ekSet}:
    let br = if identity: g.borrowField(e.list[0]) else: Val()
    let right = if br.c.len > 0: br else: g.expr(e.list[0], left.ty)
    let wantObj = asObj and left.ty.isObj and right.ty.isObj and
      e.names[0] in cmpOps
    let r = g.cmp2(e.names[0], left, right, e.line, wantObj)
    if wantObj or r.tmp.len > 0:
      result = r
    else:
      result = g.cTmp(r.c, boolTy)
    g.release(right)
    g.release(left)
    return
  let tb = g.newTmp(intT)
  proc chain(i: int; left: Val) =
    let op = e.names[i]
    let rhs = e.list[i]
    var right: Val
    if op in ["in", "not in"] and rhs.kind in {ekTuple, ekList, ekSet} and
        rhs.list.len > 0 and rhs.list.allIt(it.kind != ekStarred):
      # `x in (a, b)`: equal to one of them
      g.ln tb & " = 0;"
      var opened = 0
      for i, item in rhs.list:
        if i > 0:
          g.open "if (!" & tb & ") {"
          inc opened
        let base = g.enter()
        let it = g.expr(item, left.ty)
        let c = g.cmp2("==", left, it, e.line)
        g.ln tb & " = " & c.c & ";"
        g.release(c)
        g.release(it)
        g.leave(base)
      for _ in 0 ..< opened: g.close()
      if op == "not in": g.ln tb & " = !" & tb & ";"
      if i + 1 < e.list.len: err(e, "a comparison chained after `in (...)`")
      return
    right = g.expr(rhs, left.ty)
    let c = g.cmp2(op, left, right, e.line)
    g.ln tb & " = " & c.c & ";"
    g.release(c)
    if i + 1 < e.list.len:
      g.open "if (" & tb & ") {"
      let base = g.enter()
      chain(i + 1, right)
      g.leave(base)
      g.close()
    g.release(right)
  chain(0, left)
  g.release(left)
  Val(c: tb, ty: boolTy, tmp: tb)

proc cond(g: Gen; e: Expr): Val =
  ## An expression as a C truth value.
  case e.kind
  of ekUnary:
    if e.s == "not":
      let c = g.cond(e.a)
      return Val(c: "(!" & c.c & ")", ty: boolTy, tmp: c.tmp)
  of ekBoolOp:
    let tb = g.newTmp(intT)
    var opened = 0
    for i, operand in e.list:
      if i > 0:
        g.open "if (" & (if e.s == "and": tb else: "!" & tb) & ") {"
        inc opened
      let base = g.enter()
      let c = g.cond(operand)
      g.ln tb & " = " & c.c & ";"
      g.release(c)
      g.leave(base)
    for _ in 0 ..< opened: g.close()
    return Val(c: tb, ty: boolTy, tmp: tb)
  of ekCompare: return g.compare(e, false)
  else: discard
  g.truthOf(g.expr(e), e.line)

proc typeOf(g: Gen; e: Expr): Ty =
  ## The type `expr` would give, with nothing written.
  let fn = g.fn
  let saved = (fn.body.len, fn.decls.len, fn.freeTmps, fn.objTmps, fn.tmps,
    fn.labels, fn.deferred, fn.touched, fn.dry, fn.ind, fn.resumes)
  let (nc, ns, nt, np) = (g.constDefs.len, g.setup.len, g.top.len, g.protos.len)
  let consts = g.consts
  let counter = g.counter
  let (nOrder, flushBase, pinned) = (fn.order.len, fn.flushBase, g.pinned)
  fn.dry = true
  try:
    result = g.expr(e).ty
  except CgenError:
    result = objTy
  fn.body.setLen saved[0]
  fn.decls.setLen saved[1]
  (fn.freeTmps, fn.objTmps, fn.tmps, fn.labels, fn.deferred, fn.touched,
    fn.dry, fn.ind, fn.resumes) = (saved[2], saved[3], saved[4], saved[5],
    saved[6], saved[7], saved[8], saved[9], saved[10])
  g.constDefs.setLen nc
  g.setup.setLen ns
  g.top.setLen nt
  g.protos.setLen np
  g.consts = consts
  g.counter = counter
  fn.order.setLen nOrder
  fn.flushBase = flushBase
  g.pinned = pinned

proc join(a, b: Ty): Ty =
  ## One type for two values that end up in one place.
  if a == nil: return b
  if b == nil: return a
  if sameTy(a, b): return a
  if a.isNum and b.isNum:
    if a.kind == tBool and b.kind == tBool: return boolTy
    return promote(a, b)
  if a.kind == tNull and b.kind in {tPtr, tArray}: return b
  if b.kind == tNull and a.kind in {tPtr, tArray}: return a
  if a.kind in {tPtr, tArray} and b.kind in {tPtr, tArray}: return a
  if a.isObj and b.isObj:
    if a.cls != nil and b.cls != nil:
      if subclassOf(a.cls, b.cls): return b
      if subclassOf(b.cls, a.cls): return a
    return objTy
  objTy

# ---------------------------------------------------------------------------
# calls

proc cArgs(g: Gen; fty: Ty; first: seq[Val]; args: seq[Expr];
           names: seq[string]; kwvals: seq[Expr]; line: int;
           what: string): (string, seq[Val]) =
  ## The arguments of a C call, each as its parameter's type.
  var vals = first
  var given = newSeq[Expr](max(fty.params.len, first.len + args.len))
  for i, a in args:
    if a.kind == ekStarred: err(a, "`*args` in a call of a C function")
    if first.len + i < given.len: given[first.len + i] = a
  for i, n in names:
    var at = -1
    for j, p in fty.params:
      if p.name == n: at = j
    if at < 0: err(kwvals[i], what & " has no parameter `" & n & "`")
    if given[at] != nil or at < first.len:
      err(kwvals[i], what & " is given `" & n & "` twice")
    given[at] = kwvals[i]
  var parts: seq[string]
  for v in first: parts.add v.c
  var mask = 0
  var optIndex = 0
  for i in 0 ..< fty.params.len:
    let p = fty.params[i]
    if i < first.len:
      if p.hasDefault: (mask = mask or (1 shl optIndex); inc optIndex)
      continue
    if given[i] == nil:
      if not p.hasDefault or fty.nopt == 0:
        fail "(" & $line & ", 0) Error: " & what & " is not given `" &
          (if p.name.len > 0: p.name else: "argument " & $(i + 1)) & "`"
      inc optIndex
      parts.add (case p.ty.kind
        of tObj, tPtr, tFunc, tNull: "NULL"
        of tStruct, tArray, tMemView: "(" & cDecl(p.ty) & "){0}"
        else: "0")
      continue
    let v = g.coerce(g.expr(given[i], p.ty), p.ty, given[i].line)
    vals.add v
    parts.add v.c
    if p.hasDefault:
      mask = mask or (1 shl optIndex)
      inc optIndex
  if first.len + args.len > fty.params.len:
    if not fty.varargs:
      fail "(" & $line & ", 0) Error: " & what & " takes " &
        $fty.params.len & " arguments, not " & $(first.len + args.len)
    for i in fty.params.len - first.len ..< args.len:
      var v = g.expr(args[i])
      if v.ty.isObj and v.litKind in {'s', 'b'}:
        v = Val(c: cstr(v.lit), ty: ptrTo(charTy))
      elif v.ty.isObj: err(args[i], "a Python object as a C `...` argument")
      vals.add v
      parts.add v.c
  if fty.nopt > 0: parts.add $mask & "U"
  (parts.join(", "), vals)

proc cCallResult(g: Gen; code: string; fty: Ty; vals: seq[Val];
                 line: int): Val =
  ## Runs a C call, and sees whether it raised.
  let ret = fty.base
  if fty.exc == xNone and ret.extTypedef and ret.kind in {tInt, tEnum}:
    # Only the header knows what such a type is (an `enum X` that the
    # .pxd calls an int, say), so no variable is made of it.
    for i in countdown(vals.high, 0): g.later(vals[i])
    return Val(c: "(" & code & ")", ty: ret)
  if ret.kind == tVoid:
    g.ln code & ";"
    result = Val(c: "", ty: voidTy)
  elif ret.isObj:
    let t = g.newTmp(objTy)
    g.ln t & " = " & code & ";"
    result = Val(c: t, ty: ret, tmp: t, owned: true)
  else:
    let ty = if ret.isConst and ret.kind != tPtr: (var u = Ty(); u[] = ret[]; u.isConst = false; u) else: ret
    result = g.cTmp(code, ty)
  case fty.exc
  of xNone: discard
  of xObject: g.chk("!" & result.c, line)
  of xValue: g.chk(result.c & " == " & fty.excVal, line)
  of xCheck:
    g.chk(result.c & " == " & fty.excVal & " && " & g.errOccurred(), line)
  of xStar: g.chk(g.errOccurred(), line)
  for i in countdown(vals.high, 0): g.release(vals[i])

proc pyArgs(g: Gen; e: Expr; first: seq[Val]): (seq[Val], string) =
  ## A call's arguments as objects, and its keyword names (or "NULL").
  var vals = first
  for a in e.list: vals.add g.toObj(g.expr(a), a.line)
  for a in e.list2: vals.add g.toObj(g.expr(a), a.line)
  (vals, (if e.names.len > 0: g.kwTuple(e.names) else: "NULL"))

proc hasStar(e: Expr): bool =
  e.list.anyIt(it.kind == ekStarred) or e.names.anyIt(it.len == 0)

proc starCall(g: Gen; e: Expr; f: Val; first: seq[Val]): Val =
  ## `f(a, *b, c=d, **e)`
  let args = g.objTmp("PyList_New(0)", e.line)
  for v in first: g.chk("PyList_Append(" & args.c & ", " & v.c & ") < 0", e.line)
  for a in e.list:
    if a.kind == ekStarred:
      let v = g.toObj(g.expr(a.a), a.line)
      let t = g.objTmp("PySequence_InPlaceConcat(" & args.c & ", " & v.c & ")",
        a.line)
      g.release(t)
      g.release(v)
    else:
      let v = g.toObj(g.expr(a), a.line)
      g.chk("PyList_Append(" & args.c & ", " & v.c & ") < 0", a.line)
      g.release(v)
  var kw = Val(c: "NULL", ty: objTy)
  if e.names.len > 0:
    kw = g.objTmp("PyDict_New()", e.line)
    for i, n in e.names:
      let v = g.toObj(g.expr(e.list2[i]), e.line)
      if n.len == 0:
        g.chk("PyDict_Update(" & kw.c & ", " & v.c & ") < 0", e.line)
      else:
        g.chk("PyDict_SetItem(" & kw.c & ", " & g.name(n) & ", " & v.c &
          ") < 0", e.line)
      g.release(v)
  result = g.objTmp("__ntc_call_star(" & f.c & ", " & args.c & ", " & kw.c &
    ")", e.line)
  g.release(kw)
  g.release(args)

proc pyCall(g: Gen; e: Expr; f: Val; ty: Ty = nil): Val =
  ## A call of a Python object. Gives `f` back.
  if e.hasStar:
    result = g.starCall(e, f, @[])
  else:
    let (vals, kw) = g.pyArgs(e, @[])
    let t = g.newTmp(objTy)
    if vals.len == 0:
      g.ln t & " = PyObject_CallNoArgs(" & f.c & ");"
    else:
      g.ln "{ PyObject *__ntc_a[" & $vals.len & "] = {" &
        vals.mapIt(it.c).join(", ") & "}; " & t & " = PyObject_Vectorcall(" &
        f.c & ", __ntc_a, " & $e.list.len & ", " & kw & "); }"
    g.chk("!" & t, e.line)
    for i in countdown(vals.high, 0): g.release(vals[i])
    result = Val(c: t, ty: objTy, tmp: t, owned: true)
  if ty != nil: result.ty = ty
  g.release(f)

proc knownMethod(g: Gen; e: Expr; obj: Val; meth: string): Val =
  ## `obj.meth(args)` of a str or a dict that C does in one call, as Cython
  ## has them; or nothing. (The runtime asks any other object, a subclass's,
  ## for its own method.)
  let args = e.list
  if e.hasStar or e.names.len > 0: return
  proc isStr(i: int): bool = g.typeOf(args[i]).builtin == "str"
  let at = e.line
  let name = g.name(meth)
  case obj.ty.builtin
  of "str":
    case meth
    of "startswith", "endswith":
      if args.len != 1 or not isStr(0): return
      let x = g.toObj(g.expr(args[0]), at)
      let t = g.newTmp(intT)
      g.ln t & " = __ntc_str_tailmatch(" & obj.c & ", " & x.c & ", " &
        (if args[0].kind == ekStr: "1, " else: "0, ") &
        (if meth == "startswith": "-1" else: "1") & ", " & name & ");"
      g.chk(t & " < 0", at)
      g.release(x)
      g.freeTmp(t, intT)
      result = g.cTmp("(" & t & " != 0)", boolTy)
    of "find", "rfind", "count":
      if args.len != 1 or not isStr(0): return
      let x = g.toObj(g.expr(args[0]), at)
      let t = g.newTmp(ssizeTy)
      g.ln t & " = __ntc_str_find(" & obj.c & ", " & x.c & ", " &
        (if args[0].kind == ekStr: "1, " else: "0, ") &
        (case meth
         of "find": "1"
         of "rfind": "-1"
         else: "0") & ", " & name & ");"
      g.chk(t & " == -2", at)
      g.release(x)
      result = Val(c: t, ty: ssizeTy, tmp: t)
    of "replace":
      if args.len != 2 or not isStr(0) or not isStr(1): return
      let a = g.toObj(g.expr(args[0]), at)
      let b = g.toObj(g.expr(args[1]), at)
      result = g.objTmp("__ntc_str_replace(" & obj.c & ", " & a.c & ", " & b.c &
        ", " & name & ")", at, strTy)
      g.release(b)
      g.release(a)
    of "join":
      if args.len != 1: return
      let xs = g.toObj(g.expr(args[0]), at)
      result = g.objTmp("__ntc_str_joinm(" & obj.c & ", " & xs.c & ", " & name &
        ")", at, strTy)
      g.release(xs)
    of "split":
      if args.len > 1 or (args.len == 1 and not isStr(0)): return
      if args.len == 0:
        return g.objTmp("__ntc_str_split(" & obj.c & ", NULL, " & name & ")", at,
          listTy)
      let sep = g.toObj(g.expr(args[0]), at)
      result = g.objTmp("__ntc_str_split(" & obj.c & ", " & sep.c & ", " & name &
        ")", at, listTy)
      g.release(sep)
    else: discard
  of "dict":
    if meth == "get" and args.len in 1 .. 2:
      let k = g.toObj(g.expr(args[0]), at)
      var d = Val(c: "NULL", ty: objTy)
      if args.len == 2: d = g.toObj(g.expr(args[1]), at)
      result = g.objTmp("__ntc_dict_get(" & obj.c & ", " & k.c & ", " & d.c &
        ", " & name & ")", at)
      g.release(d)
      g.release(k)
  else: discard

proc methodCall(g: Gen; e: Expr; obj: Val; meth: string): Val =
  ## `obj.meth(args)` of a Python object. Gives `obj` back.
  result = g.knownMethod(e, obj, meth)
  if result.c.len > 0:
    g.release(obj)
    return
  if e.hasStar:
    let f = g.objTmp("PyObject_GetAttr(" & obj.c & ", " & g.name(meth) & ")",
      e.line)
    result = g.starCall(e, f, @[])
    g.release(f)
  else:
    let (vals, kw) = g.pyArgs(e, @[])
    let t = g.newTmp(objTy)
    var tobj = ""
    for (b, tn) in builtinTypeObjs:
      if b == obj.ty.builtin: tobj = tn
    # (of a list, a dict and the like: the type's own method, which it asks
    # for once, as Cython does; a subclass's is asked for by name)
    let call = if tobj.len > 0:
        "__ntc_call_meth(" & g.typeMethod(obj.ty.builtin, meth) & ", &" & tobj &
          ", " & g.name(meth) & ", "
      else: "PyObject_VectorcallMethod(" & g.name(meth) & ", "
    g.ln "{ PyObject *__ntc_a[" & $(vals.len + 1) & "] = {" &
      (@[obj.c] & vals.mapIt(it.c)).join(", ") & "}; " & t & " = " & call &
      "__ntc_a, " & $(e.list.len + 1) & ", " & kw & "); }"
    g.chk("!" & t, e.line)
    for i in countdown(vals.high, 0): g.release(vals[i])
    result = Val(c: t, ty: objTy, tmp: t, owned: true)
  g.release(obj)

proc structNew(g: Gen; ty: Ty; e: Expr): Val =
  ## `Point(x=1, y=2)`
  let t = g.newTmp(ty)
  g.ln "memset(&" & t & ", 0, sizeof(" & t & "));"
  var names = e.names
  var vals = e.list2
  if e.list.len > 0:
    let fields = toSeq(ty.st.fields.keys)
    if e.list.len > fields.len: err(e, "too many fields for " & ty.st.name)
    for i, a in e.list:
      names.add fields[i]
      vals.add a
  for i, n in names:
    if n notin ty.st.fields: err(e, ty.st.name & " has no field `" & n & "`")
    let f = ty.st.fields[n]
    let v = g.coerce(g.expr(vals[i], f.ty), f.ty, e.line)
    if f.ty.kind == tArray:
      g.ln "memcpy(" & t & "." & f.c & ", " & v.c & ", sizeof(" & t & "." &
        f.c & "));"
    else: g.ln t & "." & f.c & " = " & v.c & ";"
    g.release(v)
  Val(c: t, ty: ty, tmp: t)

proc castTo(g: Gen; ty: Ty; v: Val; line: int; check: bool): Val =
  ## `cython.cast(T, v)`
  if ty.isObj:
    if v.ty.isObj:
      result = v
      if check and ty.cls != nil:
        g.chk("__ntc_typetest(" & v.c & ", " & g.typeObj(ty) & ") < 0", line)
      result.ty = ty
      result.litKind = '\0'
    elif v.ty.isCStr and v.ty.kind == tPtr:
      # a C string is converted, as Cython has it: `cast(bytes, s)` copies
      if ty.builtin in ["bytes", "str", "bytearray"]:
        result = g.cstrTo(v.c, "", ty.builtin, line)
      else: result = g.toObj(Val(c: v.c, ty: v.ty), line)
      g.release(v)
    elif v.ty.kind in {tPtr, tNull}:
      # (borrowed: whoever keeps the pointer keeps the object)
      result = Val(c: "((PyObject *)" & v.c & ")", ty: ty, tmp: v.tmp)
    else: result = g.coerce(v, ty, line)
  elif v.ty.isObj:
    if ty.kind in {tPtr} and not (v.litKind in {'s', 'b'}):
      if ty.isCStr and v.ty.builtin in ["bytes", "bytearray"]:
        return g.coerce(v, ty, line)
      result = Val(c: "((" & cDecl(ty) & ")" & v.c & ")", ty: ty)
      g.later(v)
    else: result = g.coerce(v, ty, line)
  elif ty.kind in {tInt, tEnum, tFloat, tBool, tPtr, tFunc} and
      v.ty.kind in {tInt, tEnum, tFloat, tBool, tPtr, tArray, tFunc, tNull}:
    let c = if v.ty.kind == tNull: "NULL" else: v.c
    result = Val(c: "((" & cDecl(ty) & ")" & c & ")", ty: ty, tmp: v.tmp)
  elif ty.kind == tStruct and v.ty.kind == tStruct: result = v
  elif ty.kind == tVoid: result = v
  else:
    fail "(" & $line & ", 0) Error: cannot cast `" & $v.ty & "` to `" & $ty & "`"

proc isBuiltinName(g: Gen; e: Expr; name: string): bool =
  e.kind == ekName and e.s == name and g.findLocal(name) == nil and
    name notin g.m.ents and name notin g.pyGlobals

proc instanceTest(g: Gen; v: Val; cls: Expr; line: int): Val =
  ## `isinstance(v, cls)` as a C truth value; `v` is still the caller's.
  if cls.kind == ekTuple and cls.list.len > 0:
    let tb = g.newTmp(intT)
    for i, c in cls.list:
      if i > 0: g.open "if (!" & tb & ") {"
      let r = g.instanceTest(v, c, line)
      g.ln tb & " = " & r.c & ";"
      g.release(r)
    for i in 1 ..< cls.list.len: g.close()
    return Val(c: tb, ty: boolTy, tmp: tb)
  if cls.kind == ekName and cls.s in ["basestring", "unicode"] and
      g.isBuiltinName(cls, cls.s):
    return g.instanceTest(v, Expr(kind: ekName, s: "str", line: cls.line), line)
  let ty = g.annTy(cls)
  if cls.kind == ekName and ty != nil and ty.cls != nil:
    return Val(c: "PyObject_TypeCheck(" & v.c & ", (PyTypeObject *)" &
      tyVar(ty.cls) & ")", ty: boolTy)
  if cls.kind == ekName and cls.s in objBuiltinTypes and
      g.isBuiltinName(cls, cls.s):
    return Val(c: "PyObject_TypeCheck(" & v.c & ", &" &
      objBuiltinTypes[cls.s] & ")", ty: boolTy)
  let c = g.toObj(g.expr(cls), line)
  let t = g.newTmp(intT)
  g.ln t & " = PyObject_IsInstance(" & v.c & ", " & c.c & ");"
  g.chk(t & " < 0", line)
  g.release(c)
  Val(c: t, ty: boolTy, tmp: t)

proc cMethodCall(g: Gen; e: Expr; obj: Val; m: CMethod): Val =
  let o = if obj.ty.cls != m.intro and not obj.ty.cls.subclassOf(m.intro): obj
          else: obj
  let fnc = "((struct __ntc_vt_" & m.intro.mang & " *)" &
    vtab(obj.ty.cls, o.c) & ")->" & m.name
  var (args, vals) = g.cArgs(m.ty, @[o], e.list, e.names, e.list2, e.line,
    obj.ty.cls.name & "." & m.name)
  if m.ty.cpdef: args.add ", 0"
  g.cCallResult(fnc & "(" & args & ")", m.ty, vals, e.line)

proc call(g: Gen; e: Expr; want: Ty): Val =
  let f = e.a
  let at = e.line
  if f.kind == ekName and f.s == "dereference" and e.list.len == 1 and
      g.findLocal(f.s) == nil and f.s notin g.pyGlobals and f.s notin g.m.ents:
    # cython.operator's: `*p`
    let v = g.expr(e.list[0])
    if v.ty.kind notin {tPtr, tArray}: err(e, "dereference of a `" & $v.ty & "`")
    return Val(c: "(*" & v.c & ")", ty: v.ty.base, tmp: v.tmp)
  # Cython's own
  if f.kind == ekAttr and f.a.kind == ekName and f.a.s == "cython" and
      g.findLocal("cython") == nil:
    case f.s
    of "cast":
      if e.list.len != 2: err(e, "cython.cast takes a type and a value")
      let ty = g.annTy(e.list[0])
      if ty == nil:
        # a Python class: any object
        return g.toObj(g.expr(e.list[1]), at)
      let check = e.names.len > 0 and e.names[0] == "typecheck"
      return g.castTo(ty, g.expr(e.list[1], ty), at, check)
    of "address":
      let was = g.addressing
      g.addressing = true
      let v = g.expr(e.list[0])
      g.addressing = was
      if v.ty.kind == tFunc: return v
      if v.ty.kind == tArray:
        return Val(c: "(&" & v.c & ")", ty: ptrTo(v.ty), tmp: v.tmp)
      return Val(c: "(&" & v.c & ")", ty: ptrTo(v.ty), tmp: v.tmp)
    of "sizeof":
      let ty = g.annTy(e.list[0])
      if ty != nil and not (e.list[0].kind == ekName and
          g.findLocal(e.list[0].s) != nil):
        return Val(c: "sizeof(" & cDecl(ty) & ")", ty: sizeTy)
      let v = g.expr(e.list[0])
      if v.owned:
        g.later(v)
        return Val(c: "sizeof(" & v.c & ")", ty: sizeTy)
      return Val(c: "sizeof(" & v.c & ")", ty: sizeTy, tmp: v.tmp)
    of "cdiv", "cmod":
      # C's `/` and `%`: they truncate, and check nothing
      if e.list.len != 2: err(e, "cython." & f.s & " takes two values")
      let a = g.expr(e.list[0])
      let b = g.expr(e.list[1])
      if not (a.ty.isNum and b.ty.isNum):
        err(e, "cython." & f.s & " of a Python object")
      return g.binop(if f.s == "cdiv": "//" else: "%", a, b, at, cdiv = true)
    of "declare":
      if e.list.len == 2:
        let ty = g.annTy(e.list[0])
        let v = g.expr(e.list[1], ty)
        return (if ty == nil: v else: g.coerce(v, ty, at))
      err(e, "cython.declare without a value, where a value is needed")
    else: err(e, "cython." & f.s & " is not supported by the C backend")
  # `C.__new__(C)` of an extension type: its tp_new, called as Cython
  # calls it (no `__init__`, and no looking up of `__new__`)
  if f.kind == ekAttr and f.s == "__new__" and e.list.len >= 1 and
      e.names.len == 0 and not e.hasStar:
    let ce = g.entity(f.a)
    let ae = g.entity(e.list[0])
    if ce != nil and ae != nil and ce.kind == enClass and ae == ce:
      let cls = ce.cls
      # the other arguments, in a tuple (as the type's call would give them)
      var args = "__ntc_empty_tuple"
      var packed: Val
      if e.list.len > 1:
        var vals: seq[Val]
        for a in e.list[1 .. ^1]: vals.add g.toObj(g.expr(a), at)
        packed = g.objTmp("PyTuple_Pack(" & $vals.len & ", " &
          vals.mapIt(it.c).join(", ") & ")", at, tupleTy)
        for i in countdown(vals.high, 0): g.release(vals[i])
        args = packed.c
      let t = g.newTmp(objTy)
      let tobj = "(PyTypeObject *)" & tyVar(cls)
      if cls.defined:
        g.ln t & " = __ntc_new_" & cls.mang & "(" & tobj & ", " & args &
          ", NULL);"
      else:
        g.ln t & " = ((newfunc)PyType_GetSlot(" & tobj & ", Py_tp_new))(" &
          tobj & ", " & args & ", NULL);"
      if e.list.len > 1: g.release(packed)
      g.chk("!" & t, at)
      return Val(c: t, ty: cls.ty, tmp: t, owned: true)
  # a C function, a class or a struct by name
  let ent = g.entity(f)
  if ent != nil:
    case ent.kind
    of enFunc:
      let (args, vals) = g.cArgs(ent.ty, @[], e.list, e.names, e.list2, at,
        ent.name)
      return g.cCallResult(g.cref(ent) & "(" & args & ")", ent.ty, vals, at)
    of enClass:
      # `C()` of a class of this module with no `__init__`: its tp_new, as
      # Cython calls it (what calling the type would do, less the looking)
      if e.list.len == 0 and e.names.len == 0 and not e.hasStar:
        var c = ent.cls
        var plain = true
        while c != nil:
          if not c.defined or c.module != g.m.name or
              g.methods.getOrDefault(c.name & ".__init__") != nil:
            plain = false
          c = c.base
        if plain:
          let t = g.newTmp(objTy)
          g.ln t & " = __ntc_new_" & ent.cls.mang & "((PyTypeObject *)" &
            tyVar(ent.cls) & ", __ntc_empty_tuple, NULL);"
          g.chk("!" & t, at)
          return Val(c: t, ty: ent.cls.ty, tmp: t, owned: true)
      return g.pyCall(e, Val(c: "(PyObject *)" & tyVar(ent.cls), ty: objTy),
        ent.cls.ty)
    of enType:
      if ent.ty.kind == tStruct: return g.structNew(ent.ty, e)
      if e.list.len == 1 and e.names.len == 0:
        return g.castTo(ent.ty, g.expr(e.list[0], ent.ty), at, false)
      err(e, "`" & ent.name & "` is a C type: it cannot be called")
    of enVar:
      if ent.ty.kind in {tPtr, tFunc}:
        let fty = if ent.ty.kind == tPtr: ent.ty.base else: ent.ty
        if fty.kind == tFunc:
          let (args, vals) = g.cArgs(fty, @[], e.list, e.names, e.list2, at,
            ent.name)
          return g.cCallResult(g.cref(ent) & "(" & args & ")", fty, vals, at)
    of enModule: err(e, "a module is called")
  # builtins that C does better
  if f.kind == ekName and e.names.len == 0 and not e.hasStar:
    if g.isBuiltinName(f, "str") and e.list.len == 1 and
        e.list[0].kind != ekStarred:
      # a C integer's digits, written as Cython writes them; anything else's
      # str() as Python's, which is a str (or a subclass's) every time
      let v = g.expr(e.list[0])
      if v.ty.kind == tInt and not v.ty.isUcs4:
        result = g.objTmp("__NTC_STR_INT(" & cDecl(v.ty) & ", " & v.c & ")", at,
          strTy)
        g.release(v)
        return
      let o = g.toObj(v, at)
      result = g.objTmp("PyObject_Str(" & o.c & ")", at, strTy)
      g.release(o)
      return
    if g.isBuiltinName(f, "len") and e.list.len == 1:
      let v = g.expr(e.list[0])
      case v.ty.kind
      of tObj:
        let t = g.newTmp(ssizeTy)
        g.ln t & " = " & (if v.ty.builtin == "str": "PyUnicode_GetLength("
          else: "PyObject_Size(") & v.c & ");"
        g.chk(t & " < 0", at)
        g.release(v)
        return Val(c: t, ty: ssizeTy, tmp: t)
      of tArray:
        return Val(c: "((Py_ssize_t)(sizeof(" & v.c & ") / sizeof(" & v.c &
          "[0])))", ty: ssizeTy, tmp: v.tmp)
      of tPtr:
        if v.ty.isCStr:
          return Val(c: "((Py_ssize_t)strlen((const char *)" & v.c & "))",
            ty: ssizeTy, tmp: v.tmp)
      of tMemView:
        return Val(c: "(" & v.c & ".len)", ty: ssizeTy, tmp: v.tmp)
      else: discard
      err(e, "len() of a `" & $v.ty & "`")
    if (g.isBuiltinName(f, "min") or g.isBuiltinName(f, "max")) and
        e.list.len >= 2 and e.list.allIt(it.kind != ekStarred):
      # of C numbers: in C, as Cython has it
      var ty: Ty
      var numeric = true
      for a in e.list:
        let t = g.typeOf(a)
        if not t.isNum or t.kind == tBool: numeric = false
        elif ty == nil: ty = t
        else: ty = promote(ty, t)
      if numeric:
        let res = g.newTmp(ty)
        for i, a in e.list:
          let v = g.coerce(g.expr(a, ty), ty, at)
          if i == 0: g.ln res & " = " & v.c & ";"
          else:
            let t = g.cTmp(v.c, ty)
            g.ln "if (" & t.c & (if f.s == "min": " < " else: " > ") & res &
              ") " & res & " = " & t.c & ";"
            g.release(t)
          g.release(v)
        return Val(c: res, ty: ty, tmp: res)
    if g.isBuiltinName(f, "ord") and e.list.len == 1 and
        e.list[0].kind in {ekStr, ekBytes} and e.list[0].s.len == 1:
      return intLit($ord(e.list[0].s[0]))
    if g.isBuiltinName(f, "abs") and e.list.len == 1:
      let t = g.typeOf(e.list[0])
      if t.isNum and t.kind != tBool:
        let v = g.cTmp(g.expr(e.list[0]).c, t)
        if t.kind == tFloat:
          return Val(c: "(" & v.c & " < 0 ? -" & v.c & " : " & v.c & ")", ty: t,
            tmp: v.tmp)
        return Val(c: "(" & v.c & " < 0 ? -" & v.c & " : " & v.c & ")", ty: t,
          tmp: v.tmp)
    if g.isBuiltinName(f, "isinstance") and e.list.len == 2:
      let v = g.toObj(g.expr(e.list[0]), at)
      let r = g.instanceTest(v, e.list[1], at)
      let res = g.cTmp(r.c, boolTy)
      g.release(r)
      g.release(v)
      return res
    if g.isBuiltinName(f, "bool") and e.list.len == 1:
      return g.cond(e.list[0])
    if g.isBuiltinName(f, "abs") and e.list.len == 1:
      let ty = g.typeOf(e.list[0])
      if ty.kind in {tInt, tFloat}:
        let v = g.expr(e.list[0])
        if ty.kind == tFloat:
          return Val(c: "fabs(" & v.c & ")", ty: doubleTy, tmp: v.tmp)
        return Val(c: "(" & v.c & " < 0 ? -" & v.c & " : " & v.c & ")",
          ty: v.ty, tmp: v.tmp)
    if (g.isBuiltinName(f, "min") or g.isBuiltinName(f, "max")) and
        e.list.len >= 2 and e.list.allIt(g.typeOf(it).isNum):
      var ty: Ty
      for a in e.list: ty = join(ty, g.typeOf(a))
      if ty.kind == tBool: ty = intT
      let t = g.newTmp(ty)
      for i, a in e.list:
        let v = g.coerce(g.expr(a), ty, at)
        if i == 0: g.ln t & " = " & v.c & ";"
        else:
          g.ln "if (" & v.c & (if f.s == "min": " < " else: " > ") & t & ") " &
            t & " = " & v.c & ";"
        g.release(v)
      return Val(c: t, ty: ty, tmp: t)
    if g.isBuiltinName(f, "float") and e.list.len == 1 and
        g.typeOf(e.list[0]).isNum:
      let v = g.expr(e.list[0])
      return Val(c: "((double)" & v.c & ")", ty: doubleTy, tmp: v.tmp)
    if g.isBuiltinName(f, "int") and e.list.len == 1 and
        g.typeOf(e.list[0]).kind in {tInt, tEnum, tBool}:
      let v = g.expr(e.list[0])
      if v.ty.kind == tBool: return Val(c: v.c, ty: intT, tmp: v.tmp)
      return v
    if g.isBuiltinName(f, "type") and e.list.len == 1:
      let v = g.toObj(g.expr(e.list[0]), at)
      let r = g.objTmp("Py_NewRef((PyObject *)Py_TYPE(" & v.c & "))", at)
      g.release(v)
      return r
    if g.isBuiltinName(f, "super") and e.list.len == 0 and
        g.fn.kind == scFunc and g.fn.selfName.len > 0:
      let cls = if g.fn.cls != nil: "(PyObject *)" & tyVar(g.fn.cls)
                elif g.fn.pyclassVar.len > 0: g.fn.pyclassVar
                else: ""
      if cls.len > 0:
        return g.objTmp("__ntc_super(" & cls & ", " &
          g.fn.locals[g.fn.selfName].c & ")", at)
  # a method
  if f.kind == ekAttr and g.entity(f) == nil and not
      (f.a.kind == ekName and f.a.s == "cython"):
    let baseEnt = g.entity(f.a)
    if baseEnt != nil and baseEnt.kind == enClass and e.list.len > 0 and
        baseEnt.cls.findCMethod(f.s) != nil:
      # `Base.method(self, ...)`: that class's own, whatever `self` is
      let cls = baseEnt.cls
      let m = cls.findCMethod(f.s)
      let self = g.coerce(g.expr(e.list[0], cls.ty), cls.ty, at)
      let vt = if cls.defined: "(&__ntc_V_" & cls.mang & ")"
               else: "__ntc_VP_" & cls.mang
      var (args, vals) = g.cArgs(m.ty, @[self], e.list[1 .. ^1], e.names,
        e.list2, at, cls.name & "." & m.name)
      if m.ty.cpdef: args.add ", 1"
      return g.cCallResult("((struct __ntc_vt_" & m.intro.mang & " *)" & vt &
        ")->" & m.name & "(" & args & ")", m.ty, vals, at)
    if baseEnt == nil or baseEnt.kind != enModule:
      let obj = g.expr(f.a)
      if obj.ty.kind == tObj and obj.ty.cls != nil:
        let m = obj.ty.cls.findCMethod(f.s)
        if m != nil: return g.cMethodCall(e, obj, m)
        let (owner, fld) = obj.ty.cls.findField(f.s)
        if fld != nil and fld.ty.kind in {tPtr, tFunc}:
          let fty = if fld.ty.kind == tPtr: fld.ty.base else: fld.ty
          if fty.kind == tFunc:
            let fc = data(owner, obj.c) & "->" & fld.c
            let (args, vals) = g.cArgs(fty, @[], e.list, e.names, e.list2, at,
              f.s)
            g.later(obj)
            return g.cCallResult(fc & "(" & args & ")", fty, vals, at)
        if fld != nil and fld.ty.isObj:
          # a field that holds something to call: the field, not a method
          # of that name (which Python could not even see)
          let callee = g.objTmp("Py_NewRef(" & data(owner, obj.c) & "->" &
            fld.c & ")", at)
          g.release(obj)
          return g.pyCall(e, callee)
      if obj.ty.kind in {tStruct, tPtr}:
        # a function pointer in a struct
        let st = if obj.ty.kind == tPtr: obj.ty.base else: obj.ty
        if st.kind == tStruct and f.s in st.st.fields:
          let fld = st.st.fields[f.s]
          let fty = if fld.ty.kind == tPtr: fld.ty.base else: fld.ty
          if fty.kind != tFunc: err(e, "`" & f.s & "` is not a function")
          let fc = obj.c & (if obj.ty.kind == tPtr: "->" else: ".") & fld.c
          let (args, vals) = g.cArgs(fty, @[], e.list, e.names, e.list2, at,
            f.s)
          g.later(obj)
          return g.cCallResult(fc & "(" & args & ")", fty, vals, at)
      if obj.ty.kind == tObj:
        if obj.ty.builtin == "list" and f.s == "append" and e.list.len == 1 and
            e.names.len == 0 and e.list[0].kind != ekStarred:
          let v = g.toObj(g.expr(e.list[0]), at)
          g.chk("PyList_Append(" & obj.c & ", " & v.c & ") < 0", at)
          g.release(v)
          g.release(obj)
          return Val(c: "Py_None", ty: objTy, litKind: 'N')
        return g.methodCall(e, obj, f.s)
      let o = g.toObj(obj, at)
      return g.methodCall(e, o, f.s)
  let fv = g.expr(f)
  if fv.ty.kind in {tPtr, tFunc}:
    let fty = if fv.ty.kind == tPtr: fv.ty.base else: fv.ty
    if fty.kind != tFunc: err(e, "a `" & $fv.ty & "` is called")
    let (args, vals) = g.cArgs(fty, @[], e.list, e.names, e.list2, at,
      "the function")
    g.later(fv)
    return g.cCallResult(fv.c & "(" & args & ")", fty, vals, at)
  g.pyCall(e, g.toObj(fv, at))

# ---------------------------------------------------------------------------
# attributes and items

proc attr(g: Gen; e: Expr): Val =
  if e.a.kind == ekName and e.a.s == "cython" and g.findLocal("cython") == nil:
    if e.s == "NULL": return Val(c: "NULL", ty: nullTy)
    err(e, "cython." & e.s & " is not a value")
  let ent = g.entity(e)
  if ent != nil:
    case ent.kind
    of enVar:
      if ent.ty.isObj: return g.own(Val(c: g.cref(ent), ty: ent.ty))
      return Val(c: g.cref(ent), ty: ent.ty)
    of enFunc: return Val(c: g.cref(ent), ty: ent.ty)
    of enClass: return Val(c: "(PyObject *)" & tyVar(ent.cls), ty: objTy)
    else: err(e, "`" & e.s & "` is a C type or module, not a value")
  let be = g.entity(e.a)
  if be != nil and be.kind == enModule:
    err(e, "`" & e.s & "` is not declared by " & be.module.name)
  # a field of a field, the first only read through: its object field is
  # taken at once, and a number or pointer read at once (Python code run
  # before a later read could free what holds it)
  var borrowed = g.borrowField(e.a)
  if borrowed.c.len > 0:
    let f = if borrowed.ty.cls == nil: nil
            else: borrowed.ty.cls.findField(e.s)[1]
    if f == nil or g.addressing or not (f.ty.isObj or
        f.ty.kind in {tInt, tEnum, tBool, tFloat, tPtr}):
      borrowed = Val()
  let obj = if borrowed.c.len > 0: borrowed else: g.expr(e.a)
  case obj.ty.kind
  of tObj:
    if obj.ty.cls != nil:
      let (owner, f) = obj.ty.cls.findField(e.s)
      if f != nil:
        let c = data(owner, obj.c) & "->" & f.c
        if f.ty.isObj:
          result = g.own(Val(c: c, ty: f.ty))
          g.release(obj)
        elif borrowed.c.len > 0:
          result = g.cTmp(c, f.ty)
        else:
          g.later(obj)
          result = Val(c: c, ty: f.ty)
        return
    result = g.objTmp("PyObject_GetAttr(" & obj.c & ", " & g.name(e.s) & ")",
      e.line)
    g.release(obj)
  of tStruct, tPtr:
    let st = if obj.ty.kind == tPtr: obj.ty.base else: obj.ty
    if st.kind != tStruct or e.s notin st.st.fields:
      err(e, "a `" & $obj.ty & "` has no field `" & e.s & "`")
    let f = st.st.fields[e.s]
    result = Val(c: obj.c & (if obj.ty.kind == tPtr: "->" else: ".") & f.c,
      ty: f.ty, tmp: obj.tmp)
    if obj.ty.isConst or st.isConst: discard
  of tMemView:
    case e.s
    of "shape": result = Val(c: "(&" & obj.c & ".len)", ty: ptrTo(ssizeTy), tmp: obj.tmp)
    of "nbytes", "size":
      result = Val(c: "(" & obj.c & ".len * " & obj.c & ".itemsize)",
        ty: ssizeTy, tmp: obj.tmp)
    else: err(e, "a memoryview's `" & e.s & "`")
  else:
    let o = g.toObj(obj, e.line)
    result = g.objTmp("PyObject_GetAttr(" & o.c & ", " & g.name(e.s) & ")",
      e.line)
    g.release(o)

proc sliceBound(g: Gen; e: Expr): Val =
  if e == nil: Val(c: "Py_None", ty: objTy)
  else: g.toObj(g.expr(e), e.line)

proc subscript(g: Gen; e: Expr; want: Ty = nil): Val =
  let obj = g.expr(e.a)
  let at = e.line
  case obj.ty.kind
  of tPtr, tArray:
    if e.b.kind == ekSlice:
      if not obj.ty.isCStr and not (obj.ty.base.kind == tVoid):
        err(e, "a slice of a `" & $obj.ty & "`")
      if e.b.b == nil and not obj.ty.isCStr:
        err(e, "a slice of a pointer needs its end")
      let lo = if e.b.a == nil: Val(c: "0", ty: ssizeTy)
               else: g.coerce(g.expr(e.b.a), ssizeTy, at)
      let hi = if e.b.b == nil:   # a C string: up to its NUL
                 Val(c: "(Py_ssize_t)strlen((const char *)" & obj.c & ")",
                   ty: ssizeTy)
               else: g.coerce(g.expr(e.b.b), ssizeTy, at)
      # (what it is to become decides what is made of it, as in Cython)
      let kind = if want != nil and want.kind == tObj and
                     want.builtin in ["bytes", "str", "bytearray"]: want.builtin
                 elif g.prog.cStringStr and obj.ty.isCStr: "str"
                 else: "bytes"
      result = g.cstrTo(obj.c & " + " & lo.c, "(" & hi.c & " - " & lo.c & ")",
        kind, at)
      g.release(hi)
      g.release(lo)
      g.release(obj)
      return
    let i = g.coerce(g.expr(e.b), ssizeTy, at)
    g.later(i)
    result = Val(c: obj.c & "[" & i.c & "]", ty: obj.ty.base, tmp: obj.tmp)
  of tMemView:
    if e.b.kind == ekSlice:
      let lo = if e.b.a == nil: Val(c: "0", ty: ssizeTy)
               else: g.coerce(g.expr(e.b.a), ssizeTy, at)
      let hi = if e.b.b == nil: Val(c: "PY_SSIZE_T_MAX", ty: ssizeTy)
               else: g.coerce(g.expr(e.b.b), ssizeTy, at)
      let t = g.newTmp(obj.ty)
      g.ln "__ntc_mv_slice(&" & obj.c & ", " & lo.c & ", " & hi.c & ", &" & t &
        ");"
      g.release(hi)
      g.release(lo)
      g.later(obj)
      return Val(c: t, ty: obj.ty, tmp: t)
    let i = g.coerce(g.expr(e.b), ssizeTy, at)
    let ix = g.newTmp(ssizeTy)
    g.ln ix & " = " & i.c & "; if (" & ix & " < 0) " & ix & " += " & obj.c &
      ".len;"
    g.ln "if (__ntc_unlikely(" & ix & " < 0 || " & ix & " >= " & obj.c &
      ".len)) { PyErr_SetString(PyExc_IndexError, \"Out of bounds on buffer access (axis 0)\"); " &
      g.fail(at)[2 .. ^1]
    g.release(i)
    g.later(Val(c: ix, ty: ssizeTy, tmp: ix))
    result = Val(c: "(*(" & cDecl(ptrTo(obj.ty.base)) & ")(" & obj.c &
      ".data + " & ix & " * " & obj.c & ".itemsize))", ty: obj.ty.base,
      tmp: obj.tmp)
  of tObj:
    if e.b.kind == ekSlice:
      let lo = g.sliceBound(e.b.a)
      let hi = g.sliceBound(e.b.b)
      let st = g.sliceBound(e.b.c)
      result = g.objTmp("__ntc_slice(" & obj.c & ", " & lo.c & ", " & hi.c &
        ", " & st.c & ")", at)
      if obj.ty.builtin in ["list", "str", "bytes", "tuple"]:
        result.ty = obj.ty
      g.release(st)
      g.release(hi)
      g.release(lo)
      g.release(obj)
      return
    let k = g.expr(e.b)
    if k.ty.kind in {tInt, tEnum} and k.litKind != 'I' and
        obj.ty.builtin != "dict":
      # (a list or a tuple is known for one when compiled, as Cython has it)
      result = g.objTmp((if obj.ty.builtin in ["list", "tuple"]:
        "PySequence_GetItem(" else: "__ntc_getitem_n(") & obj.c &
        ", (Py_ssize_t)" & k.c & ")", at)
      g.release(k)
    else:
      let ko = g.toObj(k, at)
      result = g.objTmp((if obj.ty.builtin == "dict": "__ntc_dict_getitem("
        else: "PyObject_GetItem(") & obj.c & ", " & ko.c & ")", at)
      g.release(ko)
    g.release(obj)
  else: err(e, "a `" & $obj.ty & "` is indexed")

# ---------------------------------------------------------------------------
# displays and comprehensions

proc display(g: Gen; e: Expr): Val =
  let at = e.line
  if e.list.anyIt(it.kind == ekStarred):
    let l = g.objTmp("PyList_New(0)", at, listTy)
    for a in e.list:
      if a.kind == ekStarred:
        let v = g.toObj(g.expr(a.a), at)
        let t = g.objTmp("PySequence_InPlaceConcat(" & l.c & ", " & v.c & ")", at)
        g.release(t)
        g.release(v)
      else:
        let v = g.toObj(g.expr(a), at)
        g.chk("PyList_Append(" & l.c & ", " & v.c & ") < 0", at)
        g.release(v)
    if e.kind == ekList: return l
    result = g.objTmp((if e.kind == ekTuple: "PySequence_Tuple(" else: "PySet_New(") &
      l.c & ")", at, (if e.kind == ekTuple: tupleTy else: setTy))
    g.release(l)
    return
  case e.kind
  of ekTuple, ekList:
    if e.list.len == 0:
      if e.kind == ekTuple: return Val(c: "__ntc_empty_tuple", ty: tupleTy)
      return g.objTmp("PyList_New(0)", at, listTy)
    if e.kind == ekTuple:
      let k = g.constTuple(e)
      if k.len > 0: return Val(c: k, ty: tupleTy)
    var vals: seq[Val]
    for a in e.list: vals.add g.toObj(g.expr(a), a.line)
    let t = g.newTmp(objTy)
    # (a new reference is the sequence's: it is not made twice)
    var own = 0'u64
    for i, v in vals:
      if i < 64 and v.owned and v.tmp.len > 0 and v.c == v.tmp:
        own = own or (1'u64 shl i)
    g.ln "{ PyObject *__ntc_a[" & $vals.len & "] = {" &
      vals.mapIt(it.c).join(", ") & "}; " & t & " = __ntc_seq_own(" &
      (if e.kind == ekTuple: "0" else: "1") & ", __ntc_a, " & $vals.len & ", " &
      $own & "ULL); }"
    g.chk("!" & t, at)
    for i in countdown(vals.high, 0):
      if i < 64 and (own shr i and 1) == 1:
        g.ln vals[i].tmp & " = NULL;"
        g.freeTmp(vals[i].tmp, objTy)
      else: g.release(vals[i])
    result = Val(c: t, ty: (if e.kind == ekTuple: tupleTy else: listTy), tmp: t,
      owned: true)
  of ekSet:
    result = g.objTmp("PySet_New(NULL)", at, setTy)
    for a in e.list:
      let v = g.toObj(g.expr(a), a.line)
      g.chk("PySet_Add(" & result.c & ", " & v.c & ") < 0", at)
      g.release(v)
  of ekDict:
    result = g.objTmp("PyDict_New()", at, dictTy)
    for i, k in e.list:
      if k == nil:
        let v = g.toObj(g.expr(e.list2[i]), at)
        g.chk("PyDict_Update(" & result.c & ", " & v.c & ") < 0", at)
        g.release(v)
      else:
        let kv = g.toObj(g.expr(k), k.line)
        let v = g.toObj(g.expr(e.list2[i]), k.line)
        g.chk("PyDict_SetItem(" & result.c & ", " & kv.c & ", " & v.c & ") < 0",
          k.line)
        g.release(v)
        g.release(kv)
  else: err(e, "not a display")

proc targetNames(e: Expr; acc: var seq[string]) =
  case e.kind
  of ekName: acc.add e.s
  of ekTuple, ekList:
    for x in e.list: targetNames(x, acc)
  of ekStarred: targetNames(e.a, acc)
  else: discard

proc comprehension(g: Gen; e: Expr): Val =
  ## A list, set or dict comprehension: its loops, with variables of its own.
  let at = e.line
  let res = case e.kind
    of ekListComp: g.objTmp("PyList_New(0)", at, listTy)
    of ekSetComp: g.objTmp("PySet_New(NULL)", at, setTy)
    else: g.objTmp("PyDict_New()", at, dictTy)
  var shadowed: seq[(string, Local)]
  var names: seq[string]
  for gen in e.gens: targetNames(gen.target, names)
  if g.fn.kind == scFunc:
    for n in names:
      let old = g.fn.locals.getOrDefault(n)
      shadowed.add (n, old)
      inc g.counter
      let cn = "__ntc_c" & $g.counter & "_" & n
      # (as Cython has it: a variable the function declares gives its
      # type to the comprehension's own of that name)
      var ty = if old != nil and old.declared: old.ty else: objTy
      # (and one that counts over a range of C integers is one of them, as
      # Cython infers it)
      if ty.isObj:
        for gen in e.gens:
          let r = gen.iter
          if gen.target.kind == ekName and gen.target.s == n and
              r.kind == ekCall and g.isBuiltinName(r.a, "range") and
              r.names.len == 0 and r.list.len in 1 .. 3 and
              r.list.allIt(it.kind != ekStarred):
            var bound: Ty = nil
            for a in r.list:
              let at = g.typeOf(a)
              if at.kind != tInt:
                bound = nil
                break
              bound = if bound == nil: at else: promote(bound, at)
            if bound != nil: ty = bound
      let l = Local(name: n, ty: ty, declared: true)
      l.c = g.slot(cDecl(ty, cn), cn, (if ty.isObj: "NULL" else: ""))
      l.nullable = false
      g.fn.locals[n] = l
      g.fn.order.add l
  proc level(i: int) =
    if i == e.gens.len:
      case e.kind
      of ekListComp:
        let v = g.toObj(g.expr(e.a), at)
        g.chk("PyList_Append(" & res.c & ", " & v.c & ") < 0", at)
        g.release(v)
      of ekSetComp:
        let v = g.toObj(g.expr(e.a), at)
        g.chk("PySet_Add(" & res.c & ", " & v.c & ") < 0", at)
        g.release(v)
      else:
        let k = g.toObj(g.expr(e.a), at)
        let v = g.toObj(g.expr(e.b), at)
        g.chk("PyDict_SetItem(" & res.c & ", " & k.c & ", " & v.c & ") < 0", at)
        g.release(v)
        g.release(k)
      g.flush()
      return
    let gen = e.gens[i]
    g.forLoop(gen.target, gen.iter, at, proc () =
      var opened = 0
      for c in gen.ifs:
        let cv = g.cond(c)
        g.flush()
        g.open "if (" & cv.c & ") {"
        g.release(cv)
        inc opened
      level(i + 1)
      for _ in 0 ..< opened: g.close())
  let base = g.enter()
  level(0)
  g.leave(base)
  if g.fn.kind == scFunc:
    for (n, old) in shadowed:
      if old == nil: g.fn.locals.del n
      else: g.fn.locals[n] = old
  res

proc fstring(g: Gen; e: Expr): Val =
  var vals: seq[Val]
  for p in e.list:
    if p.kind == ekStr:
      if p.s.len > 0: vals.add Val(c: g.konst('s', p.s), ty: strTy)
    else:
      let v = g.toObj(g.expr(p.a), p.line)
      var spec = Val(c: "NULL", ty: objTy)
      if p.b != nil: spec = g.fstring(p.b)
      let conv = if p.s.len > 0: "'" & p.s & "'" else: "0"
      let r = g.objTmp("__ntc_format(" & v.c & ", " & conv & ", " & spec.c & ")",
        p.line, strTy)
      g.release(spec)
      g.release(v)
      vals.add r
  if vals.len == 0: return Val(c: g.konst('s', ""), ty: strTy, lit: "", litKind: 's')
  if vals.len == 1 and vals[0].owned: return vals[0]
  let t = g.newTmp(objTy)
  g.ln "{ PyObject *__ntc_a[" & $vals.len & "] = {" &
    vals.mapIt(it.c).join(", ") & "}; " & t & " = __ntc_join(__ntc_a, " &
    $vals.len & "); }"
  g.chk("!" & t, e.line)
  for i in countdown(vals.high, 0): g.release(vals[i])
  Val(c: t, ty: strTy, tmp: t, owned: true)

proc yieldExpr(g: Gen; e: Expr): Val =
  if not g.fn.isGen: err(e, "`yield` outside a generator")
  if g.fn.cleanups.len > 0 and g.fn.nogil > 0: err(e, "`yield` without the GIL")
  let at = e.line
  if e.kind == ekYieldFrom:
    # each of its values in turn (what is sent in is not passed on)
    let it = g.toObj(g.expr(e.a), at)
    let iter = g.objTmp("PyObject_GetIter(" & it.c & ")", at)
    g.release(it)
    let item = g.newTmp(objTy)
    let r = g.newTmp(intT)
    inc g.fn.resumes
    let n = g.fn.resumes
    g.open "for (;;) {"
    g.ln r & " = PyIter_NextItem(" & iter.c & ", &" & item & ");"
    g.chk(r & " < 0", at)
    g.ln "if (!" & r & ") break;"
    g.ln "__ntc_F->__ntc_state = " & $n & "; { PyObject *__ntc_y = " & item &
      "; " & item & " = NULL; return __ntc_y; }"
    g.ln "__ntc_R" & $n & ":;"
    g.chk("!__ntc_sent", at)
    g.close()
    g.freeTmp(item, objTy)
    g.freeTmp(r, intT)
    g.release(iter)
    return Val(c: "Py_None", ty: objTy, litKind: 'N')
  var v = Val(c: "Py_None", ty: objTy)
  if e.a != nil: v = g.toObj(g.expr(e.a), at)
  inc g.fn.resumes
  let n = g.fn.resumes
  if v.owned:
    g.ln "__ntc_F->__ntc_state = " & $n & "; { PyObject *__ntc_y = " & v.c &
      "; " & v.tmp & " = NULL; return __ntc_y; }"
    g.freeTmp(v.tmp, objTy)
  else:
    g.ln "__ntc_F->__ntc_state = " & $n & "; return Py_NewRef(" & v.c & ");"
  g.ln "__ntc_R" & $n & ":;"
  g.chk("!__ntc_sent", at)
  g.objTmp("Py_NewRef(__ntc_sent)", at)

# ---------------------------------------------------------------------------

proc boolOp(g: Gen; e: Expr): Val =
  ## `a or b` as a value: the first operand that decides it.
  var ty: Ty
  for a in e.list: ty = join(ty, g.typeOf(a))
  if ty.isObj:
    # (a C string that ends up an object is one of Python's strings)
    ty = nil
    for a in e.list:
      let t = g.typeOf(a)
      ty = join(ty, if t != nil and t.isCStr:
          (if g.prog.cStringStr: strTy else: bytesTy) else: t)
  if ty.kind == tBool: return g.cond(e)
  let res = g.newTmp(ty)
  var opened = 0
  var tested = false   # the operand before was tested in C
  for i, operand in e.list:
    if i > 0 and not tested:
      if ty.isObj:
        let tb = g.newTmp(intT)
        g.ln tb & " = " & truthFn(ty) & "(" & res & ");"
        g.chk(tb & " < 0", e.line)
        g.open "if (" & (if e.s == "and": tb else: "!" & tb) & ") {"
        g.freeTmp(tb, intT)
        g.ln "Py_DECREF(" & res & "); " & res & " = NULL;"
      else:
        let t = g.truthOf(Val(c: res, ty: ty), e.line)
        g.open "if (" & (if e.s == "and": t.c else: "!" & t.c) & ") {"
      inc opened
    tested = false
    let base = g.enter()
    let oty = g.typeOf(operand)
    if ty.isObj and e.s == "or" and i < e.list.high and oty != nil and
        oty.kind == tPtr and oty.isCStr:
      # `p or ...`: as in Cython, whether the C string is NULL decides (an
      # empty one is true), and NULL is never made a string
      let p = g.expr(operand)
      let pt = g.cTmp(p.c, p.ty)
      g.release(p)
      g.open "if (" & pt.c & ") {"
      g.move(g.coerce(Val(c: pt.c, ty: pt.ty), ty, operand.line), res)
      g.leave(base)
      g.close()
      g.open "else {"
      g.release(pt)
      inc opened
      tested = true
      continue
    let v = g.coerce(g.expr(operand, ty), ty, operand.line)
    if ty.isObj: g.move(v, res)
    else:
      g.ln res & " = " & v.c & ";"
      g.release(v)
    g.leave(base)
  for _ in 0 ..< opened: g.close()
  Val(c: res, ty: ty, tmp: res, owned: ty.isObj)

proc ifExp(g: Gen; e: Expr; want: Ty): Val =
  var ty = join(g.typeOf(e.b), g.typeOf(e.c))
  if ty.kind == tNull: ty = if want != nil: want else: ptrTo(voidTy)
  let res = g.newTmp(ty)
  var base = g.enter()
  var c = g.cond(e.a)
  if g.fn.deferred.len > g.fn.flushBase and (c.tmp.len == 0 or c.c != c.tmp):
    let t = g.cTmp(c.c, intT)
    g.release(c)
    c = Val(c: t.c, ty: boolTy, tmp: t.tmp)
  g.leave(base)
  g.open "if (" & c.c & ") {"
  g.release(c)
  for i, branch in [e.b, e.c]:
    if i == 1:
      g.close()
      g.open "else {"
    base = g.enter()
    let v = g.coerce(g.expr(branch, ty), ty, branch.line)
    if ty.isObj: g.move(v, res)
    else:
      g.ln res & " = " & v.c & ";"
      g.release(v)
    g.leave(base)
  g.close()
  Val(c: res, ty: ty, tmp: res, owned: ty.isObj)

proc expr(g: Gen; e: Expr; want: Ty = nil): Val =
  if g.pinned.len > 0 and cast[pointer](e) in g.pinned:
    return g.pinned[cast[pointer](e)]
  case e.kind
  of ekName: g.loadName(e)
  of ekInt: intLit(e.s)
  of ekFloat:
    var c = e.s
    if c.allIt(it in {'0'..'9'}): c.add ".0"
    Val(c: c, ty: doubleTy, lit: e.s, litKind: 'f')
  of ekStr: Val(c: g.konst('s', e.s), ty: strTy, lit: e.s, litKind: 's')
  of ekBytes: Val(c: g.konst('b', e.s), ty: bytesTy, lit: e.s, litKind: 'b')
  of ekConst:
    case e.s
    of "None": Val(c: "Py_None", ty: objTy, litKind: 'N')
    of "True": Val(c: "1", ty: boolTy)
    of "False": Val(c: "0", ty: boolTy)
    else: Val(c: "Py_Ellipsis", ty: objTy)
  of ekFStr: g.fstring(e)
  of ekFormatted: err(e, "a format outside an f-string")
  of ekTuple, ekList, ekSet, ekDict: g.display(e)
  of ekAttr: g.attr(e)
  of ekSubscript: g.subscript(e, want)
  of ekSlice:
    let lo = g.sliceBound(e.a)
    let hi = g.sliceBound(e.b)
    let st = g.sliceBound(e.c)
    let r = g.objTmp("PySlice_New(" & lo.c & ", " & hi.c & ", " & st.c & ")",
      e.line)
    g.release(st)
    g.release(hi)
    g.release(lo)
    r
  of ekCall: g.call(e, want)
  of ekUnary:
    if e.s == "not":
      let c = g.cond(e)
      return c
    let v = g.expr(e.a, want)
    if v.ty.isNum:
      if v.litKind == 'i' and e.s == "-":
        var r = intLit(v.lit)
        if r.litKind == 'i':
          return Val(c: "(-" & r.c & ")", ty: r.ty, lit: "-" & v.lit,
            litKind: 'i')
        return Val(c: "", ty: objTy, lit: "-" & v.lit, litKind: 'I')
      if v.litKind == 'f' and e.s == "-":
        return Val(c: "(-" & v.c & ")", ty: v.ty, lit: "-" & v.lit, litKind: 'f')
      let ty = if v.ty.kind == tFloat: v.ty else: promote(v.ty, intT)
      return Val(c: "(" & e.s & v.c & ")", ty: ty, tmp: v.tmp)
    let o = g.toObj(v, e.line)
    let fn = case e.s
      of "-": "PyNumber_Negative"
      of "+": "PyNumber_Positive"
      else: "PyNumber_Invert"
    let r = g.objTmp(fn & "(" & o.c & ")", e.line)
    g.release(o)
    r
  of ekBin:
    let a = g.expr(e.a)
    let b = g.expr(e.b)
    g.binop(e.s, a, b, e.line)
  of ekBoolOp: g.boolOp(e)
  of ekCompare: g.compare(e, true)
  of ekIfExp: g.ifExp(e, want)
  of ekLambda: g.makeFunction(nil, e)
  of ekListComp, ekSetComp, ekDictComp: g.comprehension(e)
  of ekGenExp: g.makeFunction(nil, e)
  of ekStarred: err(e, "`*x` outside a call or a display")
  of ekNamedExpr:
    let v = g.expr(e.b)
    let l = g.findLocal(e.a.s)
    if l != nil and not l.ty.isObj:
      let cv = g.coerce(v, l.ty, e.line)
      g.ln l.c & " = " & cv.c & ";"
      g.release(cv)
      return Val(c: l.c, ty: l.ty)
    let o = g.own(g.toObj(v, e.line))
    g.assignTo(e.a, Val(c: o.c, ty: o.ty), e.line)
    o
  of ekYield, ekYieldFrom: g.yieldExpr(e)
