## Thin wrapper over the Nim compiler's own parser.
##
## nimext only needs the untyped syntax tree: the compiler front end gives
## us exactly the grammar real Nim code uses, including doc comments.

import std/[os, strutils, sequtils]
import compiler/[ast, idents, options, lineinfos, pathutils, llstream, msgs]
import compiler/parser as nimparser

export ast

type
  ParsedModule* = object
    tree*: PNode
    conf*: ConfigRef

  NimSyntaxError* = object of CatchableError
    ## The source does not parse. (The compiler has written its errors.)

proc parseNim*(source: string; filename = "input.nim"): ParsedModule =
  ## Parses `source` as a Nim module. Syntax errors are reported by the
  ## compiler in its usual `file(line, col) Error: ...` format, then raise
  ## `NimSyntaxError`.
  let conf = newConfigRef()
  conf.errorMax = high(int)   # (else the first error quits the process)
  let cache = newIdentCache()
  let fileIdx = fileInfoIdx(conf, AbsoluteFile(absolutePath(filename)))
  var p: Parser
  openParser(p, fileIdx, llStreamOpen(source), cache, conf)
  result.tree = parseAll(p)
  closeParser(p)
  result.conf = conf
  if conf.errorCounter > 0:
    raise newException(NimSyntaxError, filename & ": syntax error")

proc lineOf*(n: PNode): int = n.info.line.int
proc colOf*(n: PNode): int = n.info.col.int + 1

proc importIdent*(n: PNode): string =
  ## The name an identifier of an import statement is, or "".
  case n.kind
  of nkIdent: result = n.ident.s
  of nkAccQuoted:
    for c in n: result.add importIdent(c)
  of nkPostfix: result = importIdent(n[1])
  else: discard

proc isPathOp(op: string): bool =
  ## Whether an operator is a path's: `/`, `./`, `../`, `/../`.
  '/' in op and op.allCharsInSet({'.', '/'})

proc opDirs(op: string): seq[string] =
  ## The `..` folders a path operator names.
  op.split('/').filterIt(it == "..")

proc importPath*(n: PNode): seq[string] =
  ## The folders and the module an import names: `a/b`, `./a`, `../a/b`,
  ## `"../a"/b`, `a.b`. Empty of what is no path.
  case n.kind
  of nkIdent, nkAccQuoted: @[importIdent(n)]
  of nkStrLit..nkTripleStrLit: n.strVal.split('/')
  of nkInfix:
    # (`a/b`, and `a/../b`, whose operator is `/../`)
    let op = importIdent(n[0])
    if isPathOp(op): importPath(n[1]) & opDirs(op) & importPath(n[2]) else: @[]
  of nkPrefix:
    # (`./a`, `../a`, `../../a`)
    let op = importIdent(n[0])
    if isPathOp(op): opDirs(op) & importPath(n[1]) else: @[]
  of nkDotExpr: importPath(n[0]) & importPath(n[1])
  else: @[]

proc importUnaliased*(n: PNode): PNode =
  ## The module of `module as name`.
  if n.kind == nkInfix and importIdent(n[0]) == "as": n[1] else: n
