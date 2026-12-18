## `nimc`: compiles NimToCy's Nim straight to C for Python 3.15's limited
## API (abi3t), from the typed tree of Nim's own semantic pass. A work in
## progress: see docs/nim-to-c.md for its stages.
##
##   nimc [--outdir:DIR] [-p:DIR]... [-d:SYM]... [--directive:N=V]...
##        file.nim|dir...
##
## Each file becomes `DIR/<name>.c`; a file found in a folder `pkg` keeps
## its place, `DIR/pkg/sub/name.c`. Give all the files of a project in one
## run: their modules call each other's procs. Build with `-d:nimcore` (the
## compiler's semantic pass is linked in).

import std/[os, parseopt, strutils, sequtils, algorithm, tables, sets]
import nimtocy/[check, parse, translate]
import compiler/[ast, renderer]
import nimtocy/nimc/[front, emit]

proc main() =
  var files, paths, defines, directives: seq[string]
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
      of "directive": directives.add p.val
      of "h", "help":
        echo "nimc [--outdir:DIR] [-p:DIR]... [-d:SYM]... [--directive:N=V]... file.nim|dir..."
        quit 0
      else:
        quit "nimc: unknown option --" & p.key
    of cmdArgument: files.add p.key
  if files.len == 0: quit "nimc: no files"
  # (a directory: every `.nim` file below it, which keeps its place)
  var given: seq[string]
  var place: Table[string, string]
  for f in files:
    if not dirExists(f):
      given.add f
      continue
    let top = lastPathPart(normalizedPath(absolutePath(f)))
    var found: seq[string]
    for rel in walkDirRec(f, relative = true):
      if rel.endsWith(".nim") and
          not rel.split({DirSep, AltSep}).anyIt(it.startsWith(".")):
        found.add rel
    for rel in found.sorted:
      given.add f / rel
      place[f / rel] = top / parentDir(rel)
  # The translator finds what the files import, and which import each other
  # (an import cycle is checked as one module), as nimtocy's check does.
  # (Every file's errors are told, then nothing is written.)
  var broken = false
  var said: HashSet[string]   # (a module's errors, with each that imports it)
  staticEcho = false   # (the checker runs a `static:` block, and shows it)
  # (each file read once: the check, and what nimc reads of it later, take
  # this text, if the file changes meanwhile)
  var texts: Table[string, string]
  for f in given:
    try:
      texts[absolutePath(f)] = readFile(f)
      discard translate(parseNim(texts[absolutePath(f)], f).tree, extractFilename(f),
        parentDir(absolutePath(f)), paths.mapIt(absolutePath(it)), defines)
    except TranslateError as e:
      for line in e.msg.splitLines:
        let line = if line.startsWith(extractFilename(f) & "("):
            f & line[extractFilename(f).len .. ^1] else: line
        if not said.containsOrIncl(line): stderr.writeLine line
      broken = true
    except NimSyntaxError:
      broken = true   # (the compiler has said where)
    except IOError as e:
      stderr.writeLine "nimc: " & e.msg
      broken = true
  if broken: quit 1
  files = given.filterIt(absolutePath(it) notin includedModules())
  let typed = Typed()
  let checked = files.mapIt(absolutePath(it))
  var res: CheckResult
  try:
    res = checkFiles(checked, importedModules().filterIt(it notin checked),
      paths, defines, imports = moduleImports(), runner = typed.runner,
      topLevelProcs = true, texts = texts)
  except OSError, IOError:
    quit "nimc: " & getCurrentExceptionMsg()
  except NimSyntaxError:
    quit 1
  if res.output.len > 0: stderr.writeLine res.output
  if res.code != 0 or typed.graph == nil: quit 1
  # Each file's Python module: its name in its package (the folders of
  # `__init__` files above it).
  let run = Run()
  # (Cython's directives, as nimtocy's `--c` takes them, that change C)
  for d in directives:
    let parts = d.split('=', 1)
    if parts.len != 2: quit "nimc: --directive takes NAME=VALUE, not: " & d
    case parts[0]
    of "c_string_encoding":
      run.cStringUtf8 = parts[1].toLowerAscii in ["utf8", "utf-8", "ascii", "default"]
    of "c_string_type", "language_level", "binding", "embedsignature",
        "auto_pickle", "emit_code_comments", "freethreading_compatible":
      discard
    else: quit "nimc: the directive " & parts[0] & " is not known"
  for f in files:
    var parts = @[f.splitFile.name]
    var d = parentDir(absolutePath(f))
    while ["__init__.py", "__init__.pxd", "__init__.nim", "__init__.pyx"].anyIt(
        fileExists(d / it)):
      parts.insert lastPathPart(d)
      d = parentDir(d)
    run.modules[absolutePath(f)] = parts.join(".")
  # (a module of an import cycle is the cycle's, which the checker reads as
  # one: its symbols are those of the cycle's from its file)
  var cycleSyms: seq[PSym]
  for m in typed.cycleModules: cycleSyms.add typed.symbols(m)
  var failed = false
  var emitters: seq[(string, Emitter)]
  for f in files:
    let m = typed.moduleOf(f)
    if m == nil: quit "nimc: Nim typed no module of " & f
    var syms: seq[PSym]
    var seen: HashSet[int]
    for s in typed.symbols(m) & cycleSyms:
      # (the module of a cycle's file exports the cycle's: its own are
      # those from its file)
      if s.id notin seen and typed.homeFile(res.lines, s) == absolutePath(f):
        seen.incl s.id
        syms.add s
    if getEnv("NIMC_DUMP").len > 0:
      # (each proc's typed body, as nimc reads it)
      for s in syms:
        if s.kind in {skProc, skFunc, skMethod, skIterator} and s.ast != nil and s.ast.len > bodyPos:
          stderr.writeLine "proc ", s.name.s, ":\n", renderTree(s.ast[bodyPos]).indent(2)
          if s.name.s == getEnv("NIMC_TREE"):
            proc show(n: PNode; d: int) =
              stderr.writeLine repeat("  ", d), n.kind, " ", (if n.typ != nil: typeToString(n.typ) else: "-"),
                " ", n.info.line, ":", n.info.col, (if n.kind == nkSym: " " & n.sym.name.s & " " & $n.sym.kind else: "")
              for i in 0 ..< n.safeLen: show(n[i], d + 1)
            show(s.ast[bodyPos], 0)
    try:
      emitters.add (f, prepare(run, typed.conf, m, syms,
        run.modules[absolutePath(f)], f, res.lines,
        typed.parsed(f, res.texts[absolutePath(f)]), typed.sources, res.texts))
    except NimcError as e:
      # (each file's error: one run reports those of all of them)
      stderr.writeLine e.msg
      failed = true
  linkClasses(run)
  for (f, e) in emitters.mitems:
    try: analyze(e)
    except NimcError as err:
      stderr.writeLine err.msg
      failed = true
  findMethods(run)
  settle(run)
  for (f, e) in emitters.mitems:
    let dir = outdir / place.getOrDefault(f)
    createDir(dir)
    try:
      writeFile(dir / f.splitFile.name & ".c", finish(e))
    except NimcError as err:
      stderr.writeLine err.msg
      failed = true
  if failed: quit 1

main()
