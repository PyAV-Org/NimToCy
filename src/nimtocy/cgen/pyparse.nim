## A tokenizer and recursive-descent parser for the `.py` files the
## translator writes: pure-Python Cython syntax, which is ordinary Python 3
## syntax using `cython.*` decorators/annotations. Builds the trees in
## `pyast.nim`, following the shapes of Python's own `ast` module.
##
## `async`/`await`/`match`/type-alias statements/`except*` are not needed by
## the translator's output and are rejected with `ParseError`.

import std/[strutils, tables, sets, sequtils]
import pyast
export pyast

# ---------------------------------------------------------------------------
# tokens

type
  TokKind = enum
    tkIndent, tkDedent, tkNewline, tkName, tkNumber, tkString, tkOp, tkEnd

  Token = object
    kind: TokKind
    s: string          ## text: identifier, operator spelling, raw number
    line, col: int
    endLine: int        ## the line the token ends on (triple strings only
                        ## ever span more than one)
    # string literals only:
    prefix: string      ## lowercased prefix ("", "r", "b", "f", "rb", "fr"..)
    body: string        ## raw text between the quotes, escapes untouched
    triple: bool

const keywords = toHashSet(["False", "None", "True", "and", "as", "assert",
  "break", "class", "continue", "def", "del", "elif", "else", "except",
  "finally", "for", "from", "global", "if", "import", "in", "is", "lambda",
  "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with",
  "yield"])

const unsupported = toHashSet(["async", "await", "match"])
  ## "match" is a soft keyword; we only reject it as a statement opener,
  ## checked where `match` syntax would appear.

proc isIdentStart(c: char): bool = c == '_' or c.isAlphaAscii or c.ord >= 128
proc isIdentCont(c: char): bool = c == '_' or c.isAlphaNumeric or c.ord >= 128

type Lexer = object
  src: string
  pos: int
  line, col: int
  filename: string
  parenDepth: int
  indents: seq[int]
  atLineStart: bool
  pendingDedents: int
  toks: seq[Token]

proc lexErr(lx: Lexer; msg: string): ref ParseError =
  newException(ParseError, lx.filename & "(" & $lx.line & ", " & $lx.col &
    ") Error: " & msg)

proc cur(lx: Lexer): char =
  if lx.pos < lx.src.len: lx.src[lx.pos] else: '\0'
proc at(lx: Lexer; off: int): char =
  let p = lx.pos + off
  if p < lx.src.len: lx.src[p] else: '\0'

proc adv(lx: var Lexer) =
  if lx.pos < lx.src.len:
    if lx.src[lx.pos] == '\n':
      inc lx.line
      lx.col = 0
    else:
      inc lx.col
    inc lx.pos

proc indentWidth(s: string): int =
  for c in s:
    if c == '\t': result = (result div 8 + 1) * 8
    else: inc result

proc skipStringBody(lx: var Lexer; quote: char; triple: bool): string =
  ## Consumes the string body (not the delimiters), leaving `lx` positioned
  ## right after the closing quote(s). Backslash escapes the next char
  ## regardless of raw-ness, for tokenizing purposes only.
  let startLine = lx.line
  let startCol = lx.col
  var body = ""
  while true:
    if lx.pos >= lx.src.len:
      raise lexErr(lx, "unterminated string literal")
    let c = lx.cur
    if c == '\\':
      body.add c
      adv(lx)
      if lx.pos < lx.src.len:
        body.add lx.cur
        adv(lx)
      continue
    if c == quote:
      if not triple:
        adv(lx)
        return body
      if lx.at(1) == quote and lx.at(2) == quote:
        adv(lx); adv(lx); adv(lx)
        return body
      body.add c
      adv(lx)
      continue
    if c == '\n':
      if not triple:
        lx.line = startLine; lx.col = startCol
        raise lexErr(lx, "EOL while scanning string literal")
      body.add c
      adv(lx)
      continue
    body.add c
    adv(lx)

proc scanNumber(lx: var Lexer): string =
  var s = ""
  if lx.cur == '0' and lx.at(1) in {'x', 'X', 'o', 'O', 'b', 'B'}:
    s.add lx.cur; adv(lx)
    s.add lx.cur; adv(lx)
    while lx.cur.isAlphaNumeric or lx.cur == '_':
      s.add lx.cur; adv(lx)
    return s
  while lx.cur.isDigit or lx.cur == '_':
    s.add lx.cur; adv(lx)
  if lx.cur == '.' and lx.at(1) != '.':
    s.add lx.cur; adv(lx)
    while lx.cur.isDigit or lx.cur == '_':
      s.add lx.cur; adv(lx)
  if lx.cur in {'e', 'E'} and (lx.at(1).isDigit or
      (lx.at(1) in {'+', '-'} and lx.at(2).isDigit)):
    s.add lx.cur; adv(lx)
    if lx.cur in {'+', '-'}: s.add lx.cur; adv(lx)
    while lx.cur.isDigit or lx.cur == '_':
      s.add lx.cur; adv(lx)
  if lx.cur in {'j', 'J'}:
    s.add lx.cur; adv(lx)
  return s

const op3 = ["**=", "//=", ">>=", "<<=", "...", "!=="]
const op2 = ["**", "//", ">>", "<<", "<=", ">=", "==", "!=", "->", ":=",
  "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "@="]

proc tokenize(src, filename: string): seq[Token] =
  var lx = Lexer(src: src, pos: 0, line: 1, col: 0, filename: filename,
    indents: @[0], atLineStart: true)
  template add(t: Token) = lx.toks.add t
  while lx.pos < lx.src.len or lx.atLineStart:
    if lx.atLineStart and lx.parenDepth == 0:
      # measure indentation of this physical line; skip blank/comment lines
      var mark = lx.pos
      var indent = ""
      while lx.cur in {' ', '\t'}:
        indent.add lx.cur
        adv(lx)
      if lx.cur == '\0': break
      if lx.cur == '\n':
        adv(lx)
        continue
      if lx.cur == '#':
        while lx.cur notin {'\n', '\0'}: adv(lx)
        continue
      let w = indentWidth(indent)
      if w > lx.indents[^1]:
        lx.indents.add w
        add Token(kind: tkIndent, line: lx.line, col: 0, endLine: lx.line)
      else:
        while w < lx.indents[^1]:
          discard lx.indents.pop()
          add Token(kind: tkDedent, line: lx.line, col: 0, endLine: lx.line)
        if w != lx.indents[^1]:
          raise lexErr(lx, "unindent does not match any outer indentation level")
      lx.atLineStart = false
    if lx.pos >= lx.src.len: break
    let c = lx.cur
    if c in {' ', '\t'}:
      adv(lx)
      continue
    if c == '\\' and lx.at(1) == '\n':
      adv(lx); adv(lx)
      continue
    if c == '\\' and lx.at(1) == '\r' and lx.at(2) == '\n':
      adv(lx); adv(lx); adv(lx)
      continue
    if c == '#':
      while lx.cur notin {'\n', '\0'}: adv(lx)
      continue
    if c == '\n':
      adv(lx)
      if lx.parenDepth == 0:
        if lx.toks.len > 0 and lx.toks[^1].kind != tkNewline:
          add Token(kind: tkNewline, line: lx.line - 1, col: 0, endLine: lx.line - 1)
        lx.atLineStart = true
      continue
    if c == '\r':
      adv(lx)
      continue
    # string prefix?
    if isIdentStart(c):
      let sl = lx.line; let sc = lx.col
      var name = ""
      while isIdentCont(lx.cur):
        name.add lx.cur
        adv(lx)
      let lowered = name.toLowerAscii
      if name.len <= 2 and lowered in ["r", "b", "f", "u", "rb", "br", "rf",
          "fr"] and lx.cur in {'"', '\''}:
        let quote = lx.cur
        adv(lx)
        var triple = false
        if lx.cur == quote and lx.at(1) == quote:
          adv(lx); adv(lx)
          triple = true
        let body = skipStringBody(lx, quote, triple)
        add Token(kind: tkString, line: sl, col: sc, prefix: lowered,
          body: body, triple: triple, endLine: lx.line)
      else:
        add Token(kind: tkName, s: name, line: sl, col: sc, endLine: sl)
      continue
    if c.isDigit or (c == '.' and lx.at(1).isDigit):
      let sl = lx.line; let sc = lx.col
      let s = scanNumber(lx)
      add Token(kind: tkNumber, s: s, line: sl, col: sc, endLine: sl)
      continue
    if c in {'"', '\''}:
      let sl = lx.line; let sc = lx.col
      let quote = c
      adv(lx)
      var triple = false
      if lx.cur == quote and lx.at(1) == quote:
        adv(lx); adv(lx)
        triple = true
      let body = skipStringBody(lx, quote, triple)
      add Token(kind: tkString, line: sl, col: sc, prefix: "", body: body,
        triple: triple, endLine: lx.line)
      continue
    # operators / punctuation
    let sl = lx.line; let sc = lx.col
    var matched = ""
    for o in op3:
      if lx.pos + o.len <= lx.src.len and lx.src[lx.pos ..< lx.pos + o.len] == o:
        matched = o
        break
    if matched.len == 0:
      for o in op2:
        if lx.pos + o.len <= lx.src.len and lx.src[lx.pos ..< lx.pos + o.len] == o:
          matched = o
          break
    if matched.len == 0:
      matched = $c
    for i in 0 ..< matched.len: adv(lx)
    if matched in ["(", "[", "{"]: inc lx.parenDepth
    elif matched in [")", "]", "}"]: dec lx.parenDepth
    add Token(kind: tkOp, s: matched, line: sl, col: sc, endLine: lx.line)
  if lx.toks.len > 0 and lx.toks[^1].kind != tkNewline:
    add Token(kind: tkNewline, line: lx.line, col: 0, endLine: lx.line)
  while lx.indents.len > 1:
    discard lx.indents.pop()
    add Token(kind: tkDedent, line: lx.line, col: 0, endLine: lx.line)
  add Token(kind: tkEnd, line: lx.line, col: 0, endLine: lx.line)
  result = lx.toks

# ---------------------------------------------------------------------------
# literal decoding

import std/unicode

proc bigMulAdd(acc: string; mulBy, addVal: int): string =
  ## `acc` (a decimal string) times `mulBy` plus `addVal`, as a decimal
  ## string: lets us convert hex/octal/binary literals of any size.
  var carry = addVal
  var digits: seq[int]
  for i in countdown(acc.len - 1, 0):
    let v = (ord(acc[i]) - ord('0')) * mulBy + carry
    digits.add v mod 10
    carry = v div 10
  while carry > 0:
    digits.add carry mod 10
    carry = carry div 10
  if digits.len == 0: digits.add 0
  result = newStringOfCap(digits.len)
  for i in countdown(digits.high, 0): result.add chr(digits[i] + ord('0'))

proc hexVal(c: char): int =
  case c
  of '0'..'9': ord(c) - ord('0')
  of 'a'..'f': ord(c) - ord('a') + 10
  of 'A'..'F': ord(c) - ord('A') + 10
  else: -1

proc decodeNumber(tok: Token; filename: string): Expr =
  let s = tok.s
  if s.len > 0 and s[^1] in {'j', 'J'}:
    raise newException(ParseError, filename & "(" & $tok.line & ", " &
      $tok.col & ") Error: imaginary literals are not supported")
  template mkInt(dec: string): Expr =
    Expr(kind: ekInt, line: tok.line, col: tok.col, s: dec)
  if s.len >= 2 and s[0] == '0' and s[1] in {'x', 'X'}:
    var acc = "0"
    for c in s[2 .. ^1]:
      if c == '_': continue
      acc = bigMulAdd(acc, 16, hexVal(c))
    return mkInt(acc)
  if s.len >= 2 and s[0] == '0' and s[1] in {'o', 'O'}:
    var acc = "0"
    for c in s[2 .. ^1]:
      if c == '_': continue
      acc = bigMulAdd(acc, 8, ord(c) - ord('0'))
    return mkInt(acc)
  if s.len >= 2 and s[0] == '0' and s[1] in {'b', 'B'}:
    var acc = "0"
    for c in s[2 .. ^1]:
      if c == '_': continue
      acc = bigMulAdd(acc, 2, ord(c) - ord('0'))
    return mkInt(acc)
  let clean = s.replace("_", "")
  if '.' in clean or 'e' in clean or 'E' in clean:
    return Expr(kind: ekFloat, line: tok.line, col: tok.col, s: clean)
  var i = 0
  while i < clean.len - 1 and clean[i] == '0': inc i
  return mkInt(clean[i .. ^1])

proc appendCodepoint(s: var string; cp: int) =
  s.add $Rune(cp)

proc decodeEscapes(body: string; isBytes: bool; filename: string;
    line, col: int): string =
  ## Decodes a non-raw string/bytes body (escapes interpreted).
  var i = 0
  while i < body.len:
    let c = body[i]
    if c != '\\':
      result.add c
      inc i
      continue
    if i + 1 >= body.len:
      result.add c
      inc i
      continue
    let n = body[i + 1]
    case n
    of '\n': i += 2
    of '\\': result.add '\\'; i += 2
    of '\'': result.add '\''; i += 2
    of '"': result.add '"'; i += 2
    of 'a': result.add '\a'; i += 2
    of 'b': result.add '\b'; i += 2
    of 'f': result.add '\f'; i += 2
    of 'n': result.add '\n'; i += 2
    of 'r': result.add '\r'; i += 2
    of 't': result.add '\t'; i += 2
    of 'v': result.add '\v'; i += 2
    of '0'..'7':
      var j = i + 1
      var v = 0
      var cnt = 0
      while j < body.len and body[j] in '0'..'7' and cnt < 3:
        v = v * 8 + (ord(body[j]) - ord('0'))
        inc j; inc cnt
      if isBytes: result.add chr(v and 0xff)
      else: appendCodepoint(result, v)
      i = j
    of 'x':
      if i + 3 < body.len and hexVal(body[i+2]) >= 0 and hexVal(body[i+3]) >= 0:
        let v = hexVal(body[i+2]) * 16 + hexVal(body[i+3])
        if isBytes: result.add chr(v)
        else: appendCodepoint(result, v)
        i += 4
      else:
        raise newException(ParseError, filename & "(" & $line & ", " & $col &
          ") Error: truncated \\x escape")
    of 'u', 'U':
      if isBytes:
        result.add c
        inc i
      else:
        let need = if n == 'u': 4 else: 8
        if i + 1 + need < body.len:
          var v = 0
          var ok = true
          for k in 0 ..< need:
            let hv = hexVal(body[i + 2 + k])
            if hv < 0: ok = false; break
            v = v * 16 + hv
          if ok:
            appendCodepoint(result, v)
            i += 2 + need
          else:
            raise newException(ParseError, filename & "(" & $line & ", " &
              $col & ") Error: truncated \\" & $n & " escape")
        else:
          raise newException(ParseError, filename & "(" & $line & ", " &
            $col & ") Error: truncated \\" & $n & " escape")
    of 'N':
      if isBytes:
        result.add c
        inc i
      else:
        raise newException(ParseError, filename & "(" & $line & ", " & $col &
          ") Error: \\N{...} named escapes are not supported")
    else:
      result.add '\\'
      result.add n
      i += 2

proc decodeStringToken(tok: Token; filename: string): tuple[s: string; isBytes: bool] =
  let isBytes = 'b' in tok.prefix
  let isRaw = 'r' in tok.prefix
  if isRaw:
    result = (tok.body, isBytes)
  else:
    result = (decodeEscapes(tok.body, isBytes, filename, tok.line, tok.col), isBytes)

# ---------------------------------------------------------------------------
# f-strings

proc parseExprSource(text: string; filename: string): Expr
  ## Forward declaration: parses `text` (an isolated expression, as found
  ## inside an f-string's `{...}`) and returns it with no position info
  ## (positions inside an f-string are omitted from both dumps).

type FPiece = object
  isExpr: bool
  lit: string            ## raw (undecoded) literal text, when not isExpr
  expr: string            ## raw expression text, when isExpr
  conv: string
  spec: string
  hasSpec: bool

proc splitFBody(body: string; filename: string; line, col: int): seq[FPiece] =
  var i = 0
  var lit = ""
  while i < body.len:
    let c = body[i]
    if c == '{' and i + 1 < body.len and body[i+1] == '{':
      lit.add '{'; i += 2; continue
    if c == '}' and i + 1 < body.len and body[i+1] == '}':
      lit.add '}'; i += 2; continue
    if c == '\\' and i + 1 < body.len:
      lit.add c; lit.add body[i+1]; i += 2; continue
    if c == '{':
      if lit.len > 0:
        result.add FPiece(isExpr: false, lit: lit)
        lit = ""
      inc i
      let start = i
      var depth = 0
      var inStr = '\0'
      var inTriple = false
      var closeAt = -1
      var specStart = -1
      while i < body.len:
        let d = body[i]
        if inStr != '\0':
          if d == '\\' and i + 1 < body.len:
            i += 2; continue
          if d == inStr:
            if inTriple:
              if i + 2 < body.len and body[i+1] == inStr and body[i+2] == inStr:
                inStr = '\0'; i += 3; continue
              else: inc i; continue
            else:
              inStr = '\0'; inc i; continue
          inc i
          continue
        case d
        of '\'', '"':
          inStr = d
          if i + 2 < body.len and body[i+1] == d and body[i+2] == d:
            inTriple = true; i += 3
          else:
            inTriple = false; inc i
        of '(', '[', '{': inc depth; inc i
        of ')', ']': dec depth; inc i
        of '}':
          if depth == 0: closeAt = i; break
          dec depth; inc i
        of ':':
          if depth == 0 and specStart < 0 and
              not (i + 1 < body.len and body[i+1] == '='):
            specStart = i + 1
          inc i
        else: inc i
      if closeAt < 0:
        raise newException(ParseError, filename & "(" & $line & ", " & $col &
          ") Error: unterminated expression in f-string")
      var exprEnd = if specStart >= 0: specStart - 1 else: closeAt
      var exprText = body[start ..< exprEnd]
      var conv = ""
      if exprText.len >= 2 and exprText[^2] == '!' and
          exprText[^1] in {'r', 's', 'a'}:
        conv = $exprText[^1]
        exprText = exprText[0 ..< exprText.len - 2]
      var piece = FPiece(isExpr: true, expr: exprText, conv: conv)
      if specStart >= 0:
        piece.hasSpec = true
        piece.spec = body[specStart ..< closeAt]
      result.add piece
      i = closeAt + 1
      continue
    lit.add c
    inc i
  if lit.len > 0: result.add FPiece(isExpr: false, lit: lit)

proc decodeLiteralPiece(raw: string; isRaw: bool; filename: string;
    line, col: int): string =
  if isRaw: raw else: decodeEscapes(raw, false, filename, line, col)

proc buildFStrPieces(pieces: seq[FPiece]; isRaw: bool; filename: string;
    line, col: int): seq[Expr] =
  for p in pieces:
    if not p.isExpr:
      let s = decodeLiteralPiece(p.lit, isRaw, filename, line, col)
      if s.len > 0: result.add Expr(kind: ekStr, s: s)
      continue
    if p.conv.len notin [0, 1] or (p.conv.len == 1 and p.conv[0] notin "rsa"):
      raise newException(ParseError, filename & "(" & $line & ", " & $col &
        ") Error: invalid conversion character")
    let valueExpr = parseExprSource(p.expr, filename)
    var specExpr: Expr = nil
    if p.hasSpec:
      let specPieces = splitFBody(p.spec, filename, line, col)
      let subs = buildFStrPieces(specPieces, isRaw, filename, line, col)
      specExpr = Expr(kind: ekFStr, list: subs)
    result.add Expr(kind: ekFormatted, a: valueExpr, s: p.conv, b: specExpr)

proc buildFString(tok: Token; filename: string): Expr =
  let isRaw = 'r' in tok.prefix
  let pieces = splitFBody(tok.body, filename, tok.line, tok.col)
  let built = buildFStrPieces(pieces, isRaw, filename, tok.line, tok.col)
  Expr(kind: ekFStr, line: tok.line, col: tok.col, list: built)

# ---------------------------------------------------------------------------
# the parser

type Parser = object
  toks: seq[Token]
  pos: int
  filename: string

const augOps = ["+=", "-=", "*=", "/=", "//=", "%=", "**=", ">>=", "<<=",
  "&=", "|=", "^=", "@="]
const compOps = ["<", ">", "==", ">=", "<=", "!="]

# forward declarations: the grammar is mutually recursive top to bottom.
proc parseParams(p: var Parser): Arguments
proc parseLambdaParams(p: var Parser): Arguments
proc parseAtom(p: var Parser): Expr
proc parseStringConcat(p: var Parser): Expr
proc parseTrailers(p: var Parser; base: Expr; startLine, startCol: int): Expr
proc parseCallTrailer(p: var Parser; base: Expr): Expr
proc parseSubscriptTrailer(p: var Parser; base: Expr): Expr
proc parseSliceItem(p: var Parser): Expr
proc parseSubscriptBody(p: var Parser): Expr
proc parsePower(p: var Parser): Expr
proc parseFactor(p: var Parser): Expr
proc parseTerm(p: var Parser): Expr
proc parseArith(p: var Parser): Expr
proc parseShift(p: var Parser): Expr
proc parseBitAnd(p: var Parser): Expr
proc parseBitXor(p: var Parser): Expr
proc parseBitOr(p: var Parser): Expr
proc parseComparison(p: var Parser): Expr
proc parseNotTest(p: var Parser): Expr
proc parseAndTest(p: var Parser): Expr
proc parseOrTest(p: var Parser): Expr
proc parseLambda(p: var Parser): Expr
proc parseTest(p: var Parser): Expr
proc parseNamedExprTest(p: var Parser): Expr
proc parseYieldExpr(p: var Parser): Expr
proc parseTestOrStar(p: var Parser): Expr
proc parseCommaList(p: var Parser; stopOps: seq[string]): Expr
proc parseParenForm(p: var Parser): Expr
proc parseListForm(p: var Parser): Expr
proc parseDictOrSetForm(p: var Parser): Expr
proc parseCompFor(p: var Parser): seq[Comprehension]
proc parseForTarget(p: var Parser): Expr
proc parseForTargetPrimary(p: var Parser): Expr
proc parseForTargetListInner(p: var Parser): Expr
proc parseForTargets(p: var Parser): Expr
proc parseWithItem(p: var Parser): WithItem
proc parseDottedName(p: var Parser): string
proc parseImport(p: var Parser): Stmt
proc parseFromImport(p: var Parser): Stmt
proc parseSimpleStmt(p: var Parser): Stmt
proc parseExprStatement(p: var Parser; line, col: int): Stmt
proc parseSuite(p: var Parser): seq[Stmt]
proc parseStatementList(p: var Parser): seq[Stmt]
proc parseIf(p: var Parser): Stmt
proc parseElifOrElse(p: var Parser): seq[Stmt]
proc parseWhile(p: var Parser): Stmt
proc parseFor(p: var Parser): Stmt
proc parseExceptClause(p: var Parser): Handler
proc parseTry(p: var Parser): Stmt
proc parseWith(p: var Parser): Stmt
proc parseDecorated(p: var Parser): Stmt
proc parseFuncDef(p: var Parser; decorators: seq[Expr]): Stmt
proc parseClassDef(p: var Parser; decorators: seq[Expr]): Stmt

proc perr(p: Parser; msg: string): ref ParseError =
  let t = p.toks[p.pos]
  newException(ParseError, p.filename & "(" & $t.line & ", " & $t.col &
    ") Error: " & msg)

proc perrAt(p: Parser; line, col: int; msg: string): ref ParseError =
  newException(ParseError, p.filename & "(" & $line & ", " & $col &
    ") Error: " & msg)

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
  if p.cur.kind != tkName or p.cur.s in keywords:
    raise p.perr("expected a name")
  result = p.cur.s
  discard p.advance()

proc atSimpleStmtEnd(p: Parser): bool =
  p.cur.kind in {tkNewline, tkEnd, tkDedent} or p.isOp(";")

proc lastEndLine(stmts: seq[Stmt]): int = stmts[^1].endLine

# ---------------------------------------------------------------------------
# parameters

proc parseParams(p: var Parser): Arguments =
  result = Arguments()
  var collected: seq[Arg]
  var kwMode = false
  if p.isOp(")"): return result
  while true:
    if p.isOp("/"):
      discard p.advance()
      for a in collected: result.posonly.add a
      collected = @[]
    elif p.isOp("**"):
      discard p.advance()
      let line = p.cur.line
      let name = p.expectName()
      var ann: Expr = nil
      if p.isOp(":"):
        discard p.advance()
        ann = p.parseTest()
      result.kwarg = Arg(name: name, annotation: ann, line: line)
    elif p.isOp("*"):
      discard p.advance()
      if not (p.isOp(",") or p.isOp(")")):
        let line = p.cur.line
        let name = p.expectName()
        var ann: Expr = nil
        if p.isOp(":"):
          discard p.advance()
          ann = p.parseTest()
        result.vararg = Arg(name: name, annotation: ann, line: line)
      kwMode = true
    else:
      let line = p.cur.line
      let name = p.expectName()
      var ann: Expr = nil
      if p.isOp(":"):
        discard p.advance()
        ann = p.parseTest()
      var a = Arg(name: name, annotation: ann, line: line)
      if p.isOp("="):
        discard p.advance()
        a.default = p.parseTest()
      if kwMode: result.kwonly.add a else: collected.add a
    if p.isOp(","):
      discard p.advance()
      if p.isOp(")"): break
    else: break
  for a in collected: result.args.add a

proc parseLambdaParams(p: var Parser): Arguments =
  result = Arguments()
  var collected: seq[Arg]
  var kwMode = false
  while true:
    if p.isOp("/"):
      discard p.advance()
      for a in collected: result.posonly.add a
      collected = @[]
    elif p.isOp("**"):
      discard p.advance()
      let line = p.cur.line
      result.kwarg = Arg(name: p.expectName(), line: line)
    elif p.isOp("*"):
      discard p.advance()
      if not (p.isOp(",") or p.isOp(":")):
        let line = p.cur.line
        result.vararg = Arg(name: p.expectName(), line: line)
      kwMode = true
    else:
      let line = p.cur.line
      var a = Arg(name: p.expectName(), line: line)
      if p.isOp("="):
        discard p.advance()
        a.default = p.parseTest()
      if kwMode: result.kwonly.add a else: collected.add a
    if p.isOp(","):
      discard p.advance()
      if p.isOp(":"): break
    else: break
  for a in collected: result.args.add a

# ---------------------------------------------------------------------------
# atoms, trailers, operator precedence

proc parseStringConcat(p: var Parser): Expr =
  let first = p.cur
  var toks: seq[Token]
  while p.cur.kind == tkString:
    toks.add p.cur
    discard p.advance()
  var anyF, anyB, anyPlain = false
  for tk in toks:
    if 'f' in tk.prefix: anyF = true
    elif 'b' in tk.prefix: anyB = true
    else: anyPlain = true
  if anyB and (anyF or anyPlain):
    raise p.perrAt(first.line, first.col,
      "cannot mix bytes and non-bytes string literals")
  if anyB:
    var s = ""
    for tk in toks: s.add decodeStringToken(tk, p.filename).s
    return Expr(kind: ekBytes, line: first.line, col: first.col, s: s)
  if not anyF:
    var s = ""
    for tk in toks: s.add decodeStringToken(tk, p.filename).s
    return Expr(kind: ekStr, line: first.line, col: first.col, s: s)
  var pieces: seq[Expr]
  for tk in toks:
    if 'f' in tk.prefix:
      for e in buildFString(tk, p.filename).list: pieces.add e
    else:
      let s = decodeStringToken(tk, p.filename).s
      if s.len > 0: pieces.add Expr(kind: ekStr, s: s)
  var merged: seq[Expr]
  for e in pieces:
    if e.kind == ekStr and merged.len > 0 and merged[^1].kind == ekStr:
      merged[^1].s.add e.s
    else: merged.add e
  Expr(kind: ekFStr, line: first.line, col: first.col, list: merged)

proc parseParenForm(p: var Parser): Expr =
  let t = p.advance()  # (
  if p.isOp(")"):
    discard p.advance()
    return Expr(kind: ekTuple, line: t.line, col: t.col, list: @[])
  if p.isName("yield"):
    let y = p.parseYieldExpr()
    p.expectOp(")")
    return y
  let first = p.parseTestOrStar()
  if p.isName("for"):
    let gens = p.parseCompFor()
    p.expectOp(")")
    return Expr(kind: ekGenExp, line: t.line, col: t.col, a: first, gens: gens)
  if not p.isOp(","):
    p.expectOp(")")
    return first   # a parenthesized expression leaves no node
  var items = @[first]
  while p.isOp(","):
    discard p.advance()
    if p.isOp(")"): break
    items.add p.parseTestOrStar()
  p.expectOp(")")
  Expr(kind: ekTuple, line: t.line, col: t.col, list: items)

proc parseListForm(p: var Parser): Expr =
  let t = p.advance()  # [
  if p.isOp("]"):
    discard p.advance()
    return Expr(kind: ekList, line: t.line, col: t.col, list: @[])
  let first = p.parseTestOrStar()
  if p.isName("for"):
    let gens = p.parseCompFor()
    p.expectOp("]")
    return Expr(kind: ekListComp, line: t.line, col: t.col, a: first, gens: gens)
  var items = @[first]
  while p.isOp(","):
    discard p.advance()
    if p.isOp("]"): break
    items.add p.parseTestOrStar()
  p.expectOp("]")
  Expr(kind: ekList, line: t.line, col: t.col, list: items)

proc parseDictOrSetForm(p: var Parser): Expr =
  let t = p.advance()  # {
  if p.isOp("}"):
    discard p.advance()
    return Expr(kind: ekDict, line: t.line, col: t.col, list: @[], list2: @[])
  if p.isOp("**"):
    discard p.advance()
    var keys: seq[Expr] = @[nil]
    var values = @[p.parseOrTest()]
    while p.isOp(","):
      discard p.advance()
      if p.isOp("}"): break
      if p.isOp("**"):
        discard p.advance()
        keys.add nil
        values.add p.parseOrTest()
      else:
        let k = p.parseTest()
        p.expectOp(":")
        keys.add k
        values.add p.parseTest()
    p.expectOp("}")
    return Expr(kind: ekDict, line: t.line, col: t.col, list: keys, list2: values)
  let firstKeyOrItem = p.parseTestOrStar()
  if p.isOp(":"):
    discard p.advance()
    let firstVal = p.parseTest()
    if p.isName("for"):
      let gens = p.parseCompFor()
      p.expectOp("}")
      return Expr(kind: ekDictComp, line: t.line, col: t.col, a: firstKeyOrItem,
        b: firstVal, gens: gens)
    var keys = @[firstKeyOrItem]
    var values = @[firstVal]
    while p.isOp(","):
      discard p.advance()
      if p.isOp("}"): break
      if p.isOp("**"):
        discard p.advance()
        keys.add nil
        values.add p.parseOrTest()
      else:
        let k = p.parseTest()
        p.expectOp(":")
        keys.add k
        values.add p.parseTest()
    p.expectOp("}")
    return Expr(kind: ekDict, line: t.line, col: t.col, list: keys, list2: values)
  if p.isName("for"):
    let gens = p.parseCompFor()
    p.expectOp("}")
    return Expr(kind: ekSetComp, line: t.line, col: t.col, a: firstKeyOrItem,
      gens: gens)
  var items = @[firstKeyOrItem]
  while p.isOp(","):
    discard p.advance()
    if p.isOp("}"): break
    items.add p.parseTestOrStar()
  p.expectOp("}")
  Expr(kind: ekSet, line: t.line, col: t.col, list: items)

proc parseAtom(p: var Parser): Expr =
  let t = p.cur
  case t.kind
  of tkName:
    case t.s
    of "None", "True", "False":
      discard p.advance()
      return Expr(kind: ekConst, line: t.line, col: t.col, s: t.s)
    of "lambda": return p.parseLambda()
    of "yield": return p.parseYieldExpr()
    of "async", "await":
      raise p.perr("'" & t.s & "' is not supported")
    else:
      discard p.advance()
      return Expr(kind: ekName, line: t.line, col: t.col, s: t.s)
  of tkNumber:
    discard p.advance()
    return decodeNumber(t, p.filename)
  of tkString:
    return p.parseStringConcat()
  of tkOp:
    case t.s
    of "...":
      discard p.advance()
      return Expr(kind: ekConst, line: t.line, col: t.col, s: "...")
    of "(": return p.parseParenForm()
    of "[": return p.parseListForm()
    of "{": return p.parseDictOrSetForm()
    else: discard
  else: discard
  raise p.perr("unexpected token")

proc parseSliceItem(p: var Parser): Expr =
  let t = p.cur
  var lower, upper, step: Expr
  var isSlice = false
  if not (p.isOp(":") or p.isOp(",") or p.isOp("]")):
    lower = p.parseTest()
  if p.isOp(":"):
    isSlice = true
    discard p.advance()
    if not (p.isOp(":") or p.isOp(",") or p.isOp("]")):
      upper = p.parseTest()
    if p.isOp(":"):
      discard p.advance()
      if not (p.isOp(",") or p.isOp("]")):
        step = p.parseTest()
  if isSlice:
    Expr(kind: ekSlice, line: t.line, col: t.col, a: lower, b: upper, c: step)
  else:
    lower

proc parseSubscriptBody(p: var Parser): Expr =
  let t = p.cur
  var items = @[p.parseSliceItem()]
  var trailing = false
  while p.isOp(","):
    discard p.advance()
    if p.isOp("]"): trailing = true; break
    items.add p.parseSliceItem()
  if items.len == 1 and not trailing: items[0]
  else: Expr(kind: ekTuple, line: t.line, col: t.col, list: items)

proc parseSubscriptTrailer(p: var Parser; base: Expr): Expr =
  discard p.advance()  # [
  let idx = p.parseSubscriptBody()
  p.expectOp("]")
  Expr(kind: ekSubscript, line: base.line, col: base.col, a: base, b: idx)

proc parseCallTrailer(p: var Parser; base: Expr): Expr =
  let openTok = p.advance()  # (
  var args, kwvals: seq[Expr]
  var names: seq[string]
  if not p.isOp(")"):
    while true:
      if p.isOp("**"):
        discard p.advance()
        names.add ""
        kwvals.add p.parseTest()
      elif p.isOp("*"):
        let st = p.advance()
        args.add Expr(kind: ekStarred, line: st.line, col: st.col, a: p.parseTest())
      else:
        var handled = false
        if p.cur.kind == tkName and p.cur.s notin keywords and
            p.peek(1).kind == tkOp and p.peek(1).s == "=":
          let nameTok = p.advance()
          discard p.advance()
          names.add nameTok.s
          kwvals.add p.parseTest()
          handled = true
        if not handled:
          let v = p.parseNamedExprTest()
          if p.isName("for"):
            args.add Expr(kind: ekGenExp, line: openTok.line, col: openTok.col,
              a: v, gens: p.parseCompFor())
          else:
            args.add v
      if p.isOp(","):
        discard p.advance()
        if p.isOp(")"): break
      else: break
  p.expectOp(")")
  Expr(kind: ekCall, line: base.line, col: base.col, a: base, list: args,
    names: names, list2: kwvals)

proc parseTrailers(p: var Parser; base: Expr; startLine, startCol: int): Expr =
  ## `startLine`/`startCol` are the position of the first token of `base`'s
  ## own production -- the position of its opening `(` when `base` came
  ## from a parenthesized expression, since Python's ast gives a trailer
  ## chain built on top of one that position, not `base`'s own (the
  ## parenthesized expression "leaves no node", but is still the first
  ## token belonging to whatever uses it).
  result = base
  while true:
    if p.isOp("."):
      discard p.advance()
      let name = p.expectName()
      result = Expr(kind: ekAttr, line: startLine, col: startCol, a: result,
        s: name)
    elif p.isOp("("):
      result = p.parseCallTrailer(result)
      result.line = startLine
      result.col = startCol
    elif p.isOp("["):
      result = p.parseSubscriptTrailer(result)
      result.line = startLine
      result.col = startCol
    else: break

proc parsePower(p: var Parser): Expr =
  let t = p.cur
  let base = p.parseAtom()
  result = p.parseTrailers(base, t.line, t.col)
  if p.isOp("**"):
    discard p.advance()
    result = Expr(kind: ekBin, line: t.line, col: t.col, s: "**", a: result,
      b: p.parseFactor())

proc parseFactor(p: var Parser): Expr =
  if p.isOp("+") or p.isOp("-") or p.isOp("~"):
    let t = p.advance()
    Expr(kind: ekUnary, line: t.line, col: t.col, s: t.s, a: p.parseFactor())
  else: p.parsePower()

proc parseTerm(p: var Parser): Expr =
  let t = p.cur
  result = p.parseFactor()
  while p.isOp("*") or p.isOp("/") or p.isOp("//") or p.isOp("%") or p.isOp("@"):
    let op = p.advance()
    result = Expr(kind: ekBin, line: t.line, col: t.col, s: op.s, a: result,
      b: p.parseFactor())

proc parseArith(p: var Parser): Expr =
  let t = p.cur
  result = p.parseTerm()
  while p.isOp("+") or p.isOp("-"):
    let op = p.advance()
    result = Expr(kind: ekBin, line: t.line, col: t.col, s: op.s, a: result,
      b: p.parseTerm())

proc parseShift(p: var Parser): Expr =
  let t = p.cur
  result = p.parseArith()
  while p.isOp("<<") or p.isOp(">>"):
    let op = p.advance()
    result = Expr(kind: ekBin, line: t.line, col: t.col, s: op.s, a: result,
      b: p.parseArith())

proc parseBitAnd(p: var Parser): Expr =
  let t = p.cur
  result = p.parseShift()
  while p.isOp("&"):
    discard p.advance()
    result = Expr(kind: ekBin, line: t.line, col: t.col, s: "&", a: result,
      b: p.parseShift())

proc parseBitXor(p: var Parser): Expr =
  let t = p.cur
  result = p.parseBitAnd()
  while p.isOp("^"):
    discard p.advance()
    result = Expr(kind: ekBin, line: t.line, col: t.col, s: "^", a: result,
      b: p.parseBitAnd())

proc parseBitOr(p: var Parser): Expr =
  let t = p.cur
  result = p.parseBitXor()
  while p.isOp("|"):
    discard p.advance()
    result = Expr(kind: ekBin, line: t.line, col: t.col, s: "|", a: result,
      b: p.parseBitXor())

proc parseComparison(p: var Parser): Expr =
  let t = p.cur
  let first = p.parseBitOr()
  var ops: seq[string]
  var rest: seq[Expr]
  while true:
    if p.cur.kind == tkOp and p.cur.s in compOps:
      ops.add p.advance().s
      rest.add p.parseBitOr()
    elif p.isName("in"):
      discard p.advance()
      ops.add "in"
      rest.add p.parseBitOr()
    elif p.isName("not") and p.peek(1).kind == tkName and p.peek(1).s == "in":
      discard p.advance(); discard p.advance()
      ops.add "not in"
      rest.add p.parseBitOr()
    elif p.isName("is"):
      discard p.advance()
      if p.isName("not"):
        discard p.advance()
        ops.add "is not"
      else:
        ops.add "is"
      rest.add p.parseBitOr()
    else: break
  if ops.len == 0: first
  else: Expr(kind: ekCompare, line: t.line, col: t.col, a: first, names: ops,
    list: rest)

proc parseNotTest(p: var Parser): Expr =
  if p.isName("not"):
    let t = p.advance()
    Expr(kind: ekUnary, line: t.line, col: t.col, s: "not", a: p.parseNotTest())
  else: p.parseComparison()

proc parseAndTest(p: var Parser): Expr =
  let t = p.cur
  var operands = @[p.parseNotTest()]
  while p.isName("and"):
    discard p.advance()
    operands.add p.parseNotTest()
  if operands.len == 1: operands[0]
  else: Expr(kind: ekBoolOp, line: t.line, col: t.col, s: "and", list: operands)

proc parseOrTest(p: var Parser): Expr =
  let t = p.cur
  var operands = @[p.parseAndTest()]
  while p.isName("or"):
    discard p.advance()
    operands.add p.parseAndTest()
  if operands.len == 1: operands[0]
  else: Expr(kind: ekBoolOp, line: t.line, col: t.col, s: "or", list: operands)

proc parseLambda(p: var Parser): Expr =
  let t = p.advance()  # lambda
  var args = Arguments()
  if not p.isOp(":"): args = p.parseLambdaParams()
  p.expectOp(":")
  Expr(kind: ekLambda, line: t.line, col: t.col, args: args, a: p.parseTest())

proc parseTest(p: var Parser): Expr =
  if p.isName("lambda"): return p.parseLambda()
  let t = p.cur
  let e = p.parseOrTest()
  if p.isName("if"):
    discard p.advance()
    let cond = p.parseOrTest()
    p.expectKw("else")
    return Expr(kind: ekIfExp, line: t.line, col: t.col, a: cond, b: e,
      c: p.parseTest())
  e

proc parseNamedExprTest(p: var Parser): Expr =
  if p.cur.kind == tkName and p.cur.s notin keywords and
      p.peek(1).kind == tkOp and p.peek(1).s == ":=":
    let nameTok = p.advance()
    discard p.advance()  # :=
    let target = Expr(kind: ekName, line: nameTok.line, col: nameTok.col,
      s: nameTok.s)
    Expr(kind: ekNamedExpr, line: nameTok.line, col: nameTok.col, a: target,
      b: p.parseTest())
  else: p.parseTest()

proc parseYieldExpr(p: var Parser): Expr =
  let t = p.advance()  # yield
  if p.isName("from"):
    discard p.advance()
    return Expr(kind: ekYieldFrom, line: t.line, col: t.col, a: p.parseTest())
  if p.atSimpleStmtEnd() or p.isOp(")") or p.isOp("]") or p.isOp("}") or
      p.isOp("=") or p.isOp(":"):
    return Expr(kind: ekYield, line: t.line, col: t.col, a: nil)
  Expr(kind: ekYield, line: t.line, col: t.col, a: p.parseCommaList(@[]))

proc parseTestOrStar(p: var Parser): Expr =
  if p.isOp("*"):
    let t = p.advance()
    Expr(kind: ekStarred, line: t.line, col: t.col, a: p.parseOrTest())
  else: p.parseNamedExprTest()

proc parseCommaList(p: var Parser; stopOps: seq[string]): Expr =
  let t = p.cur
  let first = p.parseTestOrStar()
  if not p.isOp(","): return first
  var items = @[first]
  while p.isOp(","):
    discard p.advance()
    if p.atSimpleStmtEnd() or (p.cur.kind == tkOp and p.cur.s in stopOps) or
        p.isOp(")") or p.isOp("]") or p.isOp("}") or p.isName("in"):
      break
    items.add p.parseTestOrStar()
  Expr(kind: ekTuple, line: t.line, col: t.col, list: items)

# ---------------------------------------------------------------------------
# comprehensions and restricted "target" expressions
#
# A `for` target cannot be parsed with the general expression grammar: the
# keyword `in` that follows it would otherwise be swallowed by `in`/`not in`
# comparison parsing. Targets are restricted to names, attributes,
# subscripts, and (possibly nested, possibly starred) tuples/lists of those.

proc parseForTargetPrimary(p: var Parser): Expr =
  if p.isOp("("):
    let t = p.advance()
    if p.isOp(")"):
      discard p.advance()
      return Expr(kind: ekTuple, line: t.line, col: t.col, list: @[])
    var inner = p.parseForTargetListInner()
    p.expectOp(")")
    if inner.kind == ekTuple:
      # a genuinely new tuple node starts at the paren, unlike a single
      # parenthesized target, which keeps its own position
      inner.line = t.line
      inner.col = t.col
    return inner
  if p.isOp("["):
    let t = p.advance()
    var items: seq[Expr]
    if not p.isOp("]"):
      items.add p.parseForTarget()
      while p.isOp(","):
        discard p.advance()
        if p.isOp("]"): break
        items.add p.parseForTarget()
    p.expectOp("]")
    return Expr(kind: ekList, line: t.line, col: t.col, list: items)
  let start = p.cur
  let base = p.parseAtom()
  p.parseTrailers(base, start.line, start.col)

proc parseForTarget(p: var Parser): Expr =
  if p.isOp("*"):
    let t = p.advance()
    Expr(kind: ekStarred, line: t.line, col: t.col, a: p.parseForTargetPrimary())
  else: p.parseForTargetPrimary()

proc parseForTargetListInner(p: var Parser): Expr =
  let t = p.cur
  let first = p.parseForTarget()
  if not p.isOp(","): return first
  var items = @[first]
  while p.isOp(","):
    discard p.advance()
    if p.isOp(")"): break
    items.add p.parseForTarget()
  Expr(kind: ekTuple, line: t.line, col: t.col, list: items)

proc parseForTargets(p: var Parser): Expr =
  let t = p.cur
  let first = p.parseForTarget()
  if not p.isOp(","): return first
  var items = @[first]
  while p.isOp(","):
    discard p.advance()
    if p.isName("in"): break
    items.add p.parseForTarget()
  Expr(kind: ekTuple, line: t.line, col: t.col, list: items)

proc parseCompFor(p: var Parser): seq[Comprehension] =
  while p.isName("for"):
    discard p.advance()
    let target = p.parseForTargets()
    p.expectKw("in")
    let iter = p.parseOrTest()
    var ifs: seq[Expr]
    while p.isName("if"):
      discard p.advance()
      ifs.add p.parseOrTest()
    result.add Comprehension(target: target, iter: iter, ifs: ifs)

# ---------------------------------------------------------------------------
# statements

proc parseDottedName(p: var Parser): string =
  result = p.expectName()
  while p.isOp("."):
    discard p.advance()
    result.add "." & p.expectName()

proc parseWithItem(p: var Parser): WithItem =
  let ctx = p.parseTest()
  var vars: Expr = nil
  if p.isName("as"):
    discard p.advance()
    vars = p.parseForTargetPrimary()
  WithItem(ctx: ctx, vars: vars)

proc parseImport(p: var Parser): Stmt =
  let t = p.advance()  # import
  var aliases: seq[Alias]
  while true:
    let name = p.parseDottedName()
    var asname = ""
    if p.isName("as"):
      discard p.advance()
      asname = p.expectName()
    aliases.add Alias(name: name, asname: asname)
    if p.isOp(","): discard p.advance()
    else: break
  Stmt(kind: skImport, line: t.line, col: t.col, aliases: aliases,
    endLine: p.toks[p.pos - 1].endLine)

proc parseFromImport(p: var Parser): Stmt =
  let t = p.advance()  # from
  var level = 0
  while p.isOp(".") or p.isOp("..."):
    level += (if p.cur.s == "...": 3 else: 1)
    discard p.advance()
  var module = ""
  if not p.isName("import"): module = p.parseDottedName()
  p.expectKw("import")
  var aliases: seq[Alias]
  if p.isOp("*"):
    discard p.advance()
    aliases.add Alias(name: "*", asname: "")
  else:
    var paren = false
    if p.isOp("("):
      paren = true
      discard p.advance()
    while true:
      let name = p.expectName()
      var asname = ""
      if p.isName("as"):
        discard p.advance()
        asname = p.expectName()
      aliases.add Alias(name: name, asname: asname)
      if p.isOp(","):
        discard p.advance()
        if paren and p.isOp(")"): break
      else: break
    if paren: p.expectOp(")")
  Stmt(kind: skImportFrom, line: t.line, col: t.col, module: module,
    level: level, aliases: aliases, endLine: p.toks[p.pos - 1].endLine)

proc parseExprStatement(p: var Parser; line, col: int): Stmt =
  let first = p.parseCommaList(@["=", ":"])
  if p.isOp(":"):
    discard p.advance()
    let ann = p.parseTest()
    var value: Expr = nil
    if p.isOp("="):
      discard p.advance()
      value = if p.isName("yield"): p.parseYieldExpr() else: p.parseCommaList(@[])
    return Stmt(kind: skAnnAssign, line: line, col: col, target: first,
      annotation: ann, value: value)
  if p.isOp("="):
    var targets = @[first]
    var value: Expr
    while p.isOp("="):
      discard p.advance()
      let v = if p.isName("yield"): p.parseYieldExpr() else: p.parseCommaList(@["="])
      if p.isOp("="): targets.add v
      else: value = v
    return Stmt(kind: skAssign, line: line, col: col, targets: targets, value: value)
  if p.cur.kind == tkOp and p.cur.s in augOps:
    let opTok = p.advance()
    let v = if p.isName("yield"): p.parseYieldExpr() else: p.parseCommaList(@[])
    return Stmt(kind: skAugAssign, line: line, col: col, target: first,
      op: opTok.s[0 ..< opTok.s.len - 1], value: v)
  Stmt(kind: skExpr, line: line, col: col, value: first)

proc parseSimpleStmt(p: var Parser): Stmt =
  let t = p.cur
  if p.isName("pass"):
    discard p.advance()
    return Stmt(kind: skPass, line: t.line, col: t.col)
  if p.isName("break"):
    discard p.advance()
    return Stmt(kind: skBreak, line: t.line, col: t.col)
  if p.isName("continue"):
    discard p.advance()
    return Stmt(kind: skContinue, line: t.line, col: t.col)
  if p.isName("return"):
    discard p.advance()
    var v: Expr = nil
    if not p.atSimpleStmtEnd():
      v = if p.isName("yield"): p.parseYieldExpr() else: p.parseCommaList(@[])
    return Stmt(kind: skReturn, line: t.line, col: t.col, value: v)
  if p.isName("del"):
    discard p.advance()
    var targets = @[p.parseOrTest()]
    while p.isOp(","):
      discard p.advance()
      if p.atSimpleStmtEnd(): break
      targets.add p.parseOrTest()
    return Stmt(kind: skDelete, line: t.line, col: t.col, targets: targets)
  if p.isName("assert"):
    discard p.advance()
    let test = p.parseTest()
    var msg: Expr = nil
    if p.isOp(","):
      discard p.advance()
      msg = p.parseTest()
    return Stmt(kind: skAssert, line: t.line, col: t.col, test: test, value: msg)
  if p.isName("raise"):
    discard p.advance()
    var v, cause: Expr
    if not p.atSimpleStmtEnd():
      v = p.parseTest()
      if p.isName("from"):
        discard p.advance()
        cause = p.parseTest()
    return Stmt(kind: skRaise, line: t.line, col: t.col, value: v, cause: cause)
  if p.isName("global") or p.isName("nonlocal"):
    let isGlobal = p.cur.s == "global"
    discard p.advance()
    var names = @[p.expectName()]
    while p.isOp(","):
      discard p.advance()
      names.add p.expectName()
    return Stmt(kind: (if isGlobal: skGlobal else: skNonlocal), line: t.line,
      col: t.col, names: names)
  if p.isName("import"): return p.parseImport()
  if p.isName("from"): return p.parseFromImport()
  if p.isName("async") or p.isName("await"):
    raise p.perr("'" & t.s & "' is not supported")
  p.parseExprStatement(t.line, t.col)

proc parseSuite(p: var Parser): seq[Stmt] =
  if p.cur.kind == tkNewline:
    discard p.advance()
    if p.cur.kind != tkIndent: raise p.perr("expected an indented block")
    discard p.advance()
    while p.cur.kind notin {tkDedent, tkEnd}:
      result.add p.parseStatementList()
    if p.cur.kind != tkDedent: raise p.perr("expected a dedent")
    discard p.advance()
  else:
    var s = p.parseSimpleStmt()
    s.endLine = p.toks[p.pos - 1].endLine
    result.add s
    while p.isOp(";"):
      discard p.advance()
      if p.cur.kind in {tkNewline, tkEnd}: break
      var s2 = p.parseSimpleStmt()
      s2.endLine = p.toks[p.pos - 1].endLine
      result.add s2
    if p.cur.kind == tkNewline: discard p.advance()

proc parseElifOrElse(p: var Parser): seq[Stmt] =
  if p.isName("elif"):
    let t = p.advance()
    let test = p.parseNamedExprTest()
    p.expectOp(":")
    let body = p.parseSuite()
    let orelse = p.parseElifOrElse()
    var s = Stmt(kind: skIf, line: t.line, col: t.col, test: test, body: body,
      orelse: orelse)
    s.endLine = if orelse.len > 0: lastEndLine(orelse) else: lastEndLine(body)
    return @[s]
  elif p.isName("else"):
    discard p.advance()
    p.expectOp(":")
    return p.parseSuite()
  else: return @[]

proc parseIf(p: var Parser): Stmt =
  let t = p.advance()  # if
  let test = p.parseNamedExprTest()
  p.expectOp(":")
  let body = p.parseSuite()
  let orelse = p.parseElifOrElse()
  result = Stmt(kind: skIf, line: t.line, col: t.col, test: test, body: body,
    orelse: orelse)
  result.endLine = if orelse.len > 0: lastEndLine(orelse) else: lastEndLine(body)

proc parseWhile(p: var Parser): Stmt =
  let t = p.advance()
  let test = p.parseNamedExprTest()
  p.expectOp(":")
  let body = p.parseSuite()
  var orelse: seq[Stmt]
  if p.isName("else"):
    discard p.advance()
    p.expectOp(":")
    orelse = p.parseSuite()
  result = Stmt(kind: skWhile, line: t.line, col: t.col, test: test, body: body,
    orelse: orelse)
  result.endLine = if orelse.len > 0: lastEndLine(orelse) else: lastEndLine(body)

proc parseFor(p: var Parser): Stmt =
  let t = p.advance()  # for
  let target = p.parseForTargets()
  p.expectKw("in")
  let iter = p.parseCommaList(@[])
  p.expectOp(":")
  let body = p.parseSuite()
  var orelse: seq[Stmt]
  if p.isName("else"):
    discard p.advance()
    p.expectOp(":")
    orelse = p.parseSuite()
  result = Stmt(kind: skFor, line: t.line, col: t.col, target: target, iter: iter,
    body: body, orelse: orelse)
  result.endLine = if orelse.len > 0: lastEndLine(orelse) else: lastEndLine(body)

proc parseExceptClause(p: var Parser): Handler =
  let t = p.advance()  # except
  if p.isOp("*"): raise p.perr("'except*' is not supported")
  var typ: Expr = nil
  var name = ""
  if not p.isOp(":"):
    typ = p.parseTest()
    if p.isName("as"):
      discard p.advance()
      name = p.expectName()
  p.expectOp(":")
  Handler(typ: typ, name: name, body: p.parseSuite(), line: t.line)

proc parseTry(p: var Parser): Stmt =
  let t = p.advance()
  p.expectOp(":")
  let body = p.parseSuite()
  var handlers: seq[Handler]
  while p.isName("except"): handlers.add p.parseExceptClause()
  var orelse: seq[Stmt]
  if p.isName("else"):
    discard p.advance()
    p.expectOp(":")
    orelse = p.parseSuite()
  var finalbody: seq[Stmt]
  if p.isName("finally"):
    discard p.advance()
    p.expectOp(":")
    finalbody = p.parseSuite()
  result = Stmt(kind: skTry, line: t.line, col: t.col, body: body,
    handlers: handlers, orelse: orelse, finalbody: finalbody)
  result.endLine =
    if finalbody.len > 0: lastEndLine(finalbody)
    elif orelse.len > 0: lastEndLine(orelse)
    elif handlers.len > 0: lastEndLine(handlers[^1].body)
    else: lastEndLine(body)

proc parseWith(p: var Parser): Stmt =
  let t = p.advance()
  var items = @[p.parseWithItem()]
  while p.isOp(","):
    discard p.advance()
    items.add p.parseWithItem()
  p.expectOp(":")
  let body = p.parseSuite()
  result = Stmt(kind: skWith, line: t.line, col: t.col, items: items, body: body)
  result.endLine = lastEndLine(body)

proc parseFuncDef(p: var Parser; decorators: seq[Expr]): Stmt =
  let t = p.advance()  # def
  let name = p.expectName()
  p.expectOp("(")
  let args = p.parseParams()
  p.expectOp(")")
  var returns: Expr = nil
  if p.isOp("->"):
    discard p.advance()
    returns = p.parseTest()
  p.expectOp(":")
  let body = p.parseSuite()
  result = Stmt(kind: skFuncDef, line: t.line, col: t.col, name: name, args: args,
    body: body, decorators: decorators, returns: returns)
  result.endLine = lastEndLine(body)

proc parseClassDef(p: var Parser; decorators: seq[Expr]): Stmt =
  let t = p.advance()  # class
  let name = p.expectName()
  var bases: seq[Expr]
  var kwnames: seq[string]
  var kwvalues: seq[Expr]
  if p.isOp("("):
    discard p.advance()
    if not p.isOp(")"):
      while true:
        if p.cur.kind == tkName and p.cur.s notin keywords and
            p.peek(1).kind == tkOp and p.peek(1).s == "=":
          let nameTok = p.advance()
          discard p.advance()
          kwnames.add nameTok.s
          kwvalues.add p.parseTest()
        elif p.isOp("**"):
          discard p.advance()
          kwnames.add ""
          kwvalues.add p.parseTest()
        else:
          bases.add p.parseTest()
        if p.isOp(","):
          discard p.advance()
          if p.isOp(")"): break
        else: break
    p.expectOp(")")
  p.expectOp(":")
  let body = p.parseSuite()
  result = Stmt(kind: skClassDef, line: t.line, col: t.col, name: name,
    bases: bases, keywords: kwnames, kwvalues: kwvalues, body: body,
    decorators: decorators)
  result.endLine = lastEndLine(body)

proc parseDecorated(p: var Parser): Stmt =
  var decorators: seq[Expr]
  while p.isOp("@"):
    discard p.advance()
    decorators.add p.parseNamedExprTest()
    if p.cur.kind == tkNewline: discard p.advance()
  if p.isName("def"): return p.parseFuncDef(decorators)
  if p.isName("class"): return p.parseClassDef(decorators)
  raise p.perr("expected a function or class definition after a decorator")

proc parseStatementList(p: var Parser): seq[Stmt] =
  if p.isOp("@") or p.isName("if") or p.isName("while") or p.isName("for") or
      p.isName("try") or p.isName("with") or p.isName("def") or
      p.isName("class"):
    let s =
      if p.isOp("@"): p.parseDecorated()
      elif p.isName("if"): p.parseIf()
      elif p.isName("while"): p.parseWhile()
      elif p.isName("for"): p.parseFor()
      elif p.isName("try"): p.parseTry()
      elif p.isName("with"): p.parseWith()
      elif p.isName("def"): p.parseFuncDef(@[])
      else: p.parseClassDef(@[])
    return @[s]
  if p.isName("async"):
    raise p.perr("'async' is not supported")
  var s = p.parseSimpleStmt()
  s.endLine = p.toks[p.pos - 1].endLine
  result.add s
  while p.isOp(";"):
    discard p.advance()
    if p.cur.kind in {tkNewline, tkEnd, tkDedent}: break
    var s2 = p.parseSimpleStmt()
    s2.endLine = p.toks[p.pos - 1].endLine
    result.add s2
  if p.cur.kind == tkNewline: discard p.advance()

# ---------------------------------------------------------------------------
# entry point

proc parseExprSource(text: string; filename: string): Expr =
  ## Parses an isolated expression, such as the inside of an f-string's
  ## `{...}`. Positions inside an f-string are omitted from both dumps, so
  ## the tokens built here keep whatever line/col `tokenize` assigns them
  ## (meaningless on their own, but never inspected).
  var toks = tokenize(text, filename)
  var p = Parser(toks: toks, pos: 0, filename: filename)
  if p.cur.kind == tkIndent or p.cur.kind == tkDedent:
    raise p.perr("unexpected indentation in f-string expression")
  result = p.parseCommaList(@[])
  if p.cur.kind notin {tkNewline, tkEnd}:
    raise p.perr("unexpected token in f-string expression")

proc parsePython*(src: string; filename = "<py>"): Module =
  ## Parses a `.py` file written by the translator into the tree `pyast.nim`
  ## declares, following the shapes of Python's own `ast` module.
  let toks = tokenize(src, filename)
  var p = Parser(toks: toks, pos: 0, filename: filename)
  var body: seq[Stmt]
  while p.cur.kind != tkEnd:
    if p.cur.kind == tkNewline:
      discard p.advance()
      continue
    body.add p.parseStatementList()
  Module(body: body)

# ---------------------------------------------------------------------------
# dump: a canonical textual rendering, used to diff against Python's `ast`
# in tests. Positions inside an f-string (where Python's own positions are
# impractical to match exactly) are omitted from both dumps.

proc escDump(s: string): string =
  ## A byte-exact, pure-ASCII rendering of a string's (or bytes') content,
  ## so the dump never depends on how a terminal or diff tool treats bytes
  ## above 0x7e: every one of those is `\xHH`, matched byte for byte by
  ## `pydump.py`.
  result.add '"'
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    else:
      if ord(c) in 0x20 .. 0x7e: result.add c
      else: result.add "\\x" & toHex(ord(c), 2).toLowerAscii
  result.add '"'

proc showExpr(e: Expr; inFStr: bool): string
proc showArguments(a: Arguments; inFStr: bool): string
proc showComprehension(c: Comprehension; inFStr: bool): string

proc showArg(a: Arg; inFStr: bool): string =
  if a == nil: return "nil"
  result = "(Arg " & a.name
  if a.annotation != nil: result.add " ann=" & showExpr(a.annotation, inFStr)
  if a.default != nil: result.add " default=" & showExpr(a.default, inFStr)
  result.add ")"

proc showArguments(a: Arguments; inFStr: bool): string =
  if a == nil: return "(Args)"
  "(Args posonly=(" & a.posonly.mapIt(showArg(it, inFStr)).join(" ") &
    ") args=(" & a.args.mapIt(showArg(it, inFStr)).join(" ") &
    ") kwonly=(" & a.kwonly.mapIt(showArg(it, inFStr)).join(" ") &
    ") vararg=" & showArg(a.vararg, inFStr) &
    " kwarg=" & showArg(a.kwarg, inFStr) & ")"

proc showComprehension(c: Comprehension; inFStr: bool): string =
  "(For " & showExpr(c.target, inFStr) & " in " & showExpr(c.iter, inFStr) &
    " ifs=(" & c.ifs.mapIt(showExpr(it, inFStr)).join(" ") & "))"

proc showExpr(e: Expr; inFStr: bool): string =
  if e == nil: return "nil"
  let pos = if inFStr: "" else: "@" & $e.line & ":" & $e.col & " "
  case e.kind
  of ekName: "(Name " & pos & e.s & ")"
  of ekInt: "(Int " & pos & e.s & ")"
  of ekFloat: "(Float " & pos & e.s & ")"
  of ekStr: "(Str " & pos & escDump(e.s) & ")"
  of ekBytes: "(Bytes " & pos & escDump(e.s) & ")"
  of ekConst: "(Const " & pos & e.s & ")"
  of ekFStr:
    "(FStr " & pos & e.list.mapIt(showExpr(it, true)).join(" ") & ")"
  of ekFormatted:
    "(Formatted " & showExpr(e.a, true) & " conv=" & e.s & " spec=" &
      showExpr(e.b, true) & ")"
  of ekTuple:
    "(Tuple " & pos & e.list.mapIt(showExpr(it, inFStr)).join(" ") & ")"
  of ekList:
    "(List " & pos & e.list.mapIt(showExpr(it, inFStr)).join(" ") & ")"
  of ekSet:
    "(Set " & pos & e.list.mapIt(showExpr(it, inFStr)).join(" ") & ")"
  of ekDict:
    var parts: seq[string]
    for i in 0 ..< e.list.len:
      parts.add "(" & showExpr(e.list[i], inFStr) & " " &
        showExpr(e.list2[i], inFStr) & ")"
    "(Dict " & pos & parts.join(" ") & ")"
  of ekAttr:
    "(Attr " & pos & showExpr(e.a, inFStr) & " " & e.s & ")"
  of ekSubscript:
    "(Subscript " & pos & showExpr(e.a, inFStr) & " " & showExpr(e.b, inFStr) & ")"
  of ekSlice:
    "(Slice " & pos & showExpr(e.a, inFStr) & " " & showExpr(e.b, inFStr) &
      " " & showExpr(e.c, inFStr) & ")"
  of ekCall:
    var kw: seq[string]
    for i in 0 ..< e.names.len:
      kw.add (if e.names[i].len > 0: e.names[i] & "=" else: "**=") &
        showExpr(e.list2[i], inFStr)
    "(Call " & pos & showExpr(e.a, inFStr) & " args=(" &
      e.list.mapIt(showExpr(it, inFStr)).join(" ") & ") kw=(" &
      kw.join(" ") & "))"
  of ekUnary:
    "(Unary " & pos & e.s & " " & showExpr(e.a, inFStr) & ")"
  of ekBin:
    "(Bin " & pos & e.s & " " & showExpr(e.a, inFStr) & " " &
      showExpr(e.b, inFStr) & ")"
  of ekBoolOp:
    "(BoolOp " & pos & e.s & " " & e.list.mapIt(showExpr(it, inFStr)).join(" ") & ")"
  of ekCompare:
    var parts = @[showExpr(e.a, inFStr)]
    for i in 0 ..< e.names.len:
      parts.add e.names[i]
      parts.add showExpr(e.list[i], inFStr)
    "(Compare " & pos & parts.join(" ") & ")"
  of ekIfExp:
    "(IfExp " & pos & showExpr(e.a, inFStr) & " " & showExpr(e.b, inFStr) &
      " " & showExpr(e.c, inFStr) & ")"
  of ekLambda:
    "(Lambda " & pos & showArguments(e.args, inFStr) & " " &
      showExpr(e.a, inFStr) & ")"
  of ekListComp:
    "(ListComp " & pos & showExpr(e.a, inFStr) & " (" &
      e.gens.mapIt(showComprehension(it, inFStr)).join(" ") & "))"
  of ekSetComp:
    "(SetComp " & pos & showExpr(e.a, inFStr) & " (" &
      e.gens.mapIt(showComprehension(it, inFStr)).join(" ") & "))"
  of ekGenExp:
    "(GenExp " & pos & showExpr(e.a, inFStr) & " (" &
      e.gens.mapIt(showComprehension(it, inFStr)).join(" ") & "))"
  of ekDictComp:
    "(DictComp " & pos & showExpr(e.a, inFStr) & " " & showExpr(e.b, inFStr) &
      " (" & e.gens.mapIt(showComprehension(it, inFStr)).join(" ") & "))"
  of ekStarred:
    "(Starred " & pos & showExpr(e.a, inFStr) & ")"
  of ekNamedExpr:
    "(NamedExpr " & pos & showExpr(e.a, inFStr) & " " & showExpr(e.b, inFStr) & ")"
  of ekYield:
    "(Yield " & pos & showExpr(e.a, inFStr) & ")"
  of ekYieldFrom:
    "(YieldFrom " & pos & showExpr(e.a, inFStr) & ")"

proc indent(n: int): string = "  ".repeat(n)

proc showStmt(s: Stmt; level: int): seq[string]

proc showBlock(label: string; stmts: seq[Stmt]; level: int): seq[string] =
  result.add indent(level) & label & ":"
  for st in stmts: result.add showStmt(st, level + 1)

proc showStmt(s: Stmt; level: int): seq[string] =
  let pos = "@" & $s.line & ":" & $s.col & ".." & $s.endLine & " "
  let head = indent(level)
  case s.kind
  of skExpr:
    result.add head & "(Expr " & pos & showExpr(s.value, false) & ")"
  of skAssign:
    result.add head & "(Assign " & pos & "targets=(" &
      s.targets.mapIt(showExpr(it, false)).join(" ") & ") value=" &
      showExpr(s.value, false) & ")"
  of skAugAssign:
    result.add head & "(AugAssign " & pos & s.op & " target=" &
      showExpr(s.target, false) & " value=" & showExpr(s.value, false) & ")"
  of skAnnAssign:
    result.add head & "(AnnAssign " & pos & "target=" &
      showExpr(s.target, false) & " ann=" & showExpr(s.annotation, false) &
      " value=" & showExpr(s.value, false) & ")"
  of skReturn:
    result.add head & "(Return " & pos & showExpr(s.value, false) & ")"
  of skDelete:
    result.add head & "(Delete " & pos &
      s.targets.mapIt(showExpr(it, false)).join(" ") & ")"
  of skPass: result.add head & "(Pass " & pos & ")"
  of skBreak: result.add head & "(Break " & pos & ")"
  of skContinue: result.add head & "(Continue " & pos & ")"
  of skIf:
    result.add head & "(If " & pos & "test=" & showExpr(s.test, false) & ")"
    result.add showBlock("body", s.body, level + 1)
    if s.orelse.len > 0: result.add showBlock("orelse", s.orelse, level + 1)
  of skWhile:
    result.add head & "(While " & pos & "test=" & showExpr(s.test, false) & ")"
    result.add showBlock("body", s.body, level + 1)
    if s.orelse.len > 0: result.add showBlock("orelse", s.orelse, level + 1)
  of skFor:
    result.add head & "(For " & pos & "target=" & showExpr(s.target, false) &
      " iter=" & showExpr(s.iter, false) & ")"
    result.add showBlock("body", s.body, level + 1)
    if s.orelse.len > 0: result.add showBlock("orelse", s.orelse, level + 1)
  of skTry:
    result.add head & "(Try " & pos & ")"
    result.add showBlock("body", s.body, level + 1)
    for h in s.handlers:
      var hdr = indent(level + 1) & "except @" & $h.line & ":"
      if h.typ != nil: hdr.add " typ=" & showExpr(h.typ, false)
      if h.name.len > 0: hdr.add " as " & h.name
      result.add hdr
      for st in h.body: result.add showStmt(st, level + 2)
    if s.orelse.len > 0: result.add showBlock("orelse", s.orelse, level + 1)
    if s.finalbody.len > 0: result.add showBlock("finally", s.finalbody, level + 1)
  of skWith:
    result.add head & "(With " & pos & ")"
    for it in s.items:
      var hdr = indent(level + 1) & "item ctx=" & showExpr(it.ctx, false)
      if it.vars != nil: hdr.add " as " & showExpr(it.vars, false)
      result.add hdr
    result.add showBlock("body", s.body, level + 1)
  of skRaise:
    result.add head & "(Raise " & pos & "value=" & showExpr(s.value, false) &
      " cause=" & showExpr(s.cause, false) & ")"
  of skAssert:
    result.add head & "(Assert " & pos & "test=" & showExpr(s.test, false) &
      " msg=" & showExpr(s.value, false) & ")"
  of skImport:
    result.add head & "(Import " & pos &
      s.aliases.mapIt(it.name & (if it.asname.len > 0: " as " & it.asname
                                  else: "")).join(", ") & ")"
  of skImportFrom:
    result.add head & "(ImportFrom " & pos & "module=" & s.module &
      " level=" & $s.level & " " &
      s.aliases.mapIt(it.name & (if it.asname.len > 0: " as " & it.asname
                                  else: "")).join(", ") & ")"
  of skGlobal:
    result.add head & "(Global " & pos & s.names.join(", ") & ")"
  of skNonlocal:
    result.add head & "(Nonlocal " & pos & s.names.join(", ") & ")"
  of skFuncDef:
    var hdr = head & "(FuncDef " & pos & s.name & " args=" &
      showArguments(s.args, false)
    if s.returns != nil: hdr.add " returns=" & showExpr(s.returns, false)
    if s.decorators.len > 0:
      hdr.add " decorators=(" & s.decorators.mapIt(showExpr(it, false)).join(" ") & ")"
    hdr.add ")"
    result.add hdr
    for st in s.body: result.add showStmt(st, level + 1)
  of skClassDef:
    var kw: seq[string]
    for i in 0 ..< s.keywords.len:
      kw.add (if s.keywords[i].len > 0: s.keywords[i] & "=" else: "**=") &
        showExpr(s.kwvalues[i], false)
    var hdr = head & "(ClassDef " & pos & s.name & " bases=(" &
      s.bases.mapIt(showExpr(it, false)).join(" ") & ") kw=(" & kw.join(" ") & ")"
    if s.decorators.len > 0:
      hdr.add " decorators=(" & s.decorators.mapIt(showExpr(it, false)).join(" ") & ")"
    hdr.add ")"
    result.add hdr
    for st in s.body: result.add showStmt(st, level + 1)

proc dump*(m: Module): string =
  var lines: seq[string]
  for s in m.body: lines.add showStmt(s, 0)
  lines.join("\n")
