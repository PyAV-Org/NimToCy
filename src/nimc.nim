## `nimc`: compiles NimToCy's Nim straight to C for Python 3.15's limited
## API (abi3t), from the typed tree of Nim's own semantic pass. A work in
## progress: see docs/nim-to-c.md for its stages.
##
##   nimc [--outdir:DIR] [-p:DIR]... [-d:SYM]... file.nim...
##
## Each file becomes `DIR/<name>.c`. Build with `-d:nimcore` (the compiler's
## semantic pass is linked in).

import std/[os, parseopt, strutils]
import nimtocy/check
import compiler/[ast, renderer]
import nimtocy/nimc/[front, emit]

proc main() =
  var files, paths, defines: seq[string]
  var outdir = "."
  var p = initOptParser()
  while true:
    p.next()
    case p.kind
    of cmdEnd: break
    of cmdShortOption, cmdLongOption:
      case p.key.normalize
      of "outdir", "o": outdir = p.val
      of "p", "path": paths.add p.val
      of "d", "define": defines.add p.val
      of "h", "help":
        echo "nimc [--outdir:DIR] [-p:DIR]... [-d:SYM]... file.nim..."
        quit 0
      else:
        quit "nimc: unknown option --" & p.key
    of cmdArgument: files.add p.key
  if files.len == 0: quit "nimc: no files"
  let typed = Typed()
  let res = checkFiles(files, extraPaths = paths, defines = defines,
    runner = typed.runner, topLevelProcs = true)
  if res.output.len > 0: stderr.writeLine res.output
  if res.code != 0 or typed.graph == nil: quit 1
  createDir(outdir)
  for f in files:
    let name = f.splitFile.name
    let m = typed.moduleOf(name)
    if m == nil: quit "nimc: Nim typed no module " & name
    if getEnv("NIMC_DUMP").len > 0:
      # (each proc's typed body, as nimc reads it)
      for s in typed.symbols(m):
        if s.kind in {skProc, skFunc} and s.ast != nil and s.ast.len > bodyPos:
          stderr.writeLine "proc ", s.name.s, ":\n", renderTree(s.ast[bodyPos]).indent(2)
    try:
      let c = emitModule(typed.conf, m, typed.symbols(m), name,
        f.extractFilename, res.lines, typed.parsed(f), typed.sources)
      writeFile(outdir / name & ".c", c)
    except NimcError as e:
      stderr.writeLine e.msg
      quit 1

main()
