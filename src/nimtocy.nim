## NimToCy command line: translate Nim source files to Cython.

import std/[os, osproc, parseopt, strutils, sequtils, algorithm, tables]
import nimtocy/[parse, translate, check]
import nimtocy/cgen/[gen, model]

const usage = """
nimtocy - translate Nim syntax into Cython (pure-Python mode)

Usage:
  nimtocy [options] file.nim|dir...

For each input `name.nim`, writes `name.py` (implementation, Cython
pure-Python mode) and `name.pxd` (C-level declarations), when needed.
A directory stands for every `.nim` file below it. Give all the files of a
project in one run: the modules they import are then read once. A file
whose content would not change is left alone, so that a build recompiles
only what did.

Options:
  -o, --outdir:DIR   write output files to DIR (default: next to the input).
                     A file found in a directory `pkg` keeps its place:
                     `pkg/sub/name.nim` is written to `DIR/pkg/sub/name.py`
  --stdout           print the generated files instead of writing them
  --cython           also run `cython` on each generated .py to produce C
  --c                also write `name.c` for each generated .py, without
                     Cython: C for Python 3.15's free-threaded stable ABI
                     (abi3t), which Cython does not target. Build it as
                     `name.abi3t.so`; it loads in every CPython from 3.15 on,
                     with or without the GIL. See "The C backend" in README.md
  -I, --include:DIR  search path for the .pxd files that a module cimports
                     and this run does not generate (for --c; like cython -I)
  --directive:N=V    a Cython compiler directive, for --c: c_string_type
                     (bytes or str) and c_string_encoding (ascii or utf8)
  --check            type-check with the real Nim checker (`nim check`)
                     instead of translating; see src/nimtocy/cy.nim
  --check:on         translate and type-check: nothing is written for a file
                     that the checker finds an error in
  -p, --path:DIR     search path for imported .nim modules (like `nim --path`)
  -d, --define:SYM   define a symbol for `when defined(SYM)` (like `nim -d`);
                     `-d:SYM=VALUE` sets a `{.strdefine.}`/`{.intdefine.}`
  -h, --help         show this help
"""

type Input = tuple
  file: string
  sub: string   ## where its output goes below --outdir

proc inputs(args: seq[string]): seq[Input] =
  ## The files to translate: each argument, or the `.nim` files below it
  ## when it is a directory (hidden directories aside).
  for arg in args:
    if not dirExists(arg):
      result.add (arg, "")
      continue
    let top = lastPathPart(normalizedPath(absolutePath(arg)))
    var found: seq[string]
    for rel in walkDirRec(arg, relative = true):
      if rel.endsWith(".nim") and not rel.split({DirSep, AltSep}).anyIt(
          it.startsWith(".")):
        found.add rel
    found.sort()
    for rel in found: result.add (arg / rel, top / parentDir(rel))

proc update(path, content: string) =
  ## Writes `content` to `path`, unless it is there already: a file that
  ## stays as it was keeps its time stamp, and what is built from it.
  if not fileExists(path) or readFile(path) != content:
    writeFile(path, content)

type Checking = enum
  ckOff, ckOn, ckOnly

proc packageOf(dir: string): seq[string] =
  ## The packages a directory is in, outermost first: as Cython finds them,
  ## by the `__init__` files of the directories above.
  var d = absolutePath(dir)
  while ["__init__.py", "__init__.pxd", "__init__.nim", "__init__.pyx"].anyIt(
      fileExists(d / it)):
    result.insert lastPathPart(d)
    d = parentDir(d)

proc directive(prog: Program; text: string): string =
  ## Sets one of Cython's directives; what is wrong with it, if anything.
  let parts = text.split('=', 1)
  if parts.len != 2: return "--directive takes NAME=VALUE, not: " & text
  let value = parts[1].toLowerAscii
  case parts[0]
  of "c_string_type":
    case value
    of "bytes": prog.cStringStr = false
    of "str", "unicode": prog.cStringStr = true
    else: return "c_string_type is bytes or str, not: " & parts[1]
  of "c_string_encoding":
    case value
    of "ascii", "default", "utf8", "utf-8": prog.cStringUtf8 = true
    else: return "c_string_encoding is ascii or utf8, not: " & parts[1]
  of "autotestdict", "autotestdict.cdef", "autotestdict.all":
    if value notin ["true", "false"]:
      return parts[0] & " is True or False, not: " & parts[1]
    case parts[0]
    of "autotestdict": prog.noTestDict = value == "false"
    of "autotestdict.cdef": prog.testDictCdef = value == "true"
    else: prog.testDictAll = value == "true"
  of "language_level", "binding", "embedsignature", "auto_pickle",
      "emit_code_comments", "freethreading_compatible":
    discard   # (nothing they change here)
  else: return "the C backend does not know the directive: " & parts[0]
  ""

proc main(): int =
  var files: seq[string]
  var outdir = ""
  var toStdout, runCython, runC = false
  var includes, directives: seq[string]
  var checking = ckOff
  var paths, defines: seq[string]
  for kind, key, val in getopt(shortNoVal = {'h'}, longNoVal = @["stdout",
      "cython", "c", "check", "help"]):
    case kind
    of cmdArgument: files.add key
    of cmdLongOption, cmdShortOption:
      case key
      of "o", "outdir": outdir = val
      of "stdout": toStdout = true
      of "cython": runCython = true
      of "c": runC = true
      of "I", "include": includes.add val
      of "directive": directives.add val
      of "check":
        case val
        of "": checking = ckOnly
        of "on": checking = ckOn
        of "off": checking = ckOff
        else:
          stderr.writeLine "nimtocy: --check takes on or off, not: " & val
          return 2
      of "p", "path": paths.add val
      of "d", "define":
        defines.add (if ':' in val: val.replace(':', '=') else: val)
      of "h", "help":
        echo usage
        return 0
      else:
        stderr.writeLine "nimtocy: unknown option: " & key
        return 2
    of cmdEnd: discard
  if files.len == 0:
    stderr.write usage
    return 2
  if runC and (runCython or toStdout):
    stderr.writeLine "nimtocy: --c writes name.c itself: not with --cython or --stdout"
    return 2
  let prog = Program()
  for d in directives:
    let problem = prog.directive(d)
    if problem.len > 0:
      stderr.writeLine "nimtocy: " & problem
      return 2

  # Every file is tried: one run reports the errors of all of them.
  var status = 0
  type Done = tuple
    file, sub: string
    res: TranslateResult
    ok: bool
  var done: seq[Done]
  for (file, sub) in inputs(files):
    if not fileExists(file):
      stderr.writeLine "nimtocy: no such file: " & file
      status = 1
      continue
    let parsed = parseNim(readFile(file), file)
    var d: Done = (file, sub, TranslateResult(), true)
    try:
      d.res = translate(parsed.tree, extractFilename(file),
        parentDir(absolutePath(file)), paths.mapIt(absolutePath(it)), defines)
    except TranslateError as e:
      d.ok = false
      if checking != ckOnly:
        stderr.writeLine e.msg.replace(extractFilename(file) & "(", file & "(")
        status = 1
    done.add d

  if checking != ckOff and done.len > 0:
    # One `nim check` for the whole run. The translator has found the
    # modules that the files import.
    # (A file that another one `include`s is checked as part of that one.)
    let checked = done.mapIt(absolutePath(it.file)).filterIt(
      it notin includedModules())
    var res: CheckResult
    try:
      res = checkFiles(checked, importedModules().filterIt(it notin checked),
        paths, defines, imports = moduleImports())
    except OSError as e:
      stderr.writeLine "nimtocy: " & e.msg
      return 1
    if res.output.len > 0:
      # (paths as they were given, where the file is one of the run's)
      var output = res.output
      for d in done:
        output = output.replace(absolutePath(d.file) & "(", d.file & "(")
      if checking == ckOnly: echo output else: stderr.writeLine output
    if res.code != 0: status = 1
    for d in done.mitems:
      if absolutePath(d.file) in res.failed: d.ok = false
  if checking == ckOnly: return status

  # For --c: each module by the name Python imports it by, and where the
  # .pxd files are that the modules cimport.
  proc moduleName(file, sub: string): string =
    let (dir, name, _) = splitFile(file)
    let pkg = if sub.len > 0: sub.split({DirSep, AltSep}).filterIt(it.len > 0)
              else: packageOf(dir)
    (pkg & name).join(".")
  var runPxd: Table[string, string]
  var roots = includes
  if runC:
    for (file, sub, res, ok) in done:
      if ok and res.pxd.len > 0: runPxd[moduleName(file, sub)] = res.pxd
      # (the directory its outermost package is in)
      var root = if outdir.len > 0: outdir else: parentDir(file)
      if outdir.len == 0:
        for _ in packageOf(parentDir(file)): root = parentDir(root)
      if root.len == 0: root = "."
      if root notin roots: roots.add root
    prog.loader = proc (module: string): string =
      if module in runPxd: return runPxd[module]
      let rel = module.replace('.', DirSep)
      for root in roots:
        for path in [root / rel & ".pxd", root / rel / "__init__.pxd"]:
          if fileExists(path): return readFile(path)
      ""

  for (file, sub, res, ok) in done:
    if not ok: continue   # nothing is written for a file with errors
    let (dir, name, _) = splitFile(file)
    let dest = if outdir.len > 0: outdir / sub else: dir
    let pyPath = dest / name & ".py"
    let pxdPath = dest / name & ".pxd"
    if toStdout:
      if res.py.len > 0:
        echo "# ---- ", pyPath
        stdout.write res.py
      if res.pxd.len > 0:
        echo "# ---- ", pxdPath
        stdout.write res.pxd
      continue
    if dest.len > 0: createDir(dest)
    # Write what was generated; remove our own stale output that no longer is.
    for (path, content) in [(pyPath, res.py), (pxdPath, res.pxd)]:
      if content.len > 0:
        update(path, content)
      elif fileExists(path) and readFile(path).startsWith(
          "# Generated by nimtocy"):
        removeFile(path)
    if runCython and res.py.len > 0:
      let code = execCmd("cython -3 -I " & quoteShell(
        if dest.len > 0: dest else: ".") & " " & quoteShell(pyPath))
      if code != 0: status = code
  if runC:
    # (once every .pxd of the run is written: modules cimport each other)
    for (file, sub, res, ok) in done:
      if not ok or res.py.len == 0: continue
      let (dir, name, _) = splitFile(file)
      let dest = if outdir.len > 0: outdir / sub else: dir
      let module = moduleName(file, sub)
      try:
        # (a module's own view of the program: what is its own class
        # is another module's to import)
        let own = Program(loader: prog.loader, cStringStr: prog.cStringStr,
          cStringUtf8: prog.cStringUtf8)
        update(dest / name & ".c", compileModule(own, module, res.py,
          module.replace('.', '/') & ".py"))
      except CgenError as e:
        stderr.writeLine e.msg
        status = 1
  status

when isMainModule:
  quit main()
