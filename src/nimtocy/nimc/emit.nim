## `nimc`'s back end: C for one module, from Nim's typed tree (see
## docs/nim-to-c.md). Stage 1: C-only code: procs of C scalars, pointers
## and arrays, `importc` procs, casts and C's arithmetic, in a module made
## for Python 3.15's limited API with opaque objects (abi3t), as the C
## backend's are, on its runtime (cgen/runtime.h).

import std/[strutils, tables, sets]
import compiler/[ast, options, renderer, types, msgs, int128, lineinfos]

const runtimeH = staticRead("../cgen/runtime.h")

type
  NimcError* = object of CatchableError

  Fn = object
    lines: seq[string]
    ind: int
    names: Table[int, string]       ## a local's C name, by symbol id
    used: HashSet[string]
    resultSym: PSym
    ret: PType

  Emitter = object
    conf: ConfigRef
    module: PSym
    modName, file: string
    headers: seq[string]
    protos, bodies: seq[string]
    exports: seq[string]
    defs: seq[string]               ## what puts each def proc in the module
    consts: OrderedTable[string, string]   ## a constant's C variable, by
                                           ## its kind and text
    constDefs: seq[string]
    procNames: Table[int, string]   ## a proc's C name, by symbol id
    lines: Table[string, seq[(string, int)]]
      ## where each line of a file Nim read is from (see `checkFiles`)
    fn: Fn

proc fail(e: Emitter; n: PNode; msg: string) {.noreturn.} =
  let where = if n != nil: toFileLineCol(e.conf, n.info) & " " else: ""
  raise newException(NimcError, where & "nimc: " & msg)

proc srcLine(e: Emitter; info: TLineInfo): int =
  ## The line of the source file, where Nim read the checker's copy of it.
  result = info.line.int
  let path = toFullPath(e.conf, info.fileIndex)
  if path in e.lines and result in 1 .. e.lines[path].len:
    result = e.lines[path][result - 1][1]

proc cstr(s: string): string =
  result = "\""
  for ch in s:
    case ch
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\t': result.add "\\t"
    of '\r': result.add "\\r"
    elif ch < ' ' or ch > '~': result.add "\\" & toOct(ord(ch), 3)
    else: result.add ch
  result.add "\""

proc mangle(s: string): string =
  ## A Nim name as a C identifier: its letters and digits, and the code of
  ## anything else.
  for ch in s:
    if ch in {'a'..'z', 'A'..'Z', '0'..'9', '_'}: result.add ch
    else: result.add "_" & toHex(ord(ch), 2)

# ---------------------------------------------------------------------------
# types

const cNames = {
  # C's own, as cy.nim and system name them
  "cint": "int", "cuint": "unsigned int", "clong": "long",
  "culong": "unsigned long", "clonglong": "long long",
  "culonglong": "unsigned long long", "cshort": "short",
  "cushort": "unsigned short", "cchar": "char", "cschar": "signed char",
  "cuchar": "unsigned char", "csize_t": "size_t", "cfloat": "float",
  "cdouble": "double", "clongdouble": "long double",
  "int8": "int8_t", "int16": "int16_t", "int32": "int32_t",
  "int64": "int64_t", "uint8": "uint8_t", "uint16": "uint16_t",
  "uint32": "uint32_t", "uint64": "uint64_t", "byte": "uint8_t",
  "int8_t": "int8_t", "int16_t": "int16_t", "int32_t": "int32_t",
  "int64_t": "int64_t", "uint8_t": "uint8_t", "uint16_t": "uint16_t",
  "uint32_t": "uint32_t", "uint64_t": "uint64_t", "intptr_t": "intptr_t",
  "uintptr_t": "uintptr_t", "intmax_t": "intmax_t", "uintmax_t": "uintmax_t",
  "size_t": "size_t", "ssize_t": "Py_ssize_t", "ptrdiff_t": "ptrdiff_t",
  "Py_ssize_t": "Py_ssize_t",
  # Nim's, as the translator has them: `int` is a Py_ssize_t, `bint` a
  # C int, `bool` C99's
  "int": "Py_ssize_t", "uint": "size_t", "float": "double",
  "float64": "double", "float32": "float", "bool": "bool", "bint": "int",
  "char": "char", "pointer": "void *"}.toTable

proc cType(e: Emitter; t: PType; n: PNode = nil): string =
  ## The C type of `t` (an array's is its item's: see `decl`).
  if t == nil: return "void"
  if t.sym != nil and t.sym.name.s in cNames and
      t.kind notin {tyGenericInst, tyGenericBody}:
    return cNames[t.sym.name.s]
  case t.kind
  of tyVoid: "void"
  of tyGenericInst:
    let head = t.genericHead
    if head != nil and head.sym != nil and head.sym.name.s in ["Const", "Cconst"]:
      "const " & e.cType(t.skipModifier, n)
    else: e.cType(t.skipModifier, n)
  of tyAlias, tySink, tyDistinct, tyTypeDesc: e.cType(t.skipModifier, n)
  of tyPtr, tyVar, tyLent:
    let item = t.elementType
    if item.skipTypes({tyGenericInst, tyAlias}).kind == tyUncheckedArray:
      e.cType(item.skipTypes({tyGenericInst, tyAlias}).elementType, n) & " *"
    else: e.cType(item, n) & " *"
  of tyPointer: "void *"
  of tyCstring: "char *"
  of tyBool: "bool"
  of tyChar: "char"
  of tyInt: "Py_ssize_t"
  of tyInt8: "int8_t"
  of tyInt16: "int16_t"
  of tyInt32: "int32_t"
  of tyInt64: "int64_t"
  of tyUInt: "size_t"
  of tyUInt8: "uint8_t"
  of tyUInt16: "uint16_t"
  of tyUInt32: "uint32_t"
  of tyUInt64: "uint64_t"
  of tyFloat, tyFloat64: "double"
  of tyFloat32: "float"
  of tyArray, tyUncheckedArray: e.cType(t.elementType, n)
  of tyRange: e.cType(t.elementType, n)
  else: e.fail(n, "no C type yet for `" & typeToString(t) & "` (" & $t.kind & ")")

proc decl(e: Emitter; t: PType; name: string; n: PNode = nil): string =
  ## `t name`, as C declares it (`uint8_t four[4]`).
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink})
  if s.kind == tyArray:
    let len = toInt64(lengthOrd(e.conf, s))
    e.decl(s.elementType, name & "[" & $len & "]", n)
  elif s.kind == tyPtr and s.elementType.skipTypes({tyGenericInst,
      tyAlias}).kind == tyArray:
    # (a pointer to an array: C's `T (*p)[n]`)
    let a = s.elementType.skipTypes({tyGenericInst, tyAlias})
    e.decl(a.elementType, "(*" & name & ")[" &
      $toInt64(lengthOrd(e.conf, a)) & "]", n)
  else:
    let c = e.cType(t, n)
    if c.endsWith("*"): c & name else: c & " " & name

proc isVoid(t: PType): bool = t == nil or t.kind == tyVoid

proc konst(e: var Emitter; kind: char; s: string): string =
  ## The C variable of a constant made when the module starts (see
  ## `__ntc_make_consts`): 'n' an interned name, 's' a str.
  let key = kind & s
  if key in e.consts: return e.consts[key]
  result =
    if kind == 'n' and s.len < 60 and s.allCharsInSet({'a'..'z', 'A'..'Z',
        '0'..'9', '_'}): "__ntc_n_" & s
    else: "__ntc_k" & $e.consts.len
  e.consts[key] = result
  e.constDefs.add "{&" & result & ", '" & kind & "', " & cstr(s) & ", " &
    $s.len & "},"

# ---------------------------------------------------------------------------
# names

proc procName(e: var Emitter; s: PSym): string =
  if sfImportc in s.flags:
    return s.loc.snippet
  if s.itemId.item.int in e.procNames: return e.procNames[s.itemId.item.int]
  result = "__ntc_f_" & mangle(e.modName) & "_" & mangle(s.name.s)
  var k = 1
  let base = result
  for v in e.procNames.values:
    if v == result:
      inc k
      result = base & "_" & $k
  e.procNames[s.itemId.item.int] = result

proc localName(e: var Emitter; s: PSym): string =
  let id = s.itemId.item.int
  if id in e.fn.names: return e.fn.names[id]
  result = "v_" & mangle(s.name.s)
  var k = 1
  let base = result
  while result in e.fn.used:
    inc k
    result = base & "_" & $k
  e.fn.used.incl result
  e.fn.names[id] = result

# ---------------------------------------------------------------------------
# expressions

proc ln(e: var Emitter; s: string) = e.fn.lines.add "  ".repeat(e.fn.ind) & s

proc expr(e: var Emitter; n: PNode): string
proc stmt(e: var Emitter; n: PNode)

proc castTo(e: Emitter; t: PType; c: string; n: PNode): string =
  "((" & e.cType(t, n) & ")(" & c & "))"

proc isUnsigned(t: PType): bool =
  t.skipTypes(abstractRange).kind in {tyUInt .. tyUInt64, tyChar}

proc magicCall(e: var Emitter; n: PNode; m: TMagic): string =
  template arg(i: int): string = e.expr(n[i])
  proc bin(e: var Emitter; op: string): string =
    "(" & e.expr(n[1]) & " " & op & " " & e.expr(n[2]) & ")"
  case m
  of mAddI, mAddU, mAddF64: e.castTo(n.typ, e.bin("+"), n)
  of mSubI, mSubU, mSubF64: e.castTo(n.typ, e.bin("-"), n)
  of mMulI, mMulU, mMulF64: e.castTo(n.typ, e.bin("*"), n)
  of mDivI, mDivU, mDivF64: e.castTo(n.typ, e.bin("/"), n)
  of mModI, mModU: e.castTo(n.typ, e.bin("%"), n)
  of mBitandI: e.castTo(n.typ, e.bin("&"), n)
  of mBitorI: e.castTo(n.typ, e.bin("|"), n)
  of mBitxorI: e.castTo(n.typ, e.bin("^"), n)
  of mShlI: e.castTo(n.typ, e.bin("<<"), n)
  of mShrI:
    # Nim's `shr` is logical
    let u = "u" & e.cType(n[1].typ, n).replace("int", "int").strip
    discard u
    e.castTo(n.typ, "((" & (if isUnsigned(n[1].typ): e.cType(n[1].typ, n)
      else: "uint64_t") & ")" & arg(1) & " >> " & arg(2) & ")", n)
  of mAshrI: e.castTo(n.typ, e.bin(">>"), n)
  of mEqI, mEqB, mEqCh, mEqEnum, mEqRef, mEqF64, mEqProc, mEqCString:
    e.bin("==")
  of mLeI, mLeU, mLeF64, mLeEnum, mLeCh, mLeB, mLePtr: e.bin("<=")
  of mLtI, mLtU, mLtF64, mLtEnum, mLtCh, mLtB, mLtPtr: e.bin("<")
  of mAnd: e.bin("&&")
  of mOr: e.bin("||")
  of mXor: e.bin("!=")
  of mNot: "(!" & arg(1) & ")"
  of mUnaryMinusI, mUnaryMinusI64, mUnaryMinusF64:
    e.castTo(n.typ, "-" & arg(1), n)
  of mUnaryPlusI, mUnaryPlusF64: arg(1)
  of mBitnotI: e.castTo(n.typ, "~" & arg(1), n)
  of mIsNil: "(" & arg(1) & " == NULL)"
  of mSizeOf:
    let t = n[1].typ.skipTypes({tyTypeDesc})
    "sizeof(" & e.decl(t, "", n).strip & ")"
  of mOrd, mChr: e.castTo(n.typ, arg(1), n)
  of mAddr: "(&" & arg(1) & ")"
  else: e.fail(n, "no C yet for Nim's `" & $m & "`")

proc fromCy(s: PSym): bool =
  ## Whether `s` is one of cy.nim's, the checker's declarations of Python
  ## and C, which have no body: each has its C here.
  var o = s.owner
  while o != nil and o.kind != skModule: o = o.owner
  o != nil and o.name.s == "cy"

proc cyCall(e: var Emitter; n: PNode; s: PSym): string =
  template arg(i: int): string = e.expr(n[i])
  case s.name.s
  of "pySizeOf":
    let t = n[1].typ.skipTypes({tyTypeDesc})
    "sizeof(" & e.decl(t, "", n).strip & ")"
  of "*", "+", "-":
    # (a size counted with an integer: C's arithmetic, in a size_t)
    "((size_t)" & arg(1) & " " & s.name.s & " (size_t)" & arg(2) & ")"
  of "div": "((size_t)" & arg(1) & " / (size_t)" & arg(2) & ")"
  of "mod": "((size_t)" & arg(1) & " % (size_t)" & arg(2) & ")"
  else: e.fail(n, "cy.nim's `" & s.name.s & "` has no C yet")

proc callArgs(e: var Emitter; n: PNode): string =
  var args: seq[string]
  for i in 1 ..< n.len: args.add e.expr(n[i])
  args.join(", ")

proc expr(e: var Emitter; n: PNode): string =
  case n.kind
  of nkSym:
    let s = n.sym
    case s.kind
    of skParam, skVar, skLet, skForVar, skResult, skTemp:
      if sfGlobal in s.flags:
        e.fail(n, "no module-level variables yet")
      e.localName(s)
    of skConst:
      if s.astdef == nil: e.fail(n, "a constant with no value")
      e.expr(s.astdef)
    of skEnumField: $s.position
    of skProc, skFunc: e.procName(s)
    else: e.fail(n, "no C yet for a " & $s.kind)
  of nkCharLit: e.castTo(n.typ, $n.intVal, n)
  of nkIntLit .. nkInt64Lit:
    let v = n.intVal
    let lit = if v == low(int64): "(-9223372036854775807LL - 1)"
              elif v > int32.high or v < int32.low: $v & "LL"
              else: $v
    if n.typ != nil and n.typ.skipTypes(abstractRange).kind in
        {tyInt .. tyUInt64, tyChar}:
      e.castTo(n.typ, lit, n)
    else: lit
  of nkUIntLit .. nkUInt64Lit:
    e.castTo(n.typ, $cast[uint64](n.intVal) & "ULL", n)
  of nkFloatLit .. nkFloat64Lit: $n.floatVal
  of nkStrLit .. nkTripleStrLit: cstr(n.strVal)
  of nkNilLit: "NULL"
  of nkCallKinds:
    if n[0].kind != nkSym: e.fail(n, "a call of a value is not done yet")
    let s = n[0].sym
    if s.magic != mNone: return e.magicCall(n, s.magic)
    if fromCy(s) and s.kind != skConverter: return e.cyCall(n, s)
    if s.kind == skConverter:
      # (cy.nim's converters between C's scalars are C's conversions)
      if n.len != 2: e.fail(n, "a converter of " & $(n.len - 1) & " arguments")
      return e.castTo(n.typ, e.expr(n[1]), n)
    e.procName(s) & "(" & e.callArgs(n) & ")"
  of nkConv, nkHiddenStdConv, nkHiddenSubConv, nkCast:
    let src = n[1]
    let src0 = src.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyRange})
    let to = n.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyRange})
    if src0.kind == tyArray and to.kind in {tyPtr, tyArray, tyOpenArray}:
      e.expr(src)   # (an array is its first item's address to C)
    elif to.kind == tyArray or src0.kind == tyNil: e.expr(src)
    else: e.castTo(n.typ, e.expr(src), n)
  of nkHiddenAddr, nkAddr: "(&" & e.expr(n[0]) & ")"
  of nkHiddenDeref, nkDerefExpr: "(*" & e.expr(n[0]) & ")"
  of nkBracketExpr:
    let a = n[0].typ.skipTypes(abstractVar + {tyGenericInst, tyAlias})
    if a.kind in {tyArray, tyPtr, tyUncheckedArray}:
      var idx = e.expr(n[1])
      if a.kind == tyArray:
        let first = toInt64(firstOrd(e.conf, a.indexType))
        if first != 0: idx = "(" & idx & " - " & $first & ")"
      e.expr(n[0]) & "[" & idx & "]"
    else: e.fail(n, "indexing a `" & typeToString(a) & "` is not done yet")
  of nkPar:
    if n.len == 1: "(" & e.expr(n[0]) & ")"
    else: e.fail(n, "a tuple is not done yet")
  of nkStmtListExpr:
    # (what comes before the value runs first)
    for i in 0 ..< n.len - 1: e.stmt(n[i])
    e.expr(n[^1])
  else: e.fail(n, "no C yet for " & $n.kind)

# ---------------------------------------------------------------------------
# statements

proc body(e: var Emitter; n: PNode) =
  inc e.fn.ind
  e.stmt(n)
  dec e.fn.ind

proc declareLocal(e: var Emitter; s: PSym; value: PNode; n: PNode) =
  let name = e.localName(s)
  let t = s.typ.skipTypes({tyGenericInst, tyAlias, tySink})
  if value == nil or value.kind == nkEmpty:
    # Nim's variables start out zeroed
    if t.kind == tyArray: e.ln e.decl(s.typ, name, n) & " = {0};"
    else: e.ln e.decl(s.typ, name, n) & " = 0;"
  elif t.kind == tyArray:
    e.ln e.decl(s.typ, name, n) & ";"
    e.ln "memcpy(" & name & ", " & e.expr(value) & ", sizeof(" & name & "));"
  else:
    e.ln e.decl(s.typ, name, n) & " = " & e.expr(value) & ";"

proc assign(e: var Emitter; dst, src: PNode) =
  let t = dst.typ.skipTypes({tyGenericInst, tyAlias, tySink})
  let d = e.expr(dst)
  if t.kind == tyArray:
    e.ln "memcpy(" & d & ", " & e.expr(src) & ", sizeof(" & d & "));"
  else:
    e.ln d & " = " & e.expr(src) & ";"

proc stmt(e: var Emitter; n: PNode) =
  case n.kind
  of nkStmtList, nkStmtListExpr:
    for c in n: e.stmt(c)
  of nkEmpty, nkCommentStmt, nkPragma, nkTypeSection, nkProcDef, nkFuncDef,
     nkTemplateDef, nkMacroDef, nkIteratorDef, nkConverterDef: discard
  of nkLetSection, nkVarSection:
    for d in n:
      if d.kind == nkCommentStmt: continue
      if d.kind != nkIdentDefs or d.len != 3:
        e.fail(d, "unpacking in a declaration is not done yet")
      var target = d[0]
      if target.kind == nkPragmaExpr: target = target[0]
      if target.kind != nkSym: e.fail(d, "a declaration of no symbol")
      e.declareLocal(target.sym, d[2], d)
  of nkAsgn, nkFastAsgn, nkSinkAsgn: e.assign(n[0], n[1])
  of nkReturnStmt:
    if n[0].kind != nkEmpty: e.stmt(n[0])
    e.ln(if e.fn.ret.isVoid: "return;" else: "return " & e.localName(e.fn.resultSym) & ";")
  of nkIfStmt:
    for i, branch in n:
      if branch.kind == nkElifBranch:
        e.ln (if i == 0: "if (" else: "else if (") & e.expr(branch[0]) & ") {"
        e.body(branch[1])
        e.ln "}"
      else:
        e.ln "else {"
        e.body(branch[0])
        e.ln "}"
  of nkWhileStmt:
    e.ln "while (" & e.expr(n[0]) & ") {"
    e.body(n[1])
    e.ln "}"
  of nkBlockStmt:
    e.ln "{"
    e.body(n[1])
    e.ln "}"
  of nkBreakStmt:
    if n[0].kind != nkEmpty: e.fail(n, "`break` out of a named block is not done yet")
    e.ln "break;"
  of nkContinueStmt: e.ln "continue;"
  of nkDiscardStmt:
    if n[0].kind != nkEmpty: e.ln "(void)" & e.expr(n[0]) & ";"
  of nkCallKinds:
    if n[0].kind == nkSym and n[0].sym.magic in {mInc, mDec}:
      let op = if n[0].sym.magic == mInc: " += " else: " -= "
      e.ln e.expr(n[1]) & op & (if n.len > 2: e.expr(n[2]) else: "1") & ";"
    else:
      e.ln e.expr(n) & ";"
  else: e.fail(n, "no C yet for the statement " & $n.kind)

# ---------------------------------------------------------------------------
# procs and the module

proc signature(e: var Emitter; s: PSym; name: string; names = true): string =
  ## `name`'s C declaration; without `names`, as another module checks it
  ## (`int (char *, int)`).
  var params: seq[string]
  let t = s.typ
  for i in 1 ..< t.n.len:
    let p = t.n[i].sym
    params.add e.decl(p.typ, (if names: e.localName(p) else: ""), t.n[i]).strip
  let ret = t.returnType
  (if ret.isVoid: "void " else: e.cType(ret, s.ast) &
    (if e.cType(ret, s.ast).endsWith("*"): "" else: " ")) & name & "(" &
    (if params.len == 0: "void" else: params.join(", ")) & ")"

proc emitProc(e: var Emitter; s: PSym) =
  e.fn = Fn()
  let name = e.procName(s)
  let sig = e.signature(s, name)
  e.protos.add "static " & sig & ";"
  e.fn.ret = s.typ.returnType
  if not e.fn.ret.isVoid:
    e.fn.resultSym = s.ast[resultPos].sym
  e.fn.ind = 1
  if not e.fn.ret.isVoid:
    e.declareLocal(e.fn.resultSym, nil, s.ast)
  e.stmt(s.ast[bodyPos])
  if not e.fn.ret.isVoid and not e.fn.lines[^1].strip.startsWith("return "):
    e.ln "return " & e.localName(e.fn.resultSym) & ";"
  e.bodies.add "static " & sig & " {\n" & e.fn.lines.join("\n") & "\n}"
  if sfExported in s.flags:
    e.exports.add "  if (__ntc_export(" & cstr(s.name.s) & ", (void *)" & name &
      ", " & cstr(e.signature(s, "", names = false)) & ") < 0) return -1;"

proc hasPragma(s: PSym; names: openArray[string]): bool =
  if s.ast == nil or s.ast.len <= pragmasPos: return false
  for p in s.ast[pragmasPos]:
    let head = if p.kind == nkExprColonExpr: p[0] else: p
    if head.kind in {nkSym, nkIdent} and
        (if head.kind == nkSym: head.sym.name.s else: head.ident.s) in names:
      return true

type Kind = enum kInt, kFloat, kBool, kOther

proc kindOf(t: PType): Kind =
  case t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind
  of tyInt .. tyInt64, tyUInt .. tyUInt64, tyChar, tyEnum: kInt
  of tyFloat .. tyFloat64: kFloat
  of tyBool: kBool
  else: kOther

proc emitWrapper(e: var Emitter; s: PSym) =
  ## A def proc's Python function: its arguments parsed and converted as
  ## Cython's are, the C function called, its result boxed.
  let name = e.procName(s)
  let w = name.replace("__ntc_f_", "__ntc_w_")
  let t = s.typ
  let n = t.n.len - 1
  let line = $e.srcLine(s.info)
  var L: seq[string]
  var names, required, conv, args: seq[string]
  for i in 1 .. n:
    let p = t.n[i].sym
    names.add "&" & e.konst('n', p.name.s)
    let hasDefault = p.ast != nil and p.ast.kind != nkEmpty
    required.add(if hasDefault: "0" else: "1")
    let v = "__ntc_v" & $i
    let ct = e.cType(p.typ, t.n[i])
    L.add "  " & e.decl(p.typ, v, t.n[i]) & ";"
    let o = "__ntc_a[" & $(i - 1) & "]"
    var c: string
    case kindOf(p.typ)
    of kInt:
      c = "__NTC_AS_INT(" & ct & ", " & o & ", " & v & ", goto __ntc_Lerr);"
    of kFloat:
      c = v & " = (" & ct & ")PyFloat_AsDouble(" & o & "); if (" & v &
        " == -1 && PyErr_Occurred()) goto __ntc_Lerr;"
    of kBool:
      c = "{ int __ntc_t = PyObject_IsTrue(" & o & "); if (__ntc_t < 0) goto __ntc_Lerr; " &
        v & " = __ntc_t; }"
    of kOther:
      e.fail(p.ast, "a def proc's parameter of `" & typeToString(p.typ) &
        "` is not done yet")
    if hasDefault:
      let saved = e.fn
      let d = e.expr(p.ast)
      e.fn = saved
      c = "if (" & o & ") { " & c & " } else " & v & " = " & d & ";"
    conv.add "  " & c
    args.add v
  let ret = t.returnType
  var head: seq[string]
  head.add "static PyObject **const __ntc_an_" & w[8 .. ^1] & "[] = {" &
    (if n == 0: "NULL" else: names.join(", ")) & "};"
  head.add "static PyObject *" & w & "(PyObject *__ntc_self, PyObject *const *__ntc_args, Py_ssize_t __ntc_nargs, PyObject *__ntc_kwnames) {"
  head.add "  PyObject *__ntc_a[" & $max(n, 1) & "];"
  let parse = "__ntc_parse(" & cstr(s.name.s) & ", __ntc_args, __ntc_nargs, __ntc_kwnames, __ntc_an_" &
    w[8 .. ^1] & ", 0, " & $n & ", 0, " & cstr(required.join) & ", __ntc_a, NULL, NULL) < 0"
  var body = head & L
  if n == 0:
    body.add "  if (__ntc_unlikely((__ntc_kwnames || __ntc_nargs != 0) && " & parse & ")) goto __ntc_Lerr;"
  else:
    body.add "  if (__ntc_likely(!__ntc_kwnames && __ntc_nargs == " & $n & ")) {"
    for i in 0 ..< n: body.add "    __ntc_a[" & $i & "] = __ntc_args[" & $i & "];"
    body.add "  } else if (__ntc_unlikely(" & parse & ")) goto __ntc_Lerr;"
  body.add conv
  let call = name & "(" & args.join(", ") & ")"
  if ret.isVoid:
    body.add "  " & call & ";"
    body.add "  return Py_NewRef(Py_None);"
  else:
    let rt = e.cType(ret, s.ast)
    body.add "  { " & e.decl(ret, "__ntc_r", s.ast) & " = " & call & ";"
    case kindOf(ret)
    of kInt: body.add "    return __NTC_FROM_INT(" & rt & ", __ntc_r); }"
    of kFloat: body.add "    return PyFloat_FromDouble((double)__ntc_r); }"
    of kBool: body.add "    return PyBool_FromLong(__ntc_r); }"
    of kOther:
      e.fail(s.ast, "a def proc's result of `" & typeToString(ret) &
        "` is not done yet")
  body.add "  __ntc_Lerr:;"
  body.add "  __ntc_traceback(" & cstr(s.name.s) & ", " & line & ");"
  body.add "  return NULL;"
  body.add "}"
  e.bodies.add body.join("\n")
  let qual = e.konst('s', s.name.s)
  e.defs.add "  { PyObject *f = __ntc_func_new(" & w & ", " & e.konst('n', s.name.s) &
    ", " & qual & ", NULL, NULL);"
  e.defs.add "    if (!f || PyDict_SetItem(__ntc_d, " & e.konst('n', s.name.s) &
    ", f) < 0) { Py_XDECREF(f); return -1; }"
  e.defs.add "    Py_DECREF(f); }"

proc emitModule*(conf: ConfigRef; module: PSym; symbols: seq[PSym];
                 modName, file: string;
                 lines: Table[string, seq[(string, int)]]): string =
  ## The C of `module`, whose top-level symbols are `symbols`. `lines` maps
  ## the lines of the checker's copies to the source's.
  var e = Emitter(conf: conf, module: module, modName: modName, file: file,
    lines: lines)
  for s in symbols:
    if s.kind notin {skProc, skFunc}: continue
    if sfImportc in s.flags:
      # a C function: its header declares it (as Nim includes it: a name
      # in "" or <> is used as it is)
      if s.annex != nil and s.annex.path != nil and
          s.annex.path.kind in {nkStrLit .. nkTripleStrLit}:
        let h = s.annex.path.strVal
        let inc = if h.len > 0 and h[0] in {'"', '<'}: h else: "\"" & h & "\""
        if inc notin e.headers: e.headers.add inc
      continue
    if s.magic != mNone or s.ast == nil or s.ast.len <= bodyPos: continue
    if s.isGenericRoutine or s.ast[genericParamsPos].kind != nkEmpty:
      continue   # (made for each use)
    e.emitProc(s)
    if s.hasPragma(["def", "py", "cpdef"]): e.emitWrapper(s)
  var o: seq[string]
  o.add "/* Generated by nimc from " & file & "; do not edit. */"
  o.add runtimeH
  for h in e.headers: o.add "#include " & h
  if e.consts.len > 0:
    var vars: seq[string]
    for v in e.consts.values: vars.add v
    o.add "static PyObject *" & vars.join(", *") & ";"
  o.add e.protos
  o.add e.bodies
  o.add "static __ntc_const __ntc_consts[] = {"
  for d in e.constDefs: o.add "  " & d
  o.add "  {NULL, 0, NULL, 0}\n};"
  o.add "static int __ntc_exec(PyObject *__ntc_module) {"
  o.add "  if (__ntc_start(__ntc_module, " & cstr(file) & ") < 0) return -1;"
  o.add "  if (__ntc_make_consts(__ntc_consts) < 0) return -1;"
  o.add e.exports
  o.add e.defs
  o.add "  return 0;\n}"
  let short = modName.split('.')[^1]
  o.add "PyABIInfo_VAR(__ntc_abi);"
  o.add "static PySlot __ntc_module_slots[] = {"
  o.add "  PySlot_STATIC_DATA(Py_mod_name, " & cstr(modName) & "),"
  o.add "  PySlot_DATA(Py_mod_abi, &__ntc_abi),"
  o.add "  PySlot_FUNC(Py_mod_exec, __ntc_exec),"
  o.add "  PySlot_DATA(Py_mod_multiple_interpreters, Py_MOD_MULTIPLE_INTERPRETERS_NOT_SUPPORTED),"
  o.add "  PySlot_DATA(Py_mod_gil, Py_MOD_GIL_NOT_USED),"
  o.add "  PySlot_END\n};"
  o.add "PyMODEXPORT_FUNC PyModExport_" & short & "(void) { return __ntc_module_slots; }"
  o.join("\n") & "\n"
