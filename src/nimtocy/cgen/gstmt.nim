## Statements. (Included by gen.nim.)

proc stmt(g: Gen; s: Stmt)

proc usedNames(body: seq[Stmt]; extra: Expr = nil): HashSet[string] =
  ## Every name a function's code reads, nested code included.
  var acc: HashSet[string]
  proc walkE(e: Expr) =
    if e == nil: return
    if e.kind == ekName: acc.incl e.s
    walkE(e.a); walkE(e.b); walkE(e.c)
    for x in e.list: walkE(x)
    for x in e.list2: walkE(x)
    for gen in e.gens:
      walkE(gen.target); walkE(gen.iter)
      for c in gen.ifs: walkE(c)
    if e.args != nil:
      for p in e.args.posonly & e.args.args & e.args.kwonly: walkE(p.default)
  proc walkS(body: seq[Stmt]) =
    for s in body:
      for e in [s.target, s.value, s.test, s.iter, s.cause, s.annotation]: walkE(e)
      for e in s.targets & s.decorators & s.bases & s.kwvalues: walkE(e)
      walkS(s.body); walkS(s.orelse); walkS(s.finalbody)
      for h in s.handlers:
        walkE(h.typ)
        walkS(h.body)
      for it in s.items:
        walkE(it.ctx); walkE(it.vars)
  walkS(body)
  walkE(extra)
  acc

proc appended(body: seq[Stmt]; name: string): bool =
  ## Whether a function's `str` local `name` is built with `+=`, where its
  ## pieces can wait to be joined: no loop's test, nested function or
  ## other scope reads it, and only plain statements bind it.
  var appends = 0
  var ok = true
  proc reads(e: Expr): bool = name in usedNames(@[], e)
  proc walk(b: seq[Stmt]) =
    for s in b:
      case s.kind
      of skAugAssign:
        if s.op == "+" and s.target.kind == ekName and s.target.s == name:
          inc appends
      of skWhile:
        if reads(s.test): ok = false
      of skFor:
        if reads(s.target): ok = false
      of skWith:
        if s.items.anyIt(reads(it.vars)): ok = false
      of skTry:
        if s.handlers.anyIt(it.name == name or reads(it.typ)): ok = false
      of skGlobal, skNonlocal, skDelete:
        if name in s.names or s.targets.anyIt(reads(it)): ok = false
      of skFuncDef, skClassDef:
        if name in usedNames(@[s]): ok = false
        continue
      else: discard
      walk(s.body); walk(s.orelse); walk(s.finalbody)
      for h in s.handlers: walk(h.body)
  walk(body)
  ok and appends > 0

proc isAppend(s: Stmt; name: string): bool =
  ## `name += x`, where `x` does not read `name`.
  s.kind == skAugAssign and s.op == "+" and s.target.kind == ekName and
    s.target.s == name and name notin usedNames(@[], s.value)

proc joinBuilt(g: Gen; s: Stmt) =
  ## Joins what a built `str` has yet to, before a statement reads it.
  for name, parts in g.fn.builders:
    if isAppend(s, name): continue
    var used: HashSet[string]
    case s.kind
    of skIf, skWhile: used = usedNames(@[], s.test)
    of skFor: used = usedNames(@[], s.iter)
    of skWith:
      for it in s.items: used.incl usedNames(@[], it.ctx)
    of skTry: discard
    else: used = usedNames(@[s])
    if name in used:
      g.chk("__ntc_str_join(&" & g.fn.locals[name].c & ", &" & parts &
        ") < 0", s.line)

proc classDef(g: Gen; s: Stmt)

proc mkName(s: string; line: int): Expr = Expr(kind: ekName, s: s, line: line)

proc condNow(g: Gen; e: Expr): Val =
  ## A condition that no longer needs what the statement holds on to.
  result = g.cond(e)
  if g.fn.deferred.len > 0:
    if result.tmp.len == 0 or result.c != result.tmp:
      let t = g.cTmp(result.c, intT)
      g.release(result)
      result = Val(c: t.c, ty: boolTy, tmp: t.tmp)
    g.flush()

# ---------------------------------------------------------------------------
# leaving: return, break, continue, through what must run on the way

proc jumpReturn(g: Gen) =
  if g.fn.cleanups.len > 0:
    let c = g.fn.cleanups[^1]
    c.usesRet = true
    g.ln c.why & " = 2; goto " & c.label & ";"
  else: g.ln "goto __ntc_Lret;"

proc jumpLoop(g: Gen; isBreak: bool; s: Stmt) =
  if g.fn.loops.len == 0:
    err(s, (if isBreak: "`break`" else: "`continue`") & " outside a loop")
  let loop = g.fn.loops[^1]
  if g.fn.cleanups.len > loop.cleanups:
    let c = g.fn.cleanups[^1]
    if isBreak: c.usesBrk = true else: c.usesCont = true
    g.ln c.why & " = " & (if isBreak: "3" else: "4") & "; goto " & c.label & ";"
  else: g.ln "goto " & (if isBreak: loop.brk else: loop.cont) & ";"

proc cleanupRegion(g: Gen; body: proc ();
                   cleanup: proc (why, exc: string); saveExc: bool) =
  ## `body`, then `cleanup` however it was left: at its end, by an error,
  ## or by `return`, `break` or `continue`, which go on after it.
  inc g.counter
  let n = $g.counter
  let c = Cleanup(label: "__ntc_Lfin" & n, loops: g.fn.loops.len)
  c.why = g.slot("int __ntc_why" & n, "__ntc_why" & n, "0")
  var exc = ""
  if saveExc:
    exc = g.slot("PyObject *__ntc_exc" & n, "__ntc_exc" & n, "NULL")
    g.fn.objTmps.add exc
  let errL = "__ntc_Lferr" & n
  let outer = g.fn.errLabel
  g.ln c.why & " = 0;"
  g.fn.errLabel = errL
  g.fn.cleanups.add c
  g.fn.touched.add initHashSet[string]()
  body()
  let touched = g.fn.touched.pop()
  discard g.fn.cleanups.pop()
  g.fn.errLabel = outer
  g.ln "goto " & c.label & ";"
  g.ln errL & ":;"
  g.ln c.why & " = 1;"
  if saveExc:
    for t in touched: g.ln "__NTC_CLEAR(" & t & ");"
    g.ln exc & " = PyErr_GetRaisedException();"
  g.ln c.label & ":;"
  cleanup(c.why, exc)
  g.flush()
  if saveExc:
    g.ln "if (" & c.why & " == 1) { PyErr_SetRaisedException(" & exc & "); " &
      exc & " = NULL; goto " & outer & "; }"
  else:
    g.ln "if (" & c.why & " == 1) goto " & outer & ";"
  if c.usesRet:
    g.open "if (" & c.why & " == 2) {"
    g.jumpReturn()
    g.close()
  if c.usesBrk or c.usesCont:
    # (the loop is the one around the region)
    let loop = g.fn.loops[^1]
    for (used, code, isBreak) in [(c.usesBrk, "3", true), (c.usesCont, "4", false)]:
      if not used: continue
      g.open "if (" & c.why & " == " & code & ") {"
      if g.fn.cleanups.len > loop.cleanups:
        let o = g.fn.cleanups[^1]
        if isBreak: o.usesBrk = true else: o.usesCont = true
        g.ln o.why & " = " & code & "; goto " & o.label & ";"
      else: g.ln "goto " & (if isBreak: loop.brk else: loop.cont) & ";"
      g.close()

# ---------------------------------------------------------------------------
# assignment

proc storeObj(g: Gen; dst: string; v: Val) =
  ## `dst`, which owns its reference, takes the object over.
  if v.owned:
    g.ln "__NTC_SET(" & dst & ", " & v.c & "); " & v.tmp & " = NULL;"
    g.freeTmp(v.tmp, objTy)
  else:
    g.ln "{ PyObject *__ntc_n = Py_NewRef(" & v.c & "); __NTC_SET(" & dst &
      ", __ntc_n); }"
    g.release(v)

proc storeC(g: Gen; dst: string; ty: Ty; v: Val) =
  if ty.kind == tArray:
    g.ln "memcpy(" & dst & ", " & v.c & ", sizeof(" & dst & "));"
  elif ty.kind == tMemView:
    g.ln "__ntc_mv_assign(&" & dst & ", &" & v.c & ");"
  else: g.ln dst & " = " & v.c & ";"
  g.release(v)

proc store(g: Gen; dst: string; ty: Ty; v: Val; line: int) =
  let cv = g.coerce(v, ty, line)
  if ty.isObj: g.storeObj(dst, cv) else: g.storeC(dst, ty, cv)

proc assignTo(g: Gen; target: Expr; v: Val; line: int) =
  ## `target = v`; gives back what `v` held.
  case target.kind
  of ekName:
    let l = g.findLocal(target.s)
    if l != nil:
      g.store(l.c, l.ty, v, line)
      return
    let ent = g.m.ents.getOrDefault(target.s)
    if ent != nil and g.fn.kind != scClass:
      if ent.kind != enVar: err(target, "`" & target.s & "` cannot be assigned")
      g.store(g.cref(ent), ent.ty, v, line)
      return
    let o = g.toObj(v, line)
    if g.fn.kind == scClass:
      g.chk("PyObject_SetItem(" & g.fn.ns & ", " & g.name(target.s) & ", " &
        o.c & ") < 0", line)
    else:
      g.chk("PyDict_SetItem(__ntc_d, " & g.name(target.s) & ", " & o.c &
        ") < 0", line)
    g.release(o)
  of ekAttr:
    let ent = g.entity(target)
    if ent != nil:
      if ent.kind != enVar: err(target, "`" & target.s & "` cannot be assigned")
      g.store(g.cref(ent), ent.ty, v, line)
      return
    let obj = g.expr(target.a)
    case obj.ty.kind
    of tObj:
      if obj.ty.cls != nil:
        let (owner, f) = obj.ty.cls.findField(target.s)
        if f != nil:
          g.store(data(owner, obj.c) & "->" & f.c, f.ty, v, line)
          g.release(obj)
          return
      let o = g.toObj(v, line)
      g.chk("PyObject_SetAttr(" & obj.c & ", " & g.name(target.s) & ", " & o.c &
        ") < 0", line)
      g.release(o)
      g.release(obj)
    of tStruct, tPtr:
      let st = if obj.ty.kind == tPtr: obj.ty.base else: obj.ty
      if st.kind != tStruct or target.s notin st.st.fields:
        err(target, "a `" & $obj.ty & "` has no field `" & target.s & "`")
      let f = st.st.fields[target.s]
      g.store(obj.c & (if obj.ty.kind == tPtr: "->" else: ".") & f.c, f.ty, v,
        line)
      g.release(obj)
    else: err(target, "an attribute of a `" & $obj.ty & "` is assigned")
  of ekSubscript:
    let obj = g.expr(target.a)
    case obj.ty.kind
    of tPtr, tArray:
      let i = g.coerce(g.expr(target.b), ssizeTy, line)
      g.store(obj.c & "[" & i.c & "]", obj.ty.base, v, line)
      g.release(i)
      g.release(obj)
    of tMemView:
      if target.b.kind == ekSlice or
          (target.b.kind == ekConst and target.b.s == "..."):
        # `view[a:b] = other`: copies its items into that part
        var dst = obj.c
        if target.b.kind == ekSlice and (target.b.a != nil or target.b.b != nil):
          let lo = if target.b.a == nil: Val(c: "0", ty: ssizeTy)
                   else: g.coerce(g.expr(target.b.a), ssizeTy, line)
          let hi = if target.b.b == nil: Val(c: "PY_SSIZE_T_MAX", ty: ssizeTy)
                   else: g.coerce(g.expr(target.b.b), ssizeTy, line)
          dst = g.newTmp(obj.ty)
          g.ln "__ntc_mv_slice(&" & obj.c & ", " & lo.c & ", " & hi.c & ", &" & dst & ");"
          g.release(hi)
          g.release(lo)
        let src = g.coerce(v, obj.ty, line)
        g.chk("__ntc_mv_copy(&" & dst & ", &" & src.c & ") < 0", line)
        g.release(src)
        g.release(obj)
        return
      let item = g.subscript(target)
      g.store(item.c, obj.ty.base, v, line)
      g.release(item)
    of tObj:
      let o = g.toObj(v, line)
      if target.b.kind == ekSlice:
        let sl = g.expr(target.b)
        g.chk("PyObject_SetItem(" & obj.c & ", " & sl.c & ", " & o.c & ") < 0",
          line)
        g.release(sl)
      else:
        let k = g.expr(target.b)
        if k.ty.kind in {tInt, tEnum} and k.litKind != 'I':
          g.chk("__ntc_setitem_n(" & obj.c & ", (Py_ssize_t)" & k.c & ", " &
            o.c & ") < 0", line)
          g.release(k)
        else:
          let ko = g.toObj(k, line)
          g.chk("PyObject_SetItem(" & obj.c & ", " & ko.c & ", " & o.c &
            ") < 0", line)
          g.release(ko)
      g.release(o)
      g.release(obj)
    else: err(target, "an item of a `" & $obj.ty & "` is assigned")
  of ekTuple, ekList:
    let o = g.toObj(v, line)
    let n = target.list.len
    var star = -1
    for i, t in target.list:
      if t.kind == ekStarred: star = i
    var tmps: seq[string]
    for _ in 0 ..< n: tmps.add g.newTmp(objTy)
    var lines = "{ PyObject *__ntc_u[" & $max(n, 1) & "]; "
    if star >= 0:
      lines.add "if (__ntc_unlikely(__ntc_unpack_star(" & o.c & ", " & $star &
        ", " & $(n - star - 1) & ", __ntc_u) < 0)) " & g.fail(line)
    else:
      lines.add "if (__ntc_unlikely(__ntc_unpack(" & o.c & ", " & $n &
        ", __ntc_u) < 0)) " & g.fail(line)
    for i, t in tmps: lines.add " " & t & " = __ntc_u[" & $i & "];"
    g.ln lines & " }"
    g.release(o)
    for i, t in target.list:
      let item = Val(c: tmps[i], ty: objTy, tmp: tmps[i], owned: true)
      g.assignTo((if t.kind == ekStarred: t.a else: t), item, line)
  of ekStarred: err(target, "a starred target outside a list")
  else: err(target, "this cannot be assigned")

proc declareCall(e: Expr): bool =
  e != nil and e.kind == ekCall and e.a.isCython("declare")

proc fillArray(g: Gen; dst: string; ty: Ty; e: Expr; line: int) =
  ## `xs = [a, b, c]` for a C array: each item to its place.
  for i, item in e.list:
    let at = dst & "[" & $i & "]"
    if ty.base.kind == tArray and item.kind in {ekList, ekTuple}:
      g.fillArray(at, ty.base, item, line)
    else:
      g.store(at, ty.base, g.expr(item, ty.base), line)
      g.flush()

proc assign(g: Gen; s: Stmt) =
  var value = s.value
  var want: Ty
  if value.declareCall:
    if value.list.len < 2: return
    want = g.annTy(value.list[0])
    value = value.list[1]
  let targets = if s.kind == skAssign: s.targets else: @[s.target]
  if targets.len == 1:
    let t = targets[0]
    if want == nil and t.kind == ekName:
      let l = g.findLocal(t.s)
      if l != nil: want = l.ty
      elif g.fn.kind != scClass and t.s in g.m.ents and
          g.m.ents[t.s].kind == enVar:
        want = g.m.ents[t.s].ty
    if want != nil and want.kind == tArray and value.kind in {ekList, ekTuple} and
        value.list.allIt(it.kind != ekStarred):
      let dst = g.expr(t)
      g.fillArray(dst.c, want, value, s.line)
      g.release(dst)
      return
    if t.kind in {ekTuple, ekList} and value.kind == ekTuple and
        value.list.len == t.list.len and
        (value.list & t.list).allIt(it.kind != ekStarred):
      # `a, b = x, y`: each its own, with no tuple made. (Every value is
      # taken before any is given: `a, b = b, a`.)
      var vals: seq[Val]
      for i, x in value.list:
        var w: Ty = nil
        if t.list[i].kind == ekName:
          let l = g.findLocal(t.list[i].s)
          if l != nil: w = l.ty
        var v = g.expr(x, w)
        if v.ty.isObj: v = g.own(v)
        elif v.tmp.len == 0 and v.litKind == '\0': v = g.cTmp(v.c, v.ty)
        vals.add v
      for i, x in t.list: g.assignTo(x, Val(c: vals[i].c, ty: vals[i].ty), s.line)
      for i in countdown(vals.high, 0): g.release(vals[i])
      return
    g.assignTo(t, g.expr(value, want), s.line)
    return
  var v = g.expr(value, want)
  if v.ty.isObj: v = g.own(v)
  for t in targets: g.assignTo(t, Val(c: v.c, ty: v.ty), s.line)
  g.release(v)

proc augAssign(g: Gen; s: Stmt) =
  let t = s.target
  if t.kind == ekName and t.s in g.fn.builders and isAppend(s, t.s):
    g.release(g.expr(t))   # (unbound: an error)
    let v = g.toObj(g.expr(s.value), s.line)
    g.chk("__ntc_str_add(&" & g.fn.locals[t.s].c & ", &" & g.fn.builders[t.s] &
      ", " & v.c & ") < 0", s.line)
    g.release(v)
    return
  var held: seq[Val]
  var keys: seq[pointer]
  proc pin(e: Expr) =
    var v = g.expr(e)
    if v.ty.isObj: v = g.own(v)
    elif v.tmp.len == 0 and e.kind notin {ekName, ekInt}:
      v = g.cTmp(v.c, v.ty)
    held.add v
    g.pinned[cast[pointer](e)] = Val(c: v.c, ty: v.ty, lit: v.lit,
      litKind: v.litKind)
    keys.add cast[pointer](e)
  if t.kind == ekAttr and g.entity(t) == nil: pin(t.a)
  elif t.kind == ekSubscript:
    pin(t.a)
    if t.b.kind != ekSlice: pin(t.b)
  let cur = g.expr(t)
  let v = g.expr(s.value)
  # A C double and an object that is a float: C's arithmetic, as Python's
  # float's is, with no float made for the double
  let fast = t.kind == ekName and g.findLocal(t.s) != nil and
    cur.ty.kind == tFloat and s.op in ["+", "-", "*"] and v.ty.isObj and
    v.ty.cls == nil and v.ty.builtin in ["", "float"]
  if fast:
    g.ln "if (PyFloat_CheckExact(" & v.c & ")) {"
    g.ln "  " & cur.c & " = " & cur.c & " " & s.op & " PyFloat_AsDouble(" &
      v.c & ");"
    if v.owned and v.tmp.len > 0:
      g.ln "  Py_DECREF(" & v.tmp & "); " & v.tmp & " = NULL;"
    g.ln "} else {"
  let r = g.binop(s.op, cur, v, s.line, inplace = true)
  g.assignTo(t, r, s.line)
  if fast: g.ln "}"
  for k in keys: g.pinned.del k
  for i in countdown(held.high, 0): g.release(held[i])

# ---------------------------------------------------------------------------
# loops

proc cIntVar(g: Gen; target: Expr): (string, Ty) =
  ## A loop variable that C can count with.
  if target.kind != ekName: return ("", nil)
  let l = g.findLocal(target.s)
  if l != nil:
    return if l.ty.kind == tInt: (l.c, l.ty) else: ("", nil)
  let ent = g.m.ents.getOrDefault(target.s)
  if ent != nil and ent.kind == enVar and ent.ty.kind == tInt and
      g.fn.kind != scClass:
    return (g.cref(ent), ent.ty)
  ("", nil)

# Which locals are surely bound, so that reading one needs no check: what
# a statement assigns is, until `del` (or an `except ... as`) unbinds it.
proc bindNames(g: Gen; e: Expr) =
  if g.fn.unsure > 0 or e == nil: return
  var names: seq[string]
  targetNames(e, names)
  for n in names: g.fn.bound.incl n

proc unbinds(body: seq[Stmt]; acc: var HashSet[string]) =
  ## The names that `body` may unbind: its `del`s and `except ... as`.
  for s in body:
    case s.kind
    of skDelete:
      for t in s.targets:
        var names: seq[string]
        targetNames(t, names)
        for n in names: acc.incl n
    of skFuncDef, skClassDef: discard
    else:
      if s.kind == skTry:
        for h in s.handlers:
          if h.name.len > 0: acc.incl h.name
          unbinds(h.body, acc)
      unbinds(s.body, acc)
      unbinds(s.orelse, acc)
      unbinds(s.finalbody, acc)

proc ends(body: seq[Stmt]): bool =
  ## `body` never falls through to what follows it.
  body.len > 0 and body[^1].kind in {skReturn, skRaise, skBreak, skContinue}

proc withoutUnbound(g: Gen; s: Stmt): HashSet[string] =
  var gone: HashSet[string]
  unbinds(@[s], gone)
  g.fn.bound - gone

proc forLoop(g: Gen; target, iter: Expr; line: int; body: proc ();
             orelse: seq[Stmt] = @[]) =
  inc g.counter
  let brk = "__ntc_Lbrk" & $g.counter
  let cont = "__ntc_Lcont" & $g.counter
  let (cvar, cty) = g.cIntVar(target)
  if cvar.len > 0 and iter.kind == ekCall and g.isBuiltinName(iter.a, "range") and
      iter.names.len == 0 and iter.list.len in 1 .. 3 and
      iter.list.allIt(it.kind != ekStarred):
    let args = iter.list
    let counter = g.newTmp(cty)
    let stop = g.newTmp(cty)
    if args.len == 1: g.ln counter & " = 0;"
    else:
      let a = g.coerce(g.expr(args[0], cty), cty, line)
      g.ln counter & " = " & a.c & ";"
      g.release(a)
    let b = g.coerce(g.expr(args[min(1, args.high)], cty), cty, line)
    g.ln stop & " = " & b.c & ";"
    g.release(b)
    var step = "1"
    var test = counter & " < " & stop
    var stepTmp = ""
    if args.len == 3:
      let sv = g.coerce(g.expr(args[2], cty), cty, line)
      if sv.litKind == 'i':
        step = sv.c
        if sv.lit.startsWith("-"): test = counter & " > " & stop
      else:
        stepTmp = g.newTmp(cty)
        g.ln stepTmp & " = " & sv.c & ";"
        step = stepTmp
        test = "(" & step & " > 0 ? " & counter & " < " & stop & " : " &
          counter & " > " & stop & ")"
      g.release(sv)
    g.flush()
    g.open "for (; " & test & "; " & counter & " += " & step & ") {"
    g.ln cvar & " = " & counter & ";"
    g.fn.loops.add Loop(brk: brk, cont: cont, cleanups: g.fn.cleanups.len)
    body()
    discard g.fn.loops.pop()
    g.ln cont & ":;"
    g.close()
    g.freeTmp(counter, cty)
    g.freeTmp(stop, cty)
    if stepTmp.len > 0: g.freeTmp(stepTmp, cty)
    if orelse.len > 0: g.stmts(orelse)
    g.ln brk & ":;"
    return
  # a dict's items, walked with PyDict_Next as Cython walks them: a tuple
  # for each pair is not made (its keys or values alone are walked faster
  # by its iterator)
  if iter.kind == ekCall and iter.list.len == 0 and iter.names.len == 0 and
      iter.a.kind == ekAttr and iter.a.s == "items" and
      g.typeOf(iter.a.a).builtin == "dict" and target.kind in {ekTuple, ekList} and
      target.list.len == 2 and target.list.allIt(it.kind != ekStarred):
    let d = g.toObj(g.expr(iter.a.a), line)
    let n = g.newTmp(ssizeTy)
    let pos = g.newTmp(ssizeTy)
    let src = g.objTmp("__ntc_items_iter(" & d.c & ", " & g.name("items") &
      ", &" & n & ")", line)
    g.release(d)
    g.ln pos & " = 0;"
    g.flush()
    let k = g.newTmp(objTy)
    let v = g.newTmp(objTy)
    let r = g.newTmp(intT)
    g.freeTmp(r, intT)
    g.open "for (;;) {"
    g.ln r & " = __ntc_items_next(" & src.c & ", " & n & ", &" & pos & ", &" & k &
      ", &" & v & ");"
    g.chk(r & " < 0", line)
    g.ln "if (!" & r & ") break;"
    g.assignTo(target.list[0], Val(c: k, ty: objTy, tmp: k, owned: true), line)
    g.assignTo(target.list[1], Val(c: v, ty: objTy, tmp: v, owned: true), line)
    g.flush()
    g.fn.loops.add Loop(brk: brk, cont: cont, cleanups: g.fn.cleanups.len)
    body()
    discard g.fn.loops.pop()
    g.ln cont & ":;"
    g.close()
    if orelse.len > 0: g.stmts(orelse)
    g.ln brk & ":;"
    g.freeTmp(n, ssizeTy)
    g.freeTmp(pos, ssizeTy)
    g.release(src)
    return
  let iv = g.expr(iter)
  let tl = if target.kind == ekName: g.findLocal(target.s) else: nil
  if tl != nil and tl.ty.isUcs4 and iv.ty.kind == tObj and iv.ty.builtin == "str":
    # a str's characters, as Cython reads them, with no object for each
    let src = g.own(iv)
    let n = g.newTmp(ssizeTy)
    let k = g.newTmp(ssizeTy)
    g.ln n & " = PyUnicode_GetLength(" & src.c & ");"
    g.chk(n & " < 0", line)
    g.flush()
    g.open "for (" & k & " = 0; " & k & " < " & n & "; " & k & "++) {"
    g.assignTo(target, Val(c: "PyUnicode_ReadChar(" & src.c & ", " & k & ")",
      ty: ucs4Ty), line)
    g.flush()
    g.fn.loops.add Loop(brk: brk, cont: cont, cleanups: g.fn.cleanups.len)
    body()
    discard g.fn.loops.pop()
    g.ln cont & ":;"
    g.close()
    if orelse.len > 0: g.stmts(orelse)
    g.ln brk & ":;"
    g.freeTmp(n, ssizeTy)
    g.freeTmp(k, ssizeTy)
    g.release(src)
    return
  let src = g.toObj(iv, line)
  let it = g.objTmp("PyObject_GetIter(" & src.c & ")", line)
  g.release(src)
  g.flush()
  let item = g.newTmp(objTy)
  let r = g.newTmp(intT)
  g.freeTmp(r, intT)
  g.open "for (;;) {"
  g.ln r & " = PyIter_NextItem(" & it.c & ", &" & item & ");"
  g.chk(r & " < 0", line)
  g.ln "if (!" & r & ") break;"
  g.assignTo(target, Val(c: item, ty: objTy, tmp: item, owned: true), line)
  g.flush()
  g.fn.loops.add Loop(brk: brk, cont: cont, cleanups: g.fn.cleanups.len)
  body()
  discard g.fn.loops.pop()
  g.ln cont & ":;"
  g.close()
  if orelse.len > 0: g.stmts(orelse)
  g.ln brk & ":;"
  g.release(it)

proc forStmt(g: Gen; s: Stmt) =
  let before = g.withoutUnbound(s)
  let body = proc () =
    g.fn.bound = before
    g.bindNames(s.target)
    g.stmts(s.body)
    g.fn.bound = before
  g.fn.bound = before
  g.forLoop(s.target, s.iter, s.line, body, s.orelse)
  g.fn.bound = before

proc whileStmt(g: Gen; s: Stmt) =
  let before = g.withoutUnbound(s)
  g.fn.bound = before
  inc g.counter
  let brk = "__ntc_Lbrk" & $g.counter
  let cont = "__ntc_Lcont" & $g.counter
  g.open "for (;;) {"
  if not (s.test.kind == ekConst and s.test.s == "True"):
    let c = g.condNow(s.test)
    g.ln "if (!" & c.c & ") break;"
    g.release(c)
  g.fn.loops.add Loop(brk: brk, cont: cont, cleanups: g.fn.cleanups.len)
  g.stmts(s.body)
  g.fn.bound = before
  discard g.fn.loops.pop()
  g.ln cont & ":;"
  g.close()
  if s.orelse.len > 0: g.stmts(s.orelse)
  g.fn.bound = before
  g.ln brk & ":;"

# ---------------------------------------------------------------------------
# exceptions

proc tryExcept(g: Gen; s: Stmt) =
  if s.handlers.len == 0:
    g.stmts(s.body)
    return
  inc g.counter
  let n = $g.counter
  let excL = "__ntc_Lexc" & n
  let endL = "__ntc_Lend" & n
  let exc = g.slot("PyObject *__ntc_exc" & n, "__ntc_exc" & n, "NULL")
  g.fn.objTmps.add exc
  let outer = g.fn.errLabel
  g.fn.errLabel = excL
  g.fn.touched.add initHashSet[string]()
  g.stmts(s.body)
  let touched = g.fn.touched.pop()
  g.fn.errLabel = outer
  if s.orelse.len > 0: g.stmts(s.orelse)
  g.ln "goto " & endL & ";"
  g.ln excL & ":;"
  for t in touched: g.ln "__NTC_CLEAR(" & t & ");"
  g.ln exc & " = PyErr_GetRaisedException();"
  for hi in 0 ..< s.handlers.len:
    let h = s.handlers[hi]
    if h.typ != nil:
      let m = g.toObj(g.expr(h.typ), h.line)
      let tb = g.cTmp("PyErr_GivenExceptionMatches(" & exc & ", " & m.c & ")",
        intT)
      g.release(m)
      g.open "if (" & tb.c & ") {"
      g.release(tb)
    else: g.open "{"
    inc g.counter
    let old = g.slot("PyObject *__ntc_old" & $g.counter,
      "__ntc_old" & $g.counter, "NULL")
    g.fn.objTmps.add old
    g.ln old & " = PyErr_GetHandledException(); PyErr_SetHandledException(" &
      exc & ");"
    inc g.fn.handling
    let hbody = proc () =
      if h.name.len > 0:
        g.assignTo(mkName(h.name, h.line), Val(c: exc, ty: objTy), h.line)
      g.stmts(h.body)
    let hfin = proc (why, saved: string) =
      g.ln "PyErr_SetHandledException(" & old & "); __NTC_CLEAR(" & old &
        "); __NTC_CLEAR(" & exc & ");"
      if h.name.len > 0:
        let l = g.findLocal(h.name)
        if l != nil and l.ty.isObj:
          g.ln "__NTC_CLEAR(" & l.c & ");"
          l.nullable = true
    g.cleanupRegion(hbody, hfin, true)
    dec g.fn.handling
    g.ln "goto " & endL & ";"
    g.close()
  g.ln "PyErr_SetRaisedException(" & exc & "); " & exc & " = NULL; goto " &
    outer & ";"
  g.ln endL & ":;"

proc tryStmt(g: Gen; s: Stmt) =
  if s.finalbody.len > 0:
    let tbody = proc () = g.tryExcept(s)
    let tfin = proc (why, exc: string) = g.stmts(s.finalbody)
    g.cleanupRegion(tbody, tfin, true)
  else: g.tryExcept(s)

proc raiseStmt(g: Gen; s: Stmt) =
  if s.value == nil:
    g.ln "__ntc_reraise();"
  else:
    let ex = g.toObj(g.expr(s.value), s.line)
    var cause = Val(c: "NULL", ty: objTy)
    if s.cause != nil: cause = g.toObj(g.expr(s.cause), s.line)
    g.ln "__ntc_raise(" & ex.c & ", " & cause.c & ");"
    g.release(cause)
    g.release(ex)
  g.flush()
  g.ln g.fail(s.line)

proc withStmt(g: Gen; s: Stmt; i = 0) =
  if i == s.items.len:
    g.stmts(s.body)
    return
  let item = s.items[i]
  let ctx = item.ctx
  let inner = proc () = g.withStmt(s, i + 1)
  inc g.counter
  let n = $g.counter
  if ctx.isCython("nogil"):
    let ts = g.slot("PyThreadState *__ntc_ts" & n, "__ntc_ts" & n, "NULL")
    g.ln ts & " = PyEval_SaveThread();"
    inc g.fn.nogil
    let fin = proc (why, exc: string) =
      g.ln "PyEval_RestoreThread(" & ts & ");"
    g.cleanupRegion(inner, fin, false)
    dec g.fn.nogil
  elif ctx.isCython("gil"):
    let st = g.slot("PyGILState_STATE __ntc_gs" & n, "__ntc_gs" & n)
    g.ln st & " = PyGILState_Ensure();"
    let depth = g.fn.nogil
    let nogilFn = g.fn.nogilFn
    g.fn.nogil = 0
    g.fn.nogilFn = false
    let fin = proc (why, exc: string) =
      g.ln "PyGILState_Release(" & st & ");"
    g.cleanupRegion(inner, fin, false)
    g.fn.nogil = depth
    g.fn.nogilFn = nogilFn
  elif ctx.kind == ekCall and ctx.a.isCython("critical_section"):
    let cs = g.slot("PyCriticalSection __ntc_cs" & n, "__ntc_cs" & n)
    let o = g.own(g.toObj(g.expr(ctx.list[0]), s.line))
    g.ln "PyCriticalSection_Begin(&" & cs & ", " & o.c & ");"
    let fin = proc (why, exc: string) =
      g.ln "PyCriticalSection_End(&" & cs & "); __NTC_CLEAR(" & o.c & ");"
    g.cleanupRegion(inner, fin, true)
    g.freeTmp(o.tmp, objTy)
  else:
    let mgr = g.own(g.toObj(g.expr(ctx), s.line))
    let exit = g.objTmp("PyObject_GetAttr(" & mgr.c & ", " & g.name("__exit__") &
      ")", s.line)
    let entered = g.objTmp("PyObject_VectorcallMethod(" & g.name("__enter__") &
      ", &" & mgr.c & ", 1, NULL)", s.line)
    g.release(mgr)
    let body = proc () =
      if item.vars != nil: g.assignTo(item.vars, entered, s.line)
      else: g.release(entered)
      g.flush()
      inner()
    let fin = proc (why, exc: string) =
        g.open "if (" & why & " == 1) {"
        let r = g.objTmp("__ntc_exit_exc(" & exit.c & ", " & exc & ")", s.line)
        let tb = g.cTmp("__ntc_truth(" & r.c & ")", intT)
        g.release(r)
        g.chk(tb.c & " < 0", s.line)
        g.ln "if (" & tb.c & ") { __NTC_CLEAR(" & exc & "); " & why & " = 0; }"
        g.release(tb)
        g.close()
        g.open "else {"
        let r2 = g.objTmp("__ntc_exit_none(" & exit.c & ")", s.line)
        g.release(r2)
        g.close()
        g.ln "__NTC_CLEAR(" & exit.c & ");"
    g.cleanupRegion(body, fin, true)
    g.freeTmp(exit.tmp, objTy)

# ---------------------------------------------------------------------------

proc importStmt(g: Gen; s: Stmt) =
  if s.kind == skImport:
    for a in s.aliases:
      if a.name == "cython": continue
      let nm = g.konst('s', a.name)
      if a.asname.len > 0:
        let m = g.objTmp("__ntc_import_as(" & nm & ", 0)", s.line)
        g.assignTo(mkName(a.asname, s.line), m, s.line)
      else:
        let m = g.objTmp("__ntc_import(" & nm & ", NULL, 0)", s.line)
        g.assignTo(mkName(a.name.split('.')[0], s.line), m, s.line)
    return
  if s.module == "cython" or s.module.startsWith("cython.") or
      s.module == "__future__":
    return
  let fromlist = g.kwTuple(s.aliases.mapIt(it.name))
  let m = g.objTmp("__ntc_import(" & g.konst('s', s.module) & ", " & fromlist &
    ", " & $s.level & ")", s.line)
  for a in s.aliases:
    if a.name == "*": err(s, "`from m import *`")
    let v = g.objTmp("__ntc_import_from(" & m.c & ", " & g.name(a.name) & ")",
      s.line)
    g.assignTo(mkName((if a.asname.len > 0: a.asname else: a.name), s.line), v,
      s.line)
  g.release(m)

proc returnStmt(g: Gen; s: Stmt) =
  if g.fn.kind != scFunc: err(s, "`return` outside a function")
  if g.fn.isGen:
    if s.value != nil and not (s.value.kind == ekConst and s.value.s == "None"):
      let v = g.toObj(g.expr(s.value), s.line)
      g.ln "__NTC_SET(__ntc_F->__ntc_ret, Py_NewRef(" & v.c & "));"
      g.release(v)
    g.flush()
    g.jumpReturn()
    return
  if s.value != nil:
    if g.fn.ret.kind == tVoid:
      let v = g.expr(s.value)
      if not (v.litKind == 'N' or v.ty.kind == tVoid):
        err(s, "a value is returned from a proc that has none")
      g.release(v)
    else:
      let v = g.coerce(g.expr(s.value, g.fn.ret), g.fn.ret, s.line)
      let l = if s.value.kind == ekName: g.findLocal(s.value.s) else: nil
      if g.fn.ret.isObj and l != nil and v.c == l.c and not v.owned and
          not l.isParam and l.c.startsWith("v_") and g.fn.cleanups.len == 0 and
          (not l.nullable or s.value.s in g.fn.bound):
        # `return x` of a local that is done with: its reference is the
        # result's (nothing runs after it that could read it)
        g.ln "__NTC_SET(__ntc_r, " & l.c & "); " & l.c & " = NULL;"
      elif g.fn.ret.isObj: g.storeObj("__ntc_r", v)
      else:
        g.ln "__ntc_r = " & v.c & ";"
        g.release(v)
  elif g.fn.ret.isObj:
    g.ln "__NTC_SET(__ntc_r, Py_NewRef(Py_None));"
  g.flush()
  g.jumpReturn()

proc delStmt(g: Gen; s: Stmt) =
  for t in s.targets:
    case t.kind
    of ekName:
      let l = g.findLocal(t.s)
      if l != nil:
        if not l.ty.isObj: err(t, "`del` of a C variable")
        g.ln "__NTC_CLEAR(" & l.c & ");"
        l.nullable = true
      elif g.fn.kind == scClass:
        g.chk("PyObject_DelItem(" & g.fn.ns & ", " & g.name(t.s) & ") < 0", s.line)
      else:
        g.chk("PyDict_DelItem(__ntc_d, " & g.name(t.s) & ") < 0", s.line)
    of ekAttr:
      let o = g.toObj(g.expr(t.a), s.line)
      g.chk("PyObject_DelAttr(" & o.c & ", " & g.name(t.s) & ") < 0", s.line)
      g.release(o)
    of ekSubscript:
      let o = g.toObj(g.expr(t.a), s.line)
      let k = g.toObj(g.expr(t.b), s.line)
      g.chk("PyObject_DelItem(" & o.c & ", " & k.c & ") < 0", s.line)
      g.release(k)
      g.release(o)
    else: err(t, "this cannot be deleted")

proc stmt(g: Gen; s: Stmt) =
  if g.fn.builders.len > 0: g.joinBuilt(s)
  case s.kind
  of skExpr:
    if s.value.kind in {ekStr, ekConst}: return
    let v = g.expr(s.value)
    g.release(v)
  of skAssign:
    if s.value.kind == ekCall and (s.value.a.isCython("struct") or
        s.value.a.isCython("typedef") or s.value.a.isCython("union")):
      return
    g.assign(s)
    for t in s.targets: g.bindNames(t)
  of skAnnAssign:
    if g.fn.kind == scClass:
      # a plain class: Python's annotations
      let ann = g.objTmp("__ntc_class_annotations(" & g.fn.ns & ")", s.line)
      # (as text, which is how Cython keeps them)
      var text = if s.line in 1 .. g.srcLines.len: g.srcLines[s.line - 1].strip()
                 else: ""
      text = text[text.find(':') + 1 .. ^1]
      if s.value != nil and " = " in text: text = text[0 ..< text.find(" = ")]
      g.chk("PyObject_SetItem(" & ann.c & ", " & g.name(s.target.s) & ", " &
        g.konst('s', text.strip()) & ") < 0", s.line)
      g.release(ann)
    if s.value != nil:
      g.assign(s)
      g.bindNames(s.target)
  of skAugAssign: g.augAssign(s)
  of skReturn: g.returnStmt(s)
  of skDelete:
    g.delStmt(s)
    g.fn.bound = g.withoutUnbound(s)
  of skPass: discard
  of skBreak: g.jumpLoop(true, s)
  of skContinue: g.jumpLoop(false, s)
  of skIf:
    let c = g.condNow(s.test)
    g.open "if (" & c.c & ") {"
    g.release(c)
    let before = g.fn.bound
    g.stmts(s.body)
    let inBody = g.fn.bound
    g.fn.bound = before
    g.close()
    if s.orelse.len > 0:
      g.open "else {"
      g.stmts(s.orelse)
      g.close()
    # (bound after it: what every way through it that goes on binds)
    if ends(s.body):
      if ends(s.orelse): g.fn.bound = before
    elif not ends(s.orelse): g.fn.bound = g.fn.bound * inBody
    else: g.fn.bound = inBody
  of skWhile: g.whileStmt(s)
  of skFor: g.forStmt(s)
  of skTry, skWith:
    let before = g.withoutUnbound(s)
    g.fn.bound = before
    inc g.fn.unsure
    if s.kind == skTry: g.tryStmt(s) else: g.withStmt(s)
    dec g.fn.unsure
    g.fn.bound = before
  of skRaise: g.raiseStmt(s)
  of skAssert:
    let c = g.condNow(s.test)
    g.open "if (__ntc_unlikely(!" & c.c & ")) {"
    g.release(c)
    if s.value != nil:
      let m = g.toObj(g.expr(s.value), s.line)
      g.ln "PyErr_SetObject(PyExc_AssertionError, " & m.c & ");"
      g.release(m)
    else: g.ln "PyErr_SetNone(PyExc_AssertionError);"
    g.flush()
    g.ln g.fail(s.line)
    g.close()
  of skImport, skImportFrom: g.importStmt(s)
  of skGlobal: discard
  of skNonlocal:
    # (a cell of the enclosing function's: see `genFunction`)
    for n in s.names:
      if g.fn.info == nil or n notin g.fn.info.cells:
        err(s, "`nonlocal` of a name the enclosing function does not have")
  of skFuncDef:
    let f = g.makeFunction(s)
    if f.c.len > 0:
      let ent = g.m.ents.getOrDefault(s.name)
      if g.fn.kind == scModule and ent != nil and ent.kind == enFunc:
        # (C calls it by its C name; this is the name Python sees)
        g.chk("PyDict_SetItem(__ntc_d, " & g.name(s.name) & ", " & f.c &
          ") < 0", s.line)
        g.release(f)
      else: g.assignTo(mkName(s.name, s.line), f, s.line)
  of skClassDef: g.classDef(s)
  g.flush()

proc stmts(g: Gen; body: seq[Stmt]) =
  for s in body: g.stmt(s)

# ---------------------------------------------------------------------------
# a function's variables

proc walkExprs(e: Expr; visit: proc (e: Expr)) =
  ## Every expression of `e` that runs in its own scope's time: not what a
  ## lambda or a comprehension keeps for later.
  if e == nil: return
  visit(e)
  if e.kind in {ekLambda, ekGenExp, ekListComp, ekSetComp, ekDictComp}:
    if e.gens.len > 0: walkExprs(e.gens[0].iter, visit)
    return
  walkExprs(e.a, visit)
  walkExprs(e.b, visit)
  walkExprs(e.c, visit)
  for x in e.list: walkExprs(x, visit)
  for x in e.list2: walkExprs(x, visit)

proc walkStmts(body: seq[Stmt]; visit: proc (s: Stmt);
               exprs: proc (e: Expr)) =
  ## The statements of a function, its nested functions and classes aside.
  for s in body:
    visit(s)
    for e in [s.target, s.value, s.test, s.iter, s.cause]: walkExprs(e, exprs)
    for e in s.targets: walkExprs(e, exprs)
    if s.kind in {skFuncDef, skClassDef}: continue
    walkStmts(s.body, visit, exprs)
    walkStmts(s.orelse, visit, exprs)
    walkStmts(s.finalbody, visit, exprs)
    for h in s.handlers: walkStmts(h.body, visit, exprs)
    for it in s.items:
      walkExprs(it.ctx, exprs)
      walkExprs(it.vars, exprs)

proc addLocal(g: Gen; name: string; ty: Ty; declared: bool): Local =
  if name in g.fn.locals:
    result = g.fn.locals[name]
    if declared and not result.declared:
      result.ty = ty
      result.declared = true
    return
  result = Local(name: name, ty: ty, declared: declared)
  g.fn.locals[name] = result
  g.fn.order.add result

proc collectLocals(g: Gen; body: seq[Stmt]) =
  ## The names a function binds, each with its declared type, if any.
  var untyped: seq[string]
  proc bindName(n: string) =
    if n in g.fn.globals: return
    if n notin g.fn.locals:
      discard g.addLocal(n, nil, false)
      untyped.add n
    else: g.fn.locals[n].rebound = true
  proc bindTarget(e: Expr) =
    var names: seq[string]
    targetNames(e, names)
    for n in names: bindName(n)
  let visitS1 = proc (s: Stmt) =
    if s.kind == skGlobal:
      for n in s.names: g.fn.globals.incl n
  let visitE1 = proc (e: Expr) = discard
  walkStmts(body, visitS1, visitE1)
  let visitS2 = proc (s: Stmt) =
    case s.kind
    of skAnnAssign:
      if s.target.kind == ekName and s.target.s notin g.fn.globals:
        let ty = g.annTy(s.annotation)
        let l = g.addLocal(s.target.s, (if ty == nil: objTy else: ty), true)
        if s.value != nil: l.rebound = true
    of skAssign:
      if s.value.declareCall and s.targets.len == 1 and
          s.targets[0].kind == ekName:
        let ty = g.annTy(s.value.list[0])
        g.addLocal(s.targets[0].s, (if ty == nil: objTy else: ty),
          true).rebound = true
      else:
        for t in s.targets: bindTarget(t)
    of skAugAssign:
      if s.target.kind == ekName:
        bindName(s.target.s)
        if s.target.s in g.fn.locals: g.fn.locals[s.target.s].overflow = true
    of skFor: bindTarget(s.target)
    of skWith:
      for it in s.items:
        if it.vars != nil: bindTarget(it.vars)
    of skTry:
      for h in s.handlers:
        if h.name.len > 0: bindName(h.name)
    of skImport:
      for a in s.aliases:
        if a.name != "cython":
          bindName(if a.asname.len > 0: a.asname else: a.name.split('.')[0])
    of skImportFrom:
      if not s.module.startsWith("cython"):
        for a in s.aliases:
          bindName(if a.asname.len > 0: a.asname else: a.name)
    of skFuncDef, skClassDef: bindName(s.name)
    of skDelete:
      for t in s.targets:
        if t.kind == ekName and t.s in g.fn.locals:
          g.fn.locals[t.s].nullable = true
          g.fn.locals[t.s].rebound = true
    else: discard
  let visitE2 = proc (e: Expr) =
    if e.kind == ekNamedExpr: bindName(e.a.s)
    if e.kind == ekBin and e.s in ["+", "-", "*", "<<", "**"]:
      for side in [e.a, e.b]:
        if side.kind == ekName and side.s in g.fn.locals:
          g.fn.locals[side.s].overflow = true
  walkStmts(body, visitS2, visitE2)
  # What is not declared is what it is given, where that is one C type
  # that an object could not stand for, or that loses nothing.
  if untyped.len == 0: return
  for n in untyped: g.fn.locals[n].ty = objTy
  g.inferring = true
  # (The first round goes by what does not read the variables inferred,
  # as `x = 0.5` of `x = x * 2.0`; the rounds after it by all, until the
  # types settle. Any that do not are objects.)
  var round = 0
  var settled = false
  while not settled and round < 8:
    let before = untyped.mapIt(g.fn.locals[it].ty)
    for n in untyped: g.fn.locals[n].seen.setLen 0
    proc given(target: Expr; ty: Ty) =
      if target.kind == ekName and target.s in untyped:
        g.fn.locals[target.s].seen.add ty
      elif target.kind in {ekTuple, ekList}:
        for t in target.list: given((if t.kind == ekStarred: t.a else: t), objTy)
    let visitS3 = proc (s: Stmt) =
      case s.kind
      of skAssign:
        if s.value.declareCall: return
        if round == 0 and untyped.anyIt(it in usedNames(@[], s.value)): return
        let ty = if s.targets.anyIt(it.kind == ekName and it.s in untyped):
                   g.typeOf(s.value) else: objTy
        for t in s.targets:
          if t.kind in {ekTuple, ekList} and s.value.kind == ekTuple and
              s.targets.len == 1 and s.value.list.len == t.list.len and
              (s.value.list & t.list).allIt(it.kind != ekStarred):
            for i, x in t.list:
              given(x, if x.kind == ekName and x.s in untyped:
                         g.typeOf(s.value.list[i]) else: objTy)
          else: given(t, ty)
      of skFor:
        # (a str's characters are `Py_UCS4`, as Cython infers them)
        let it = if s.target.kind == ekName and s.target.s in untyped:
                   g.typeOf(s.iter) else: objTy
        given(s.target, if it.kind == tObj and it.builtin == "str": ucs4Ty
                        else: objTy)
      of skWith:
        for it in s.items:
          if it.vars != nil: given(it.vars, objTy)
      of skTry:
        for h in s.handlers:
          if h.name.len > 0: given(mkName(h.name, 0), objTy)
      of skImport, skImportFrom, skFuncDef, skClassDef:
        var names: seq[string]
        if s.kind in {skFuncDef, skClassDef}: names.add s.name
        for a in s.aliases:
          names.add (if a.asname.len > 0: a.asname else: a.name.split('.')[0])
        for n in names: given(mkName(n, 0), objTy)
      else: discard
    let visitE3 = proc (e: Expr) =
      if e.kind == ekNamedExpr: given(e.a, g.typeOf(e.b))
    walkStmts(body, visitS3, visitE3)
    for n in untyped:
      let l = g.fn.locals[n]
      var ty: Ty
      var mixed = false
      for t in l.seen:
        if t.kind == tVoid: mixed = true
        elif ty == nil: ty = t
        elif sameTy(ty, t): discard
        elif ty.kind == tNull and t.kind in {tPtr, tArray}: ty = t
        elif t.kind == tNull and ty.kind in {tPtr, tArray}: discard
        elif ty.kind == tPtr and t.kind == tPtr and
            (t.base.kind == tVoid or (ty.base.kind == tInt and
            t.base.kind == tInt and ty.base.rank == t.base.rank)):
          discard   # (`uint8_t *` and `unsigned char *`, say)
        elif ty.kind == tPtr and t.kind == tPtr and ty.base.kind == tVoid: ty = t
        elif ty.isNum and t.isNum and ty.kind == t.kind: ty = promote(ty, t)
        else: mixed = true
      if ty == nil or mixed: ty = objTy
      elif ty.kind == tNull: ty = ptrTo(voidTy)
      elif ty.kind in {tInt, tEnum}:
        if l.overflow: ty = objTy
        elif ty.kind == tInt and ty.rank < 5 and not ty.isUcs4: ty = longTy
      elif ty.kind == tArray: ty = ptrTo(ty.base)
      elif ty.kind == tObj and ty.cls == nil: ty = objTy
      l.ty = ty
    settled = round > 0 and toSeq(0 ..< untyped.len).allIt(
      sameTy(before[it], g.fn.locals[untyped[it]].ty))
    inc round
  if not settled:
    for n in untyped: g.fn.locals[n].ty = objTy
  g.inferring = false
  for n in untyped:
    let l = g.fn.locals[n]
    if l.ty.isObj: l.nullable = true
