# Included by rules.nim: see there.
#
# The rules of expressions: comparisons whose answer the types decide,
# conditions that are no `bool`, indexes that are out of bounds as written,
# a block that is a value and is left by `break`, and Python's comprehension
# syntax. Each is checked on the typed tree, where prelude.nim's converters have
# made the comparison or condition Nim's; what the source wrote (an operator,
# a literal) is read from the checker's copy of the module at the node.
# A `when` is gone from the typed tree: its conditions are read from the
# source's parse.

import compiler/[idents, parser]

proc xrLine(e: Emitter; info: TLineInfo): string =
  ## The line of the checker's copy at `info`, where that is the module's
  ## own (not prelude.nim's, nor another module's template's); else "".
  let path = toFullPath(e.conf, info.fileIndex)
  let line = info.line.int
  if path notin e.lines or line notin 1 .. e.lines[path].len: return ""
  if absPath(e.lines[path][line - 1][0]) != e.ownFile: return ""
  if path notin e.sources or line notin 1 .. e.sources[path].len: return ""
  e.sources[path][line - 1]

proc xrText(e: Emitter; n: PNode): string =
  ## The module's text from `n` to the end of its line, or "".
  let line = e.xrLine(n.info)
  let c = n.info.col.int
  if c < 0 or c >= line.len: "" else: line[c .. ^1]

proc xrBare(n: PNode): PNode =
  ## `n` without the conversions that Nim and prelude.nim's converters put
  ## around it, nor the statement list of a template's expansion: the value
  ## as the source wrote it.
  result = n
  while result != nil:
    case result.kind
    of nkHiddenStdConv, nkHiddenSubConv, nkHiddenCallConv:
      result = result[^1]
    of nkStmtListExpr:
      if result.len == 2 and result[0].kind == nkEmpty: result = result[1]
      else: return
    of nkPar:
      if result.len == 1: result = result[0] else: return
    else: return

proc xrCallee(n: PNode): PSym =
  ## The proc that `n` calls, if it is a call.
  if n.kind in nkCallKinds and n.len > 0 and n[0].kind == nkSym: n[0].sym
  else: nil

proc xrShown(n: PNode): string =
  renderTree(xrBare(n), {renderNoComments})

proc xrIntLiteral(e: Emitter; n: PNode): (bool, BiggestInt) =
  ## Whether `n` is an integer literal as the source writes it (`-1`, not
  ## a constant's value), and its value.
  let b = xrBare(n)
  if b.kind notin {nkIntLit .. nkInt64Lit}: return (false, 0)
  let t = e.xrText(b)
  if t.len > 0 and (t[0] in Digits or t.len > 1 and t[0] == '-' and t[1] in Digits):
    return (true, b.intVal)
  (false, 0)

proc xrLiteral(e: Emitter; n: PNode): bool =
  ## Whether `n` is a literal as the source writes it: a number or string.
  let b = xrBare(n)
  if b.kind notin {nkIntLit .. nkFloat128Lit, nkStrLit .. nkTripleStrLit}:
    return false
  let t = e.xrText(b)
  t.len > 0 and (t[0] in Digits + {'"'} or
    t.len > 1 and t[0] == '-' and t[1] in Digits)

proc xrArticle(name: string): string =
  if name.len > 0 and name[0].toLowerAscii in {'a', 'e', 'i', 'o', 'u'}: "an"
  else: "a"

proc xrCName(e: var Emitter; t: PType): string =
  ## A C number's type, as C names it (`unsigned int`, `int8_t`).
  var t = t
  while t != nil:
    if t.sym != nil and t.sym.name.s in cNames: return cNames[t.sym.name.s]
    if t.kind in {tyAlias, tyGenericInst, tyVar, tyLent, tySink}: t = t.skipModifier
    else: break
  if t == nil: "" else: e.cType(t)

proc xrPyName(t: PType): string =
  ## The builtin Python type (`str`, `list`, `int`, ...) that a value of `t`
  ## is, or "".
  var t = t
  while t != nil:
    case t.kind
    of tyVar, tyLent, tySink, tyAlias: t = t.skipModifier
    of tyGenericInst:
      let head = t.genericHead
      if head != nil and head.sym != nil:
        case head.sym.name.s
        of "PyListOf": return "list"
        of "PySetOf": return "set"
        of "PyTupleOf": return "tuple"
        else: discard
      t = t.skipModifier
    of tyString: return "str"
    of tyRef:
      let name = if t.sym != nil: t.sym.name.s else: ""
      return case name
        of "PyList", "PyListOf": "list"
        of "PyDict": "dict"
        of "PyTuple", "PyTupleOf": "tuple"
        of "PySet", "PySetOf": "set"
        of "PyBytes": "bytes"
        of "PyStr": "str"
        of "PyByteArray", "Bytearray": "bytearray"
        of "PyInt": "int"
        of "PyFloat": "float"
        of "PyBool": "bool"
        else: ""
    else: return ""
  ""

proc xrNumber(t: PType): bool =
  ## A C number or `bool`.
  t != nil and t.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
    {tyInt .. tyInt64, tyUInt .. tyUInt64, tyFloat .. tyFloat128, tyBool, tyChar}

proc xrEnum(t: PType): PType =
  ## The enum `t` is, or nil.
  if t == nil: return nil
  let s = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  if s.kind == tyEnum: s else: nil

proc xrSpecial(e: Emitter; c: ClassInfo; special: string): bool =
  ## Whether the class `c`, or a base of it, has the special method
  ## `special` (`__eq__`, `__len__`).
  var c = c
  while c != nil:
    for p in e.run.methodProcs:
      if specialName(p) == special and e.methodClass(p) == c: return true
    c = c.base

proc xrDerives(c, base: ClassInfo): bool =
  var c = c
  while c != nil:
    if c == base: return true
    c = c.base

# What `==` can tell of a value of a type, and the type's name.
type XrKind = enum
  xkUnknown   ## anything: a Python object, a class that may define `=eq`
  xkNumber    ## a C number or bool, or Python's int, float or bool
  xkEnum
  xkStr
  xkBytes
  xkList
  xkTuple
  xkDict
  xkSet
  xkPtr
  xkClass     ## a final class without `=eq`, nor a base with one

proc xrKind(e: var Emitter; t: PType): (XrKind, string) =
  if t == nil: return (xkUnknown, "")
  let s = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  if s.kind in {tyPtr, tyPointer, tyCstring}: return (xkPtr, "")
  let en = xrEnum(t)
  if en != nil and en.sym != nil: return (xkEnum, en.sym.name.s)
  if xrNumber(t): return (xkNumber, e.xrCName(t))
  case xrPyName(t)
  of "int", "float", "bool": return (xkNumber, xrPyName(t))
  of "str": return (xkStr, "str")
  of "bytes", "bytearray": return (xkBytes, xrPyName(t))
  of "list": return (xkList, "list")
  of "tuple": return (xkTuple, "tuple")
  of "dict": return (xkDict, "dict")
  of "set": return (xkSet, "set")
  else: discard
  let c = e.classOfType(t)
  if c != nil and c.final and not e.xrSpecial(c, "__eq__"):
    return (xkClass, c.name)
  (xkUnknown, "")

proc xrSide(e: var Emitter; n: PNode; k: XrKind; name: string): string =
  ## What a side of a comparison is, for an error.
  if e.xrLiteral(n): return "`" & xrShown(n) & "`"
  case k
  of xkPtr: "a pointer"
  of xkEnum: xrArticle(name) & " `" & name & "` (an enum)"
  of xkClass: xrArticle(name) & " `" & name & "`"
  else:
    if xrPyName(xrBare(n).typ).len > 0: "a Python `" & name & "`"
    else: "a C `" & name & "`"

proc xrNeverEqual(e: var Emitter; n: PNode; op: string; a, b: PNode) =
  ## `x == y` where no value of `x`'s type equals one of `y`'s: a `str` and
  ## an `int`, two enums, a final class and anything not of its line.
  for x in [a, b]:
    # (a character, or a `[...]`/`{...}` built to its other side's type)
    let t = e.xrText(xrBare(x))
    if t.len > 0 and t[0] in {'\'', '[', '{', '(', '@'}: return
  let (ka, na) = e.xrKind(xrBare(a).typ)
  let (kb, nb) = e.xrKind(xrBare(b).typ)
  if ka == xkUnknown or kb == xkUnknown: return
  let never =
    if ka == kb:
      case ka
      of xkEnum: na != nb
      of xkClass:
        let (ca, cb) = (e.classOfType(xrBare(a).typ), e.classOfType(xrBare(b).typ))
        not xrDerives(ca, cb) and not xrDerives(cb, ca)
      else: false
    else:
      # (an enum is a C int, which compares with a number; a pointer with a
      # number is C's business)
      not ({ka, kb} == {xkNumber, xkEnum} or {ka, kb} == {xkNumber, xkPtr})
  if not never: return
  e.report(n, "`" & xrShown(a) & " " & op & " " & xrShown(b) & "` compares " &
    e.xrSide(a, ka, na) & " with " & e.xrSide(b, kb, nb) &
    ", which are never equal, so it is always " &
    (if op == "==": "false" else: "true"))

proc xrRange(e: var Emitter; n: PNode; op: string; a, b: PNode) =
  ## `u == -1` of an unsigned `u`, `i < 300` of an `int8`: a literal that
  ## the integer cannot reach makes the answer the same for every value.
  let written = op
  var op = op
  var (isLit, c) = e.xrIntLiteral(b)
  var x = a
  if not isLit:
    (isLit, c) = e.xrIntLiteral(a)
    if not isLit: return
    x = b
    op = case op   # (`3 < x` is `x > 3`)
      of "<": ">"
      of "<=": ">="
      of ">": "<"
      of ">=": "<="
      else: op
  if e.xrIntLiteral(x)[0]: return
  let t = xrBare(x).typ
  if t == nil: return
  let s = t.skipTypes(abstractRange + {tyGenericInst, tyAlias})
  let (signed, size) = case s.kind
    of tyInt8: (true, 1)
    of tyUInt8: (false, 1)
    of tyInt16: (true, 2)
    of tyUInt16: (false, 2)
    of tyInt32: (true, 4)
    of tyUInt32: (false, 4)
    of tyInt, tyInt64: (true, 8)
    of tyUInt, tyUInt64: (false, 8)
    else: (true, 0)
  if size == 0: return
  if size == 8 and not signed and c > 0: return   # (its top is past int64's)
  let bits = 8 * size
  let (lo, top) =
    if size == 8: ((if signed: low(BiggestInt) else: 0), high(BiggestInt))
    elif signed: (-(BiggestInt(1) shl (bits - 1)), (BiggestInt(1) shl (bits - 1)) - 1)
    else: (BiggestInt(0), (BiggestInt(1) shl bits) - 1)
  proc holds(op: string; a, b: BiggestInt): bool =
    case op
    of "==": a == b
    of "!=": a != b
    of "<": a < b
    of "<=": a <= b
    of ">": a > b
    else: a >= b
  let constant =
    if op in ["==", "!="]: c < lo or c > top
    else: holds(op, lo, c) == holds(op, top, c)
  if constant:
    e.report(n, "`" & xrShown(a) & " " & written & " " & xrShown(b) & "` is always " &
      (if holds(op, lo, c): "true" else: "false") & ": `" & e.xrCName(t) & "` " &
      (if not signed and c <= 0: "is never negative"
       else: "holds " & $lo & " to " & $top))

var xrProc: PSym   ## the proc whose body `xrWalk` is in

proc xrClassField(e: var Emitter; n: PNode): PSym =
  ## The field that `n` reads, where its type is one of the run's classes
  ## and the source does not declare it `OrNone[T]`: one that is never nil
  ## (but before it is first assigned); else nil.
  var f = xrBare(n)
  if f.kind == nkCheckedFieldExpr: f = f[0]
  if f.kind != nkDotExpr or f.len != 2 or f[1].kind != nkSym or
      f[1].sym.kind != skField:
    return nil
  let s = f[1].sym
  if e.ownClassOf(s.typ) == nil or e.orNoneField(s): return nil
  s

proc xrNilField(e: var Emitter; target, value: PNode) =
  ## `nil` stored in a field of a class type that is not `OrNone[T]`.
  if xrBare(value).kind != nkNilLit: return
  let f = e.xrClassField(target)
  if f == nil: return
  let c = e.ownClassOf(f.typ).name
  e.report(value, "`" & xrShown(target) & "` (a field of class `" & c &
    "`) can't be nil; declare it `OrNone[" & c & "]` if it may be")

proc xrNil(e: var Emitter; other: PNode; negate: bool) =
  ## `x == nil` of an `x` that is never nil: a C number, `bool` or enum, or
  ## a parameter of a Python builtin type (a field, or a variable, may hold
  ## None), unless it is declared `OrNone[T]`.
  let x = xrBare(other)
  let t = x.typ
  if t == nil: return
  var shown = ""
  let en = xrEnum(t)
  if en != nil and en.sym != nil:
    shown = xrArticle(en.sym.name.s) & " `" & en.sym.name.s & "`"
  elif xrNumber(t):
    shown = "a C `" & e.xrCName(t) & "`"
  elif xrPyName(t).len > 0 and x.kind == nkSym and x.sym.kind == skParam and
      x.sym.owner != nil and not e.orNoneParam(x.sym.owner, x.sym.name.s):
    shown = "a Python `" & xrPyName(t) & "`"
  elif (xrProc == nil or xrProc.id notin gcReached) and e.xrClassField(x) != nil:
    # (not where `=destroy` may find it cleared: see `ownCheckGc`)
    shown = "a field of class `" & e.ownClassOf(t).name & "`"
  if shown.len == 0: return
  e.report(x, "`" & xrShown(x) & "` (" & shown & ") is never nil, so this " &
    "test is always " & (if negate: "true" else: "false") & "; give it an " &
    "`OrNone[...]` type if it may be")

const xrOpChars = {'=', '<', '>', '.', '^', '@', '~', '%', '&', '*', '+', '-',
  '/', '|', '!', '?', ':', '\\', '$'}

proc xrCompare(e: var Emitter; n: PNode; name: string) =
  ## A comparison the source writes, as its operator reads there.
  if n.len != 3: return
  let t = e.xrText(n)
  let op =
    if t.len >= 2 and t[0 .. 1] in ["==", "!=", "<=", ">="]: t[0 .. 1]
    elif t.len >= 1 and t[0] in {'<', '>'} and (t.len == 1 or t[1] notin xrOpChars):
      t[0 .. 0]
    else: ""
  if op.len == 0: return
  var (a, b) = (n[1], n[2])
  # (Nim's `>` is `<` of its sides swapped, and `!=` is `not ==`)
  if name in ["<", "<="] and op in [">", ">="]: swap(a, b)
  if op in ["==", "!="]:
    if xrBare(b).kind == nkNilLit: e.xrNil(a, op == "!=")
    elif xrBare(a).kind == nkNilLit: e.xrNil(b, op == "!=")
    else: e.xrNeverEqual(n, op, a, b)
  e.xrRange(n, op, a, b)

proc xrOf(e: var Emitter; x, typ: PNode) =
  ## `c of Dog` where `c` is a `Cat`: two classes, neither the other's base,
  ## have no instance in common, since a class has one base.
  if typ.typ == nil: return
  let a = e.classOfType(xrBare(x).typ)
  let b = e.classOfType(typ.typ.skipTypes({tyTypeDesc}))
  if a == nil or b == nil: return
  if xrDerives(a, b) or xrDerives(b, a): return
  e.report(xrBare(x), "`" & xrShown(x) & "` is " & xrArticle(a.name) & " `" &
    a.name & "`, which is never " & xrArticle(b.name) & " `" & b.name &
    "`: neither class derives from the other")

proc xrBitwise(n: PNode): bool =
  ## Whether `and`/`or` of `n` is of integers, as in Nim.
  n.typ != nil and n.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias}).kind in
    {tyInt .. tyInt64, tyUInt .. tyUInt64}

proc xrCond(e: var Emitter; n: PNode) =
  ## As in Nim, a condition is a `bool`: a C pointer or a class instance is
  ## not one, and is tested against `nil`. (A Python value keeps Python's
  ## truthiness, which prelude.nim's `toBool` stands for.)
  let c = xrBare(n)
  let s = xrCallee(c)
  if s != nil and s.name.s == "not" and c.len == 2:
    e.xrCond(c[1])
    return
  if s != nil and s.name.s in ["and", "or"] and c.len == 3 and not xrBitwise(c):
    e.xrCond(c[1])
    e.xrCond(c[2])
    return
  if c.typ == nil or e.xrLine(c.info).len == 0: return
  let t = c.typ.skipTypes(abstractInst + {tyAlias})
  if t.kind in {tyPtr, tyPointer, tyCstring}:
    e.report(c, "a pointer is not a bool, as in Nim; test it with `== nil` " &
      "or `!= nil`")
    return
  let cls = e.classOfType(c.typ)
  if cls == nil: return
  var msg = "an instance of " & cls.name & " is not a bool, as in Nim; " &
    "test it with `== nil` or `!= nil`"
  for (hook, call) in [("__bool__", "`=bool`"), ("__len__", "`len`")]:
    if e.xrSpecial(cls, hook):
      msg.add " (Python's truth test would call its " & call &
        "; call that to mean it)"
      break
  e.report(c, msg)

var xrAnyValued: HashSet[int]
  ## The module's variables, by symbol id, whose value is Python's `a or b`
  ## (`and`), with no type declared: either side's, whatever prelude.nim types
  ## it as, and so of a type the source does not tell.

proc xrAnyValue(n: PNode): bool =
  ## Whether `n` is Python's `a or b` or `a and b`, of either side's value.
  let b = xrBare(n)
  let s = xrCallee(b)
  s != nil and s.name.s in ["and", "or"] and fromPrelude(s) and b.len == 3 and
    not xrBitwise(b) and isPy(b.typ)

proc xrIndex(e: var Emitter; container: PNode; indexes: openArray[PNode]) =
  ## `x[-1]` of a list, str or C array, which Python would count from the
  ## end and Nim does not; and `x[^0]`, which is past the end.
  let c = xrBare(container)
  if xrAnyValue(c) or c.kind == nkSym and c.sym.id in xrAnyValued: return
  let t = c.typ
  if t == nil: return
  let s = t.skipTypes(abstractInst + {tyAlias})
  let counted = xrPyName(t) in ["list", "tuple", "str", "bytes", "bytearray"] or
    s.kind in {tyArray, tySequence, tyOpenArray, tyVarargs, tyString}
  for idx in indexes:
    var ends = @[idx]
    let b = xrBare(idx)
    let sc = xrCallee(b)
    if sc != nil and sc.name.s == ".." and b.len == 3: ends = @[b[1], b[2]]
    for x in ends:
      let (lit, v) = e.xrIntLiteral(x)
      if counted and lit and v < 0:
        e.report(xrBare(x), "a negative index is out of bounds, as in Nim; " &
          "count from the end with `^`: `a[^1]` is the last item")
      # (`^k`: Nim's `BackwardsIndex(k)`)
      let y = xrBare(x)
      if y.kind in {nkConv, nkHiddenStdConv} and y.typ != nil and
          y.typ.sym != nil and y.typ.sym.name.s == "BackwardsIndex":
        let k = xrBare(y[^1])
        if k.kind in {nkIntLit .. nkInt64Lit} and k.intVal <= 0:
          let at = if e.xrText(y).startsWith("^"): y else: idx
          e.report(at, "`^" & $k.intVal & "` is out of bounds, as in Nim: " &
            "`^1` is the last item")

proc xrLeaves(n: PNode; label: PSym; inner: bool): bool =
  ## Whether a `break` in `n` leaves the block of `label` (an unlabeled one
  ## leaves the innermost block or loop: `inner` when one is inside it).
  case n.kind
  of nkBreakStmt:
    if n[0].kind == nkEmpty: not inner
    else: n[0].kind == nkSym and n[0].sym == label
  of nkWhileStmt, nkForStmt, nkBlockStmt, nkBlockExpr:
    for k in n: (if xrLeaves(k, label, true): return true)
    false
  of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkConverterDef,
      nkLambda, nkDo: false
  else:
    for i in 0 ..< n.safeLen: (if xrLeaves(n[i], label, inner): return true)
    false

proc xrBlock(e: var Emitter; n: PNode) =
  ## A block that is a value: one that a comprehension is (prelude.nim's), or
  ## the source's, which may not be left by `break`.
  let body = n[1]
  let last = if body.kind == nkStmtListExpr and body.len > 0: body[^1] else: body
  let made = xrCallee(last)
  if made != nil and made.name.s == "pyComprehension" and fromPrelude(made):
    # (at the `@~` the checker writes before it: the source's bracket)
    let at = n
    case xrPyName(last.typ)
    of "list":
      e.report(at, "`[for ...]` is not Nim: write the loop, " &
        "`var xs = PyList()` and then `for x in ys: xs.add f(x)`, " &
        "which becomes a list comprehension")
    of "dict", "set":
      e.report(at, "`{for ...}` is not Nim: write the loop, " &
        "`var d = PyDict()` and then `for x in ys: d[k] = v` (or " &
        "`var s = PySet()` and `s.incl e`), which becomes a comprehension")
    else:
      e.report(at, "`(for ...)` is not Nim: write the loop that fills a " &
        "list, `var xs = PyList()` and then `for x in ys: xs.add f(x)`; " &
        "given only to `tuple`, `sum`, `min`, `max`, `sorted` or " &
        "`sep.join` in the next statement, it becomes a generator " &
        "expression there")
    return
  if not e.xrText(n).startsWith("block"): return
  let label = if n[0].kind == nkSym: n[0].sym else: nil
  if xrLeaves(body, label, false):
    e.report(n, "a block that is a value can't be left by `break`")

proc xrWalk(e: var Emitter; n: PNode) =
  if n == nil: return
  case n.kind
  of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef, nkConverterDef,
      nkLambda, nkDo:
    # (a nested proc: its body, as its symbol has it typed)
    if n[namePos].kind == nkSym and n[namePos].sym.ast != nil and
        n[namePos].sym.ast.len > bodyPos:
      e.xrWalk(n[namePos].sym.ast[bodyPos])
    elif n.len > bodyPos: e.xrWalk(n[bodyPos])
    return
  of nkTemplateDef, nkMacroDef, nkTypeSection, nkConstSection: return
  of nkIfStmt, nkIfExpr:
    for br in n:
      if br.kind in {nkElifBranch, nkElifExpr}: e.xrCond(br[0])
  of nkWhileStmt: e.xrCond(n[0])
  of nkBlockExpr: e.xrBlock(n)
  of nkIdentDefs:
    if n.len >= 3 and n[^2].kind == nkEmpty and xrAnyValue(n[^1]):
      for v in n.sons[0 .. ^3]:
        if v.kind == nkSym: xrAnyValued.incl v.sym.id
  of nkBracketExpr:
    if n.len >= 2: e.xrIndex(n[0], n.sons[1 .. ^1])
  of nkAsgn, nkFastAsgn:
    if n.len == 2: e.xrNilField(n[0], n[1])
  of nkObjConstr:
    # (`C(f: nil)` of a field that is never None)
    for i in 1 ..< n.len:
      let f = n[i]
      if f.kind == nkExprColonExpr and f[0].kind == nkSym and
          xrBare(f[1]).kind == nkNilLit and e.ownClassOf(n.typ) != nil and
          e.ownClassOf(f[0].sym.typ) != nil and not e.orNoneField(f[0].sym):
        let c = e.ownClassOf(f[0].sym.typ).name
        e.report(f[1], "`" & f[0].sym.name.s & "` (a field of class `" & c &
          "`) can't be nil; declare it `OrNone[" & c & "]` if it may be")
  of nkCallKinds:
    let s = xrCallee(n)
    if s != nil:
      case s.name.s
      of "not":
        if n.len == 2: e.xrCond(n[1])
      of "==", "!=", "<", "<=", ">", ">=": e.xrCompare(n, s.name.s)
      of "=@=", "!@=":
        # (`x == nil` and `x is nil`, as the checker writes them)
        if n.len == 3:
          if xrBare(n[2]).kind == nkNilLit: e.xrNil(n[1], s.name.s == "!@=")
          elif xrBare(n[1]).kind == nkNilLit: e.xrNil(n[2], s.name.s == "!@=")
      of "isNil":
        if n.len == 2 and e.xrLine(n.info).len > 0: e.xrNil(n[1], false)
      of "pyIsInstance":
        if n.len == 3 and fromPrelude(s): e.xrOf(n[1], n[2])
      of "[]":
        if n.len >= 3: e.xrIndex(n[1], n.sons[2 .. ^1])
      of "[]=":
        if n.len >= 4: e.xrIndex(n[1], n.sons[2 .. ^2])
      else:
        if s.magic == mOf and n.len == 3: e.xrOf(n[1], n[2])
  else: discard
  for i in 0 ..< n.safeLen: e.xrWalk(n[i])

proc xrWhens(e: var Emitter; n: PNode) =
  ## A `when` condition that is no `bool`, which prelude.nim's converters would
  ## make one Nim evaluates as false (`when Limit + 1:`): a number's or
  ## string's literal, arithmetic, or one of the module's constants of
  ## another type. (What else it is, the source alone does not tell.)
  if n == nil: return
  if n.kind == nkWhenStmt:
    for br in n:
      if br.kind notin {nkElifBranch, nkElifExpr}: continue
      var c = br[0]
      while c.kind == nkPar and c.len == 1: c = c[0]
      var bad = false
      case c.kind
      of nkCharLit .. nkFloat128Lit, nkStrLit .. nkTripleStrLit: bad = true
      of nkInfix:
        bad = c[0].kind == nkIdent and c[0].ident.s in ["+", "-", "*", "/",
          "div", "mod", "shl", "shr", "&", "..", "..<"]
      of nkIdent:
        for s in e.symbols:
          if s.kind == skConst and s.typ != nil and
              cmpIgnoreStyle(s.name.s, c.ident.s) == 0:
            let t = s.typ.skipTypes(abstractRange + {tyGenericInst, tyAlias})
            bad = t.kind != tyBool
            break
      else: discard
      if bad: e.report(c, "a `when` condition must be a bool")
  for i in 0 ..< n.safeLen: e.xrWhens(n[i])

proc checkExprRules(e: var Emitter) =
  xrAnyValued.clear()
  for s in e.symbols:
    case s.kind
    of skProc, skFunc, skMethod, skIterator, skConverter:
      if s.ast != nil and s.ast.len > bodyPos and sfImportc notin s.flags and
          s.magic == mNone and not s.isGenericRoutine:
        xrProc = s
        e.xrWalk(s.ast[bodyPos])
    of skVar, skLet:
      xrProc = nil
      if s.ast != nil and s.ast.kind == nkIdentDefs: e.xrWalk(s.ast)
    else: discard
  for s in e.instances:   # (a generic proc's, typed)
    xrProc = s
    e.xrWalk(s.ast[bodyPos])
  xrProc = nil
  let text = e.sourceLines.getOrDefault(e.ownFile)
  if text.len > 0:
    e.xrWhens(parseString(text.join("\n"), newIdentCache(), e.conf, e.ownFile))
