## A tokenizer and parser for the `.pxd` files the translator writes:
## Cython declarations, covering every form `translate.nim`'s `pxdSignature`,
## `externProcDecl`, `externTypeDecl`, `externBlocks`, `pxdType`,
## `enumItems`, `structFields` and `types.cDecl` emit. Builds the tree
## `pyast.nim` declares.
import std/[strutils, sets, sequtils]
import pyast
export pyast

# ---------------------------------------------------------------------------
# tokens: the same indentation/comment/string conventions as `pyparse.nim`,
## but a much smaller surface -- no f-strings, no numeric literal decoding
## (an enum value or a default is kept exactly as written).

type
  TokKind = enum tkIndent, tkDedent, tkNewline, tkName, tkNumber, tkOp, tkString, tkEnd
  Token = object
    kind: TokKind
    s: string
    line, col: int
    pos: int        ## byte offset in the source, for raw-text capture
    triple: bool

proc isIdentStart(c: char): bool = c == '_' or c.isAlphaAscii or c.ord >= 128
proc isIdentCont(c: char): bool = c == '_' or c.isAlphaNumeric or c.ord >= 128

type Lexer = object
  src: string
  pos, line, col: int
  filename: string
  parenDepth: int
  indents: seq[int]
  atLineStart: bool
  toks: seq[Token]

proc lexErr(lx: Lexer; msg: string): ref ParseError =
  newException(ParseError, lx.filename & "(" & $lx.line & ", " & $lx.col &
    ") Error: " & msg)

proc cur(lx: Lexer): char = (if lx.pos < lx.src.len: lx.src[lx.pos] else: '\0')
proc at(lx: Lexer; off: int): char =
  let p = lx.pos + off
  if p < lx.src.len: lx.src[p] else: '\0'

proc adv(lx: var Lexer) =
  if lx.pos < lx.src.len:
    if lx.src[lx.pos] == '\n': inc lx.line; lx.col = 0
    else: inc lx.col
    inc lx.pos

proc indentWidth(s: string): int =
  for c in s:
    if c == '\t': result = (result div 8 + 1) * 8
    else: inc result

proc skipStringBody(lx: var Lexer; quote: char; triple: bool): string =
  while true:
    if lx.pos >= lx.src.len: raise lexErr(lx, "unterminated string literal")
    let c = lx.cur
    if c == '\\':
      result.add c
      adv(lx)
      if lx.pos < lx.src.len:
        result.add lx.cur
        adv(lx)
      continue
    if c == quote:
      if not triple:
        adv(lx)
        return result
      if lx.at(1) == quote and lx.at(2) == quote:
        adv(lx); adv(lx); adv(lx)
        return result
      result.add c
      adv(lx)
      continue
    if c == '\n' and not triple:
      raise lexErr(lx, "EOL while scanning string literal")
    result.add c
    adv(lx)

const op3 = ["...", "**="]
const op2 = ["==", "!=", "<=", ">=", "->", "::", "+=", "-=", "*=", "/="]

proc tokenize(src, filename: string): seq[Token] =
  var lx = Lexer(src: src, pos: 0, line: 1, col: 0, filename: filename,
    indents: @[0], atLineStart: true)
  template add(t: Token) = lx.toks.add t
  while lx.pos < lx.src.len or lx.atLineStart:
    if lx.atLineStart and lx.parenDepth == 0:
      var indent = ""
      while lx.cur in {' ', '\t'}: indent.add lx.cur; adv(lx)
      if lx.cur == '\0': break
      if lx.cur == '\n': adv(lx); continue
      if lx.cur == '#':
        while lx.cur notin {'\n', '\0'}: adv(lx)
        continue
      let w = indentWidth(indent)
      if w > lx.indents[^1]:
        lx.indents.add w
        add Token(kind: tkIndent, line: lx.line, pos: lx.pos)
      else:
        while w < lx.indents[^1]:
          discard lx.indents.pop()
          add Token(kind: tkDedent, line: lx.line, pos: lx.pos)
        if w != lx.indents[^1]:
          raise lexErr(lx, "unindent does not match any outer indentation level")
      lx.atLineStart = false
    if lx.pos >= lx.src.len: break
    let c = lx.cur
    if c in {' ', '\t'}: adv(lx); continue
    if c == '\\' and lx.at(1) == '\n': adv(lx); adv(lx); continue
    if c == '#':
      while lx.cur notin {'\n', '\0'}: adv(lx)
      continue
    if c == '\n':
      adv(lx)
      if lx.parenDepth == 0:
        if lx.toks.len > 0 and lx.toks[^1].kind != tkNewline:
          add Token(kind: tkNewline, line: lx.line - 1, pos: lx.pos)
        lx.atLineStart = true
      continue
    if c == '\r': adv(lx); continue
    if isIdentStart(c):
      let sl = lx.line; let sc = lx.col; let sp = lx.pos
      var name = ""
      while isIdentCont(lx.cur): name.add lx.cur; adv(lx)
      add Token(kind: tkName, s: name, line: sl, col: sc, pos: sp)
      continue
    if c.isDigit or (c == '.' and lx.at(1).isDigit):
      let sl = lx.line; let sc = lx.col; let sp = lx.pos
      var s = ""
      if c == '0' and lx.at(1) in {'x', 'X'}:
        s.add lx.cur; adv(lx); s.add lx.cur; adv(lx)
        while lx.cur.isAlphaNumeric: s.add lx.cur; adv(lx)
      else:
        while lx.cur.isDigit or lx.cur == '.' or lx.cur in {'e', 'E'} or
            (lx.cur in {'+', '-'} and s.len > 0 and s[^1] in {'e', 'E'}):
          s.add lx.cur; adv(lx)
      add Token(kind: tkNumber, s: s, line: sl, col: sc, pos: sp)
      continue
    if c in {'"', '\''}:
      let sl = lx.line; let sc = lx.col; let sp = lx.pos
      let quote = c
      adv(lx)
      var triple = false
      if lx.cur == quote and lx.at(1) == quote:
        adv(lx); adv(lx); triple = true
      let body = skipStringBody(lx, quote, triple)
      add Token(kind: tkString, s: body, line: sl, col: sc, pos: sp, triple: triple)
      continue
    let sl = lx.line; let sc = lx.col; let sp = lx.pos
    var matched = ""
    for o in op3:
      if lx.pos + o.len <= lx.src.len and lx.src[lx.pos ..< lx.pos + o.len] == o:
        matched = o; break
    if matched.len == 0:
      for o in op2:
        if lx.pos + o.len <= lx.src.len and lx.src[lx.pos ..< lx.pos + o.len] == o:
          matched = o; break
    if matched.len == 0: matched = $c
    for i in 0 ..< matched.len: adv(lx)
    if matched in ["(", "[", "{"]: inc lx.parenDepth
    elif matched in [")", "]", "}"]: dec lx.parenDepth
    add Token(kind: tkOp, s: matched, line: sl, col: sc, pos: sp)
  if lx.toks.len > 0 and lx.toks[^1].kind != tkNewline:
    add Token(kind: tkNewline, line: lx.line, pos: lx.pos)
  while lx.indents.len > 1:
    discard lx.indents.pop()
    add Token(kind: tkDedent, line: lx.line, pos: lx.pos)
  add Token(kind: tkEnd, line: lx.line, pos: lx.src.len)
  result = lx.toks

# ---------------------------------------------------------------------------
# the parser

type Parser = object
  toks: seq[Token]
  pos: int
  filename: string
  src: string

const primWords = toHashSet(["unsigned", "signed", "long", "short", "int",
  "char", "double", "float", "void"])

proc perr(p: Parser; msg: string): ref ParseError =
  let t = p.toks[p.pos]
  newException(ParseError, p.filename & "(" & $t.line & ", -1) Error: " & msg)

proc cur(p: Parser): Token = p.toks[p.pos]
proc peek(p: Parser; n: int): Token =
  let i = p.pos + n
  if i < p.toks.len: p.toks[i] else: p.toks[^1]

proc advance(p: var Parser): Token =
  result = p.toks[p.pos]
  if p.pos < p.toks.len - 1: inc p.pos

proc isOp(p: Parser; s: string): bool = p.cur.kind == tkOp and p.cur.s == s
proc isName(p: Parser; s: string): bool = p.cur.kind == tkName and p.cur.s == s

proc expectOp(p: var Parser; s: string) =
  if not p.isOp(s): raise p.perr("expected '" & s & "'")
  discard p.advance()

proc expectKw(p: var Parser; s: string) =
  if not p.isName(s): raise p.perr("expected '" & s & "'")
  discard p.advance()

proc expectName(p: var Parser): string =
  if p.cur.kind != tkName: raise p.perr("expected a name")
  result = p.cur.s
  discard p.advance()

proc endOfLine(p: var Parser) =
  if p.cur.kind == tkNewline: discard p.advance()
  elif p.cur.kind notin {tkEnd, tkDedent}: raise p.perr("expected end of line")

proc expectSuiteStart(p: var Parser) =
  if p.cur.kind != tkNewline: raise p.perr("expected end of line")
  discard p.advance()
  if p.cur.kind != tkIndent: raise p.perr("expected an indented block")
  discard p.advance()

proc atSuiteEnd(p: Parser): bool = p.cur.kind in {tkDedent, tkEnd}

proc endSuite(p: var Parser) =
  if p.cur.kind == tkDedent: discard p.advance()
  else: raise p.perr("expected a dedent")

proc captureRawUntil(p: var Parser; stops: openArray[string]): string =
  ## The raw source text from the current token up to (not including) the
  ## first token at bracket depth 0 that is in `stops`, a newline/dedent/
  ## end, or an unmatched closing bracket -- used for an enum value, a
  ## default, or an array size, all kept exactly as written.
  let startPos = p.cur.pos
  var depth = 0
  var i = p.pos
  while true:
    let t = p.toks[i]
    if t.kind in {tkNewline, tkDedent, tkEnd}: break
    if t.kind == tkOp and t.s in ["(", "[", "{"]:
      inc depth
    elif t.kind == tkOp and t.s in [")", "]", "}"]:
      if depth == 0: break
      dec depth
    elif depth == 0 and t.kind == tkOp and t.s in stops:
      break
    inc i
  let endPos = p.toks[i].pos
  p.pos = i
  p.src[startPos ..< endPos].strip()

proc captureSimpleValue(p: var Parser): string =
  ## A single (optionally negative, optionally dotted) value, for an
  ## `except` clause's value, which must not swallow a following `nogil`.
  if p.isOp("-"):
    result.add '-'
    discard p.advance()
  if p.cur.kind in {tkName, tkNumber}:
    result.add p.advance().s
    while p.isOp("."):
      result.add '.'
      discard p.advance()
      result.add p.expectName()

proc dedentDoc(raw: string): string =
  ## Recovers a docstring/verbatim block's original text: the translator
  ## indents every non-blank line it writes by 4 spaces (see
  ## `externBlocks`/`pxdType` in translate.nim).
  let lines = raw.splitLines()
  var outLines: seq[string]
  for i, line in lines:
    if i == 0: outLines.add line
    elif line.startsWith("    "): outLines.add line[4 .. ^1]
    elif line.strip().len == 0: outLines.add ""
    else: outLines.add line
  outLines.join("\n").strip(leading = false, trailing = true)

proc parseDottedNameTok(p: var Parser): string =
  result = p.expectName()
  while p.isOp("."):
    discard p.advance()
    result.add "." & p.expectName()

# ---------------------------------------------------------------------------
# type expressions and C declarators

proc parseBaseType(p: var Parser): TypeExpr =
  if p.cur.kind != tkName: raise p.perr("expected a type")
  let first = p.advance().s
  var name: string
  if first in primWords:
    var words = @[first]
    while p.cur.kind == tkName and p.cur.s in primWords:
      words.add p.advance().s
    name = words.join(" ")
  else:
    name = first
    while p.isOp("."):
      discard p.advance()
      name.add "." & p.expectName()
  if p.isOp("["):
    discard p.advance()
    let content = p.captureRawUntil(["]"])
    p.expectOp("]")
    if ':' in content:
      let contiguous = content.replace(" ", "") == "::1"
      return TypeExpr(kind: tyMemView, base: TypeExpr(kind: tyName, name: name),
        contiguous: contiguous)
    return TypeExpr(kind: tyName, name: name)   # a generic: keep the head
  if p.isOp("|"):
    while p.isOp("|"):
      discard p.advance()
      discard p.parseBaseType()   # the other side(s): no C type of its own
    return TypeExpr(kind: tyName, name: "object")
  TypeExpr(kind: tyName, name: name)

proc parseParamListBody(p: var Parser): tuple[params: seq[PxdParam], varargs: bool]
proc parseFuncSig(p: var Parser): FuncSig

proc parseDeclarator(p: var Parser; base: TypeExpr): tuple[typ: TypeExpr, name: string] =
  ## Parses the part of a C declaration after its base type: pointers,
  ## `const`, a name (or none, for an unnamed parameter), arrays, and the
  ## `(*name)(params)` function-pointer form.
  var t = base
  while true:
    if p.isName("const"):
      discard p.advance()
      t = TypeExpr(kind: tyConst, base: t)
    elif p.isOp("*"):
      discard p.advance()
      t = TypeExpr(kind: tyPtr, base: t)
    else: break
  if p.isOp("("):
    discard p.advance()
    var starCount = 0
    var constInner = false
    while true:
      if p.isName("const"):
        discard p.advance(); constInner = true
      elif p.isOp("*"):
        discard p.advance(); inc starCount
      else: break
    var name = ""
    if p.cur.kind == tkName: name = p.advance().s
    p.expectOp(")")
    p.expectOp("(")
    let (params, varargs) = p.parseParamListBody()
    let sig = p.parseFuncSig()
    let fn = TypeExpr(kind: tyFunc, base: t, params: params, varargs: varargs, sig: sig)
    var wrapped = fn
    for i in 0 ..< max(starCount, 1): wrapped = TypeExpr(kind: tyPtr, base: wrapped)
    if constInner: wrapped = TypeExpr(kind: tyConst, base: wrapped)
    return (wrapped, name)
  var name = ""
  if p.cur.kind == tkName: name = p.advance().s
  if p.isOp("["):
    var sizes: seq[string]
    while p.isOp("["):
      discard p.advance()
      var size = ""
      if not p.isOp("]"): size = p.captureRawUntil(["]"])
      p.expectOp("]")
      sizes.add size
    var typ = t
    for i in countdown(sizes.high, 0): typ = TypeExpr(kind: tyArray, base: typ, size: sizes[i])
    return (typ, name)
  (t, name)

proc parseTypeWithConst(p: var Parser): TypeExpr =
  var leadingConst = false
  if p.isName("const"):
    discard p.advance()
    leadingConst = true
  result = p.parseBaseType()
  if leadingConst: result = TypeExpr(kind: tyConst, base: result)

proc parseFuncSig(p: var Parser): FuncSig =
  if p.isName("except"):
    discard p.advance()
    if p.isOp("*"):
      discard p.advance()
      result.exceptVal = "*"
    else:
      if p.isOp("?"):
        discard p.advance()
        result.exceptCheck = true
      result.exceptVal = p.captureSimpleValue()
  elif p.isName("noexcept"):
    discard p.advance()
    result.noexcept = true
  if p.isName("nogil"):
    discard p.advance()
    result.nogil = true
  if p.isName("with"):
    discard p.advance()
    p.expectKw("gil")
    result.withGil = true

proc parseParamListBody(p: var Parser): tuple[params: seq[PxdParam], varargs: bool] =
  ## Parses a parameter list, the opening `(` already consumed.
  if p.isOp(")"):
    discard p.advance()
    return (@[], false)
  if p.isName("void") and p.peek(1).kind == tkOp and p.peek(1).s == ")":
    discard p.advance(); discard p.advance()
    return (@[], false)
  var params: seq[PxdParam]
  var varargs = false
  while true:
    if p.isOp("..."):
      discard p.advance()
      varargs = true
    elif p.isName("self") and p.peek(1).kind == tkOp and p.peek(1).s in [",", ")"]:
      discard p.advance()
      params.add PxdParam(name: "self", typ: nil)
    else:
      let base = p.parseTypeWithConst()
      let (typ, name) = p.parseDeclarator(base)
      var param = PxdParam(name: name, typ: typ)
      if p.isOp("="):
        discard p.advance()
        param.hasDefault = true
        if p.isOp("*"): discard p.advance()
        else: param.default = p.captureRawUntil([",", ")"])
      params.add param
    if p.isOp(","): discard p.advance()
    else: break
  p.expectOp(")")
  (params, varargs)

# ---------------------------------------------------------------------------
# bodies: struct fields, enum items, class fields/methods

proc parseStructBody(p: var Parser): seq[PxdField] =
  p.expectSuiteStart()
  while not p.atSuiteEnd():
    if p.cur.kind == tkNewline: discard p.advance(); continue
    if p.isName("pass"):
      discard p.advance(); p.endOfLine(); continue
    let base = p.parseTypeWithConst()
    var fields = @[p.parseDeclarator(base)]
    while p.isOp(","):
      discard p.advance()
      fields.add p.parseDeclarator(base)
    p.endOfLine()
    for f in fields: result.add PxdField(name: f.name, typ: f.typ)
  p.endSuite()

proc parseEnumBody(p: var Parser): seq[PxdEnumItem] =
  p.expectSuiteStart()
  while not p.atSuiteEnd():
    if p.cur.kind == tkNewline: discard p.advance(); continue
    if p.isName("pass"):
      discard p.advance(); p.endOfLine(); continue
    let name = p.expectName()
    var cname = ""
    if p.cur.kind == tkString: cname = p.advance().s
    var value = ""
    if p.isOp("="):
      discard p.advance()
      value = p.captureRawUntil(@[])
    result.add PxdEnumItem(name: name, cname: cname, value: value)
    p.endOfLine()
  p.endSuite()

proc tryParseDocLine(p: var Parser): string =
  ## A lone triple-quoted string on its own line: the preceding field's doc.
  if p.cur.kind == tkString and p.cur.triple and p.peek(1).kind in
      {tkNewline, tkDedent, tkEnd}:
    result = dedentDoc(p.advance().s)
    p.endOfLine()

proc parseClassBody(p: var Parser): tuple[fields: seq[PxdField], methods: seq[PxdFunc]] =
  p.expectSuiteStart()
  while not p.atSuiteEnd():
    if p.cur.kind == tkNewline: discard p.advance(); continue
    if p.isName("pass"):
      discard p.advance(); p.endOfLine(); continue
    let isCpdef = p.isName("cpdef")
    if not (isCpdef or p.isName("cdef")): raise p.perr("expected 'cdef' or 'cpdef'")
    let kwLine = p.cur.line
    discard p.advance()
    var inline = false
    if p.isName("inline"):
      discard p.advance(); inline = true
    var vis = ""
    if p.isName("public") or p.isName("readonly"):
      vis = p.advance().s
    let base = p.parseTypeWithConst()
    let (typ0, name0) = p.parseDeclarator(base)
    if p.isOp("("):
      discard p.advance()
      let (params, varargs) = p.parseParamListBody()
      let sig = p.parseFuncSig()
      p.endOfLine()
      result.methods.add PxdFunc(name: name0, ret: typ0, params: params,
        varargs: varargs, cpdef: isCpdef, inline: inline, sig: sig, line: kwLine)
    else:
      var fields = @[(typ: typ0, name: name0)]
      while p.isOp(","):
        discard p.advance()
        fields.add p.parseDeclarator(base)
      p.endOfLine()
      let doc = p.tryParseDocLine()
      for f in fields:
        result.fields.add PxdField(name: f.name, typ: f.typ, visibility: vis, doc: doc)
  p.endSuite()

# ---------------------------------------------------------------------------
# declarations

proc parseStructDecl(p: var Parser; line: int; isTypedef: bool): PxdDecl =
  let isUnion = p.isName("union")
  discard p.advance()  # struct/union
  var name = ""
  if p.cur.kind == tkName: name = p.advance().s
  var cname = ""
  if p.cur.kind == tkString: cname = p.advance().s
  result = PxdDecl(kind: pdStruct, line: line, name: name, cname: cname,
    isUnion: isUnion, isTypedef: isTypedef)
  if p.isOp(":"):
    discard p.advance()
    result.fields = p.parseStructBody()
  else:
    result.forward = true
    p.endOfLine()

proc parseEnumDecl(p: var Parser; line: int; isTypedef, cpdefFlag: bool): PxdDecl =
  discard p.advance()  # enum
  var name = ""
  if p.cur.kind == tkName: name = p.advance().s
  var cname = ""
  if p.cur.kind == tkString: cname = p.advance().s
  p.expectOp(":")
  let items = p.parseEnumBody()
  PxdDecl(kind: pdEnum, line: line, name: name, cname: cname, items: items,
    isTypedef: isTypedef, cpdef: cpdefFlag)

proc parseClassDecl(p: var Parser; line: int): PxdDecl =
  discard p.advance()  # class
  let name = p.expectName()
  var base = ""
  if p.isOp("("):
    discard p.advance()
    base = p.parseDottedNameTok()
    p.expectOp(")")
  p.expectOp(":")
  let (fields, methods) = p.parseClassBody()
  PxdDecl(kind: pdClass, line: line, name: name, base: base, fields: fields,
    methods: methods)

proc parseFuncOrVar(p: var Parser; line: int; cpdefFlag, inline: bool): PxdDecl =
  let base = p.parseTypeWithConst()
  let (typ0, name0) = p.parseDeclarator(base)
  var cname = ""
  if p.cur.kind == tkString: cname = p.advance().s
  if p.isOp("("):
    discard p.advance()
    let (params, varargs) = p.parseParamListBody()
    let sig = p.parseFuncSig()
    p.endOfLine()
    let fn = PxdFunc(name: name0, cname: cname, ret: typ0, params: params,
      varargs: varargs, cpdef: cpdefFlag, inline: inline, sig: sig, line: line)
    return PxdDecl(kind: pdFunc, line: line, fn: fn)
  p.endOfLine()
  PxdDecl(kind: pdVar, line: line, name: name0, cname: cname, typ: typ0)

proc parseExternItem(p: var Parser): PxdDecl

proc parseCtypedef(p: var Parser; line: int): PxdDecl =
  discard p.advance()  # ctypedef
  if p.isName("struct") or p.isName("union"):
    return p.parseStructDecl(line, isTypedef = true)
  if p.isName("enum"):
    return p.parseEnumDecl(line, isTypedef = true, cpdefFlag = false)
  let base = p.parseTypeWithConst()
  let (typ, name) = p.parseDeclarator(base)
  result = PxdDecl(kind: pdCtypedef, line: line, name: name, typ: typ)
  p.endOfLine()

proc parseExternItem(p: var Parser): PxdDecl =
  let ln = p.cur.line
  if p.isName("ctypedef"): return p.parseCtypedef(ln)
  if p.isName("struct") or p.isName("union"):
    return p.parseStructDecl(ln, isTypedef = false)
  if p.isName("enum"): return p.parseEnumDecl(ln, isTypedef = false, cpdefFlag = false)
  if p.isName("cpdef") and p.peek(1).kind == tkName and p.peek(1).s == "enum":
    discard p.advance()
    return p.parseEnumDecl(ln, isTypedef = false, cpdefFlag = true)
  p.parseFuncOrVar(ln, cpdefFlag = false, inline = false)

proc parseExternBlock(p: var Parser; line: int): PxdDecl =
  discard p.advance()  # extern
  p.expectKw("from")
  var header = ""
  if p.isOp("*"):
    discard p.advance()
    header = "*"
  else:
    if p.cur.kind != tkString: raise p.perr("expected a header string")
    header = p.advance().s
  var nogil = false
  if p.isName("nogil"):
    discard p.advance(); nogil = true
  p.expectOp(":")
  p.expectSuiteStart()
  var verbatim = ""
  if p.cur.kind == tkString and p.cur.triple and p.peek(1).kind in
      {tkNewline, tkDedent, tkEnd}:
    verbatim = dedentDoc(p.advance().s)
    p.endOfLine()
  var body: seq[PxdDecl]
  while not p.atSuiteEnd():
    if p.cur.kind == tkNewline: discard p.advance(); continue
    if p.isName("pass"):
      discard p.advance(); p.endOfLine(); continue
    body.add p.parseExternItem()
  p.endSuite()
  PxdDecl(kind: pdExtern, line: line, header: header, nogil: nogil,
    verbatim: verbatim, body: body)

proc parseCdefTop(p: var Parser): PxdDecl =
  let t = p.advance()  # cdef
  if p.isName("extern"): return p.parseExternBlock(t.line)
  if p.isName("struct") or p.isName("union"):
    return p.parseStructDecl(t.line, isTypedef = false)
  if p.isName("enum"): return p.parseEnumDecl(t.line, isTypedef = false, cpdefFlag = false)
  if p.isName("class"): return p.parseClassDecl(t.line)
  var inline = false
  if p.isName("inline"):
    discard p.advance(); inline = true
  p.parseFuncOrVar(t.line, cpdefFlag = false, inline = inline)

proc parseCpdefTop(p: var Parser): PxdDecl =
  let t = p.advance()  # cpdef
  if p.isName("enum"): return p.parseEnumDecl(t.line, isTypedef = false, cpdefFlag = true)
  var inline = false
  if p.isName("inline"):
    discard p.advance(); inline = true
  p.parseFuncOrVar(t.line, cpdefFlag = true, inline = inline)

proc parseAliasList(p: var Parser): seq[Alias] =
  while true:
    let name = p.parseDottedNameTok()
    var asname = ""
    if p.isName("as"):
      discard p.advance()
      asname = p.expectName()
    result.add Alias(name: name, asname: asname)
    if p.isOp(","): discard p.advance()
    else: break

proc parseModuleItem(p: var Parser): PxdDecl =
  let ln = p.cur.line
  if p.isName("cimport"):
    discard p.advance()
    let name = p.parseDottedNameTok()
    var asname = ""
    if p.isName("as"):
      discard p.advance()
      asname = p.expectName()
    result = PxdDecl(kind: pdCimport, line: ln, module: name, asname: asname)
    p.endOfLine()
  elif p.isName("from"):
    discard p.advance()
    let modname = p.parseDottedNameTok()
    p.expectKw("cimport")
    let aliases = p.parseAliasList()
    result = PxdDecl(kind: pdFromCimport, line: ln, module: modname, aliases: aliases)
    p.endOfLine()
  elif p.isName("include"):
    discard p.advance()
    if p.cur.kind != tkString: raise p.perr("expected a string")
    let name = p.advance().s
    result = PxdDecl(kind: pdInclude, line: ln, name: name)
    p.endOfLine()
  elif p.isName("ctypedef"):
    result = p.parseCtypedef(ln)
  elif p.isName("cdef"):
    result = p.parseCdefTop()
  elif p.isName("cpdef"):
    result = p.parseCpdefTop()
  else:
    raise p.perr("expected a declaration")

proc parsePxd*(src: string; filename = "<pxd>"): Pxd =
  ## Parses a `.pxd` file written by the translator into the tree
  ## `pyast.nim` declares.
  let toks = tokenize(src, filename)
  var p = Parser(toks: toks, pos: 0, filename: filename, src: src)
  var decls: seq[PxdDecl]
  while p.cur.kind != tkEnd:
    if p.cur.kind == tkNewline: discard p.advance(); continue
    decls.add p.parseModuleItem()
  Pxd(decls: decls)

# ---------------------------------------------------------------------------
# dump: a readable canonical rendering, for golden tests.

proc showParam(p: PxdParam): string
proc showSig(s: FuncSig): string
proc escapeDoc(s: string): string

proc showType(t: TypeExpr): string =
  if t == nil: return "nil"
  case t.kind
  of tyName: "Name(" & t.name & ")"
  of tyPtr: "Ptr(" & showType(t.base) & ")"
  of tyConst: "Const(" & showType(t.base) & ")"
  of tyArray: "Array(" & showType(t.base) & ", " & t.size & ")"
  of tyMemView: "MemView(" & showType(t.base) & ", contig=" & $t.contiguous & ")"
  of tyFunc:
    "Func(" & showType(t.base) & "; (" &
      t.params.mapIt(showParam(it)).join(", ") &
      (if t.varargs: ", ..." else: "") & ")" & showSig(t.sig) & ")"

proc showParam(p: PxdParam): string =
  result = (if p.name.len > 0: p.name else: "<unnamed>") & ": " & showType(p.typ)
  if p.hasDefault: result.add " =" & (if p.default.len > 0: p.default else: "*")

proc showSig(s: FuncSig): string =
  if s.noexcept: result.add " noexcept"
  if s.exceptVal.len > 0 or s.exceptCheck:
    result.add " except" & (if s.exceptCheck: "?" else: "") & " " & s.exceptVal
  if s.nogil: result.add " nogil"
  if s.withGil: result.add " with gil"

proc showField(f: PxdField): string =
  result = "field " & f.name & ": " & showType(f.typ)
  if f.cname.len > 0: result.add " cname=" & f.cname
  if f.visibility.len > 0: result.add " vis=" & f.visibility
  if f.doc.len > 0: result.add " doc=" & escapeDoc(f.doc)

proc escapeDoc(s: string): string =
  "\"" & s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n") & "\""

proc showFunc(f: PxdFunc): string =
  result = (if f.cpdef: "cpdef " else: "cdef ") & (if f.inline: "inline " else: "") &
    f.name
  if f.cname.len > 0: result.add " cname=" & f.cname
  result.add " -> " & showType(f.ret) & "(" &
    f.params.mapIt(showParam(it)).join(", ") & (if f.varargs: ", ..." else: "") &
    ")" & showSig(f.sig)

proc showDecl(d: PxdDecl; indent: int): seq[string] =
  let ind = "  ".repeat(indent)
  case d.kind
  of pdCimport:
    result.add ind & "cimport " & d.module & (if d.asname.len > 0: " as " & d.asname else: "")
  of pdFromCimport:
    result.add ind & "from " & d.module & " cimport " &
      d.aliases.mapIt(it.name & (if it.asname.len > 0: " as " & it.asname else: "")).join(", ")
  of pdInclude:
    result.add ind & "include " & d.name
  of pdExtern:
    result.add ind & "extern " & d.header & (if d.nogil: " nogil" else: "") &
      (if d.verbatim.len > 0: " verbatim=" & escapeDoc(d.verbatim) else: "")
    for sub in d.body: result.add showDecl(sub, indent + 1)
  of pdCtypedef:
    result.add ind & "ctypedef " & d.name & ": " & showType(d.typ)
  of pdStruct:
    result.add ind & (if d.isUnion: "union " else: "struct ") & d.name &
      (if d.cname.len > 0: " cname=" & d.cname else: "") &
      (if d.isTypedef: " typedef" else: "") & (if d.forward: " forward" else: "")
    for f in d.fields: result.add ind & "  " & showField(f)
  of pdEnum:
    result.add ind & (if d.cpdef: "cpdef " else: "") & "enum " & d.name &
      (if d.cname.len > 0: " cname=" & d.cname else: "") &
      (if d.isTypedef: " typedef" else: "")
    for it in d.items:
      result.add ind & "  item " & it.name &
        (if it.cname.len > 0: " cname=" & it.cname else: "") &
        (if it.value.len > 0: " = " & it.value else: "")
  of pdClass:
    result.add ind & "class " & d.name & (if d.base.len > 0: "(" & d.base & ")" else: "")
    for f in d.fields: result.add ind & "  " & showField(f)
    for m in d.methods: result.add ind & "  " & showFunc(m)
  of pdFunc:
    result.add ind & showFunc(d.fn)
  of pdVar:
    result.add ind & "var " & d.name & ": " & showType(d.typ) &
      (if d.cname.len > 0: " cname=" & d.cname else: "")

proc dump*(p: Pxd): string =
  var lines: seq[string]
  for d in p.decls: lines.add showDecl(d, 0)
  lines.join("\n")
