## Thin wrapper over the Nim compiler's own parser.
##
## NimToCy only needs the untyped syntax tree: the compiler front end gives
## us exactly the grammar real Nim code uses, including doc comments.

import std/os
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
