## nimext command line: compiles nimext's Nim straight to C for Python's C
## API (one C for 3.15's abi3t, 3.12's limited API and the full API), from
## the typed tree of Nim's own semantic pass, which is linked in (build
## with `-d:nimcore`: see nimext.nims).

import std/[os, osproc, streams, parseopt, strutils, sequtils, algorithm, tables, sets]
import nimext/[check, parse, imports]
import compiler/[ast, renderer]
import nimext/nimc/[front, emit, platforms]

const usage = """
nimext - compile Nim into C for Python's free-threaded stable ABI

Usage:
  nimext [options] file.nim|dir...
  nimext check [options] file.nim|dir...

For each input `name.nim`, writes `name.c`: C for Python 3.15's
free-threaded stable ABI, `abi3t`. Build it as `name.abi3t.so` (`.pyd`
on Windows); it loads in every CPython from 3.15 on, with or without
the GIL. A directory stands for every `.nim` file below it. Give all
the files of a project in one run: their modules call each other's
procs, and one run reports every file's errors. A file whose content
would not change is left alone, so a build recompiles only what did.

`nimext check` reports the errors alone, Nim's and those of nimext's
own rules, and writes nothing.

Options:
  -o, --outdir:DIR   write output files to DIR (default: next to the input).
                     A file found in a directory `pkg` keeps its place:
                     `pkg/sub/name.nim` is written to `DIR/pkg/sub/name.c`
  -p, --path:DIR     search path for imported .nim modules (like `nim --path`)
  -d, --define:SYM   define a symbol for `when defined(SYM)` (like `nim -d`);
                     `-d:SYM=VALUE` sets a `{.strdefine.}`/`{.intdefine.}`
  --os:OS, --cpu:CPU the system and the processor the C is for (default:
                     every one that the modules tell apart, in one C)
  -h, --help         show this help
"""

proc update(path, content: string) =
  ## Writes `content` to `path`, unless it is there already: a file that
  ## stays as it was keeps its time stamp, and what is built from it.
  if not fileExists(path) or readFile(path) != content:
    createDir(parentDir(path))
    writeFile(path, content)

proc destOf(outdir, file, place: string): string =
  ## Where the C of `file` goes: beside it, or at its place in `outdir`.
  (if outdir.len > 0: outdir / place else: parentDir(file)) /
    file.splitFile.name & ".c"

proc eachSystem(outdir: string; on: seq[Target]; given: seq[string];
                place: Table[string, string]; checking: bool): int =
  ## nimext run again for each of `on` (`--os`, `--cpu`), into a folder of
  ## its own, and their C merged to where each file's goes (see
  ## platforms.nim; nothing is written when `checking`); 1 if a run failed,
  ## its errors told once (with the systems of those that not all of them
  ## have).
  let tmp = getTempDir() / "nimext-systems-" & $getCurrentProcessId()
  var procs: seq[Process]
  for t in on:
    var args = commandLineParams().filterIt(
      not it.toLowerAscii.startsWith("--outdir") and not it.startsWith("-o:"))
    if t.os.len > 0: args.add "--os:" & t.os
    if t.cpu.len > 0: args.add "--cpu:" & t.cpu
    args.add "--nosplit"
    args.add "--outdir:" & tmp / t.label.replace("/", "_")
    procs.add startProcess(getAppFilename(), args = args,
      options = {poStdErrToStdOut, poUsePath})
  var outputs: seq[seq[string]]
  var failed = false
  for p in procs:
    outputs.add p.outputStream.readAll.splitLines.filterIt(it.len > 0)
    if p.waitForExit != 0: failed = true
    p.close
  var told: HashSet[string]
  for o in outputs:
    for line in o:
      if line in told: continue
      told.incl line
      var which: seq[string]
      for t, other in outputs:
        if line in other: which.add label(on[t])
      stderr.writeLine(if which.len == outputs.len: line
                       else: line & " (for " & which.join(", ") & ")")
  if not failed and not checking:
    for f in given:
      let rel = place.getOrDefault(f) / f.splitFile.name & ".c"
      # (a file that another one includes has no C of its own)
      if not fileExists(tmp / on[0].label.replace("/", "_") / rel): continue
      var texts: seq[string]
      for t in on: texts.add readFile(tmp / t.label.replace("/", "_") / rel)
      update(destOf(outdir, f, place.getOrDefault(f)), mergeSystems(texts, on))
  removeDir(tmp)
  if failed: 1 else: 0

proc main() =
  var files, paths, defines: seq[string]
  var outdir = ""
  # (`nimext check ...`: the errors alone)
  let checking = paramCount() > 0 and paramStr(1) == "check"
  var os = ""   # (the system the C is for; "" for each: see `eachSystem`)
  var cpu = ""  # (and the processor)
  var split = true   # (not a run of `eachSystem`'s own)
  var p = initOptParser(commandLineParams()[(if checking: 1 else: 0) .. ^1])
  while true:
    p.next()
    case p.kind
    of cmdEnd: break
    of cmdShortOption, cmdLongOption:
      case p.key.normalize
      of "outdir", "o": outdir = p.val
      of "p", "path": paths.add p.val
      of "d", "define": defines.add p.val.replace(':', '=')
      of "os": os = p.val.toLowerAscii
      of "cpu": cpu = p.val.toLowerAscii
      of "nosplit": split = false
      of "h", "help":
        echo usage
        quit 0
      else:
        quit "nimext: unknown option: " & p.key
    of cmdArgument: files.add p.key
  if files.len == 0:
    stderr.write usage
    quit 2
  if os.len > 0 and os notin targets:
    quit "nimext: --os is one of " & targets.join(", ") & ", not " & os
  if cpu.len > 0 and cpu notin cpus:
    quit "nimext: --cpu is one of " & cpus.join(", ") & ", not " & cpu
  targetOS = os
  # (a directory: every `.nim` file below it, which keeps its place)
  var given: seq[string]
  var place: Table[string, string]
  for f in files:
    if not dirExists(f):
      given.add f
      continue
    let top = lastPathPart(normalizedPath(absPath(f)))
    var found: seq[string]
    for rel in walkDirRec(f, relative = true):
      if rel.endsWith(".nim") and
          not rel.split({DirSep, AltSep}).anyIt(it.startsWith(".")):
        found.add rel
    for rel in found.sorted:
      given.add f / rel
      place[f / rel] = top / parentDir(rel)
  # What the files import, and which import each other (an import cycle
  # is checked as one module). (Every file is read, and its syntax errors
  # told, before any check.)
  var broken = false
  # (each file read once: the check, and what nimc reads of it later, take
  # this text, if the file changes meanwhile)
  var texts: Table[string, string]
  for f in given:
    try:
      texts[absPath(f)] = readFile(f)
      scanImports(f, paths, defines, texts[absPath(f)])
    except NimSyntaxError:
      broken = true   # (the compiler has said where)
    except IOError as e:
      stderr.writeLine "nimext: " & e.msg
      broken = true
  if broken: quit 1
  if split:
    # (a module that tests the system or the processor it is for: the C of
    # each, merged)
    var eachOs, eachCpu = false
    for f in toSeq(texts.keys) & importedModules():
      let text = if f in texts: texts[f] else: (try: readFile(f) except IOError: "")
      if os.len == 0 and dependsOnSystem(text): eachOs = true
      if cpu.len == 0 and dependsOnCpu(text): eachCpu = true
    if eachOs or eachCpu:
      var on: seq[Target]
      for o in (if eachOs: @targets else: @[os]):
        for c in (if eachCpu: cpusOf(o) else: @[cpu]):
          on.add (os: o, cpu: c)
      quit eachSystem(outdir, on, given, place, checking)
  files = given.filterIt(absPath(it) notin includedModules())
  let typed = Typed()
  let checked = files.mapIt(absPath(it))
  var res: CheckResult
  try:
    res = checkFiles(checked, importedModules().filterIt(it notin checked),
      paths, defines, imports = moduleImports(), runner = typed.runner,
      topLevelProcs = true, texts = texts, os = os, cpu = cpu)
  except OSError, IOError:
    quit "nimext: " & getCurrentExceptionMsg()
  except NimSyntaxError:
    quit 1
  if res.output.len > 0: stderr.writeLine res.output
  if res.code != 0 or typed.graph == nil: quit 1
  # Each file's Python module: its name in its package (the folders of
  # `__init__` files above it).
  let run = Run(pyStrType: typed.pyStrType)
  # (each instance of a generic proc's type arguments, which name it)
  for _, insts in typed.graph.procInstCache:
    for inst in insts:
      run.instArgs[inst.sym.id] = inst.concreteTypes[0 ..< inst.genericParamsCount]
  for f in files:
    var parts = @[f.splitFile.name]
    var d = parentDir(absPath(f))
    while ["__init__.py", "__init__.pxd", "__init__.nim", "__init__.pyx"].anyIt(
        fileExists(d / it)):
      parts.insert lastPathPart(d)
      d = parentDir(d)
    run.modules[absPath(f)] = parts.join(".")
  # (a module of an import cycle is the cycle's, which the checker reads as
  # one: its symbols are those of the cycle's from its file)
  var cycleSyms: seq[PSym]
  for m in typed.cycleModules: cycleSyms.add typed.symbols(m)
  var failed = false
  var emitters: seq[(string, Emitter)]
  for f in files:
    let m = typed.moduleOf(f)
    if m == nil: quit "nimext: Nim typed no module of " & f
    var syms: seq[PSym]
    var seen: HashSet[int]
    # (the Python modules the file imports, `import py/m`: the checker
    # declares each once for a cycle, in the first file that imports it,
    # and each file that imports it has its own)
    var pyModules: HashSet[string]
    for line in rewritePyImports(res.texts[absPath(f)])[0].splitLines:
      let at = line.find(" = pyImport(")
      if line.strip.startsWith("let ") and at > 0:
        pyModules.incl line[0 ..< at].strip["let ".len .. ^1].strip(chars = {'*', ' '})
    var cycle: HashSet[int]   # (the module of the file's cycle, if any)
    for s in cycleSyms:
      if s.owner != nil and typed.homeFile(res.lines, s) == absPath(f):
        cycle.incl s.owner.id
    for s in typed.symbols(m) & cycleSyms:
      # (the module of a cycle's file exports the cycle's: its own are
      # those from its file)
      if s.id in seen: continue
      if typed.homeFile(res.lines, s) == absPath(f) or
          s.kind == skLet and s.name.s in pyModules and isPyModule(s) and
          s.owner != nil and s.owner.id in cycle:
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
        run.modules[absPath(f)], f, res.lines,
        typed.parsed(f, res.texts[absPath(f)]), typed.sources, res.texts))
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
  # (nimext's rules beyond Nim's: every module's errors, then nothing is
  # written)
  for (f, e) in emitters.mitems:
    for msg in checkRules(e):
      stderr.writeLine msg
      failed = true
  if failed: quit 1
  for (f, e) in emitters.mitems:
    try:
      let c = finish(e)
      if not checking: update(destOf(outdir, f, place.getOrDefault(f)), c)
    except NimcError as err:
      stderr.writeLine err.msg
      failed = true
  if failed: quit 1

main()
