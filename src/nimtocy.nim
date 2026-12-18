## NimToCy command line: translate Nim source files to C.

import std/[os, osproc, parseopt, strutils, sequtils, algorithm, sets]
import nimtocy/[parse, translate, check]

const usage = """
nimtocy - translate Nim into C for Python's free-threaded stable ABI

Usage:
  nimtocy [options] file.nim|dir...

For each input `name.nim`, writes `name.c`: C for Python 3.15's
free-threaded stable ABI, `abi3t`, that `nimc` (built beside nimtocy,
see docs/nim-to-c.md) compiles the typed Nim to. Build it as
`name.abi3t.so` (`.pyd` on Windows); it loads in every CPython from
3.15 on, with or without the GIL. A directory stands for every `.nim`
file below it. Give all the files of a project in one run: the
modules they import are then read once, and one run reports every
file's errors. A file whose content would not change is left alone,
so a build recompiles only what did.

Options:
  -o, --outdir:DIR   write output files to DIR (default: next to the input).
                     A file found in a directory `pkg` keeps its place:
                     `pkg/sub/name.nim` is written to `DIR/pkg/sub/name.c`
  --c                accepted, and not needed: writing C is the only output
  -I, --include:DIR  accepted, and not needed: nimc reads the Nim modules
  --directive:N=V    a Cython-style compiler directive: c_string_type
                     (bytes or str) and c_string_encoding (ascii or utf8)
  --check            type-check with the real Nim checker (`nim check`)
                     instead of writing C; see src/nimtocy/cy.nim
  --check:on         type-check, then write C: nothing is written for a
                     file that the checker finds an error in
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

proc main(): int =
  var files: seq[string]
  var outdir = ""
  var directives: seq[string]
  var checking = ckOff
  var paths, defines: seq[string]
  for kind, key, val in getopt(shortNoVal = {'h'}, longNoVal = @["c", "check",
      "help"]):
    case kind
    of cmdArgument: files.add key
    of cmdLongOption, cmdShortOption:
      case key
      of "o", "outdir": outdir = val
      of "c": discard   # (see the usage: writing C is the only output)
      of "I", "include": discard   # (see the usage)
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

  # Every file is tried: one run reports the errors of all of them.
  var status = 0
  type Done = tuple
    file, sub: string
    res: TranslateResult
    ok: bool
  var done: seq[Done]
  var said: HashSet[string]   # (a module's errors, with each that imports it)
  var unread: HashSet[string]   # (not parsed: not for `nim check` either)
  var given: seq[(string, string)]   # (a run's file's path, as given)
  for (file, sub) in inputs(files):
    given.add (absolutePath(file) & "(", file & "(")
  for (file, sub) in inputs(files):
    if not fileExists(file):
      stderr.writeLine "nimtocy: no such file: " & file
      status = 1
      continue
    staticEcho = checking == ckOff
    var d: Done = (file, sub, TranslateResult(), true)
    try:
      d.res = translate(parseNim(readFile(file), file).tree,
        extractFilename(file), parentDir(absolutePath(file)),
        paths.mapIt(absolutePath(it)), defines)
    except TranslateError as e:
      d.ok = false
      if checking != ckOnly:
        for line in e.msg.splitLines:
          let line = (if line.startsWith(extractFilename(file) & "("):
            file & line[extractFilename(file).len .. ^1] else: line).multiReplace(given)
          if not said.containsOrIncl(line): stderr.writeLine line
        status = 1
    except NimSyntaxError:
      d.ok = false   # (the compiler has said where)
      unread.incl absolutePath(file)
      status = 1
    except IOError as e:
      d.ok = false
      unread.incl absolutePath(file)
      stderr.writeLine "nimtocy: " & e.msg
      status = 1
    done.add d

  if checking != ckOff and done.len > 0:
    # One `nim check` for the whole run. The translator has found the
    # modules that the files import.
    # (A file that another one `include`s is checked as part of that one.)
    let checked = done.mapIt(absolutePath(it.file)).filterIt(
      it notin includedModules() and it notin unread)
    var res: CheckResult
    try:
      res = checkFiles(checked, importedModules().filterIt(it notin checked),
        paths, defines, imports = moduleImports())
    except OSError, IOError:
      stderr.writeLine "nimtocy: " & getCurrentExceptionMsg()
      return 1
    except NimSyntaxError:
      return 1   # (an import's: the compiler has said where)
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

  if done.anyIt(it.ok and it.res.py.len > 0):
    # nimc, beside nimtocy (or on PATH), compiles the run's files to C, all
    # in one run: their modules call each other's procs. Each module's C
    # goes beside its .py.
    var nimc = getAppDir() / "nimc" & ExeExt
    if not fileExists(nimc): nimc = findExe("nimc")
    if nimc.len == 0:
      stderr.writeLine "nimtocy: nimc not found; `nimble build` builds it beside nimtocy"
      return 1
    let tmp = getTempDir() / "nimtocy_c_" & $getCurrentProcessId()
    removeDir(tmp)
    var args = @["--outdir:" & tmp]
    for p in paths: args.add "-p:" & p
    for d in defines: args.add "-d:" & d
    for d in directives: args.add "--directive:" & d
    args.add files
    let p = startProcess(nimc, args = args, options = {poParentStreams})
    let code = p.waitForExit()
    p.close()
    if code != 0: status = 1
    else:
      for (file, sub, res, ok) in done:
        if not ok or res.py.len == 0: continue
        let (dir, name, _) = splitFile(file)
        let dest = if outdir.len > 0: outdir / sub else: dir
        let c = tmp / sub / name & ".c"
        if dest.len > 0: createDir(dest)
        if fileExists(c): update(dest / name & ".c", readFile(c))
        else:
          stderr.writeLine "nimtocy: nimc wrote no C for " & file
          status = 1
    removeDir(tmp)
  status

when isMainModule:
  quit main()
