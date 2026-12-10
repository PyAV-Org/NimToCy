## `nimtocy --check`: run the real Nim checker (`nim check`) on NimToCy
## source, with `cy.nim` imported implicitly so Python types, NimToCy pragmas
## and GIL blocks are understood.
##
## All the files of a run are checked by one `nim check`, of a module that
## imports each of them: a module many of them import is checked once.

import std/[os, osproc, strutils, sequtils, hashes, sets, times]

const cySource = staticRead("cy.nim")
const cytypesSource = staticRead("cytypes.nim")

const stubNames = ["cpython", "cpython/buffer", "cpython/bytes", "cpython/exc",
  "cpython/pycapsule", "cpython/pyref", "cpython/unicode", "libc/errno",
  "libc/math", "libc/stddef", "libc/stdint", "libc/stdio", "libc/stdlib",
  "libc/string"]
  ## Cython's own modules have no `.nim` file: the checker gets these.

const stubs = block:
  var all: seq[(string, string)]
  for name in stubNames: all.add (name, staticRead("stubs/" & name & ".nim"))
  all

proc fnv1a(s: string): uint32 =
  ## Only used to name the temp dir after the support module's content.
  result = 2166136261'u32
  for c in s:
    result = (result xor uint32(ord(c))) * 16777619'u32

proc supportDir(): string =
  ## Writes the embedded `cy.nim` and stub modules to a private temp dir.
  var content = cySource & cytypesSource
  for (_, source) in stubs: content.add source
  result = getTempDir() / ("nimtocy-check-" & toHex(fnv1a(content)))
  for (name, source) in @[("nimtocy/cy", cySource), ("nimtocy/cytypes", cytypesSource)] & @stubs:
    let file = result / name & ".nim"
    if not fileExists(file) or readFile(file) != source:
      createDir(file.parentDir)
      writeFile(file, source)

proc validModule(m: string): bool =
  m.len > 0 and m.allCharsInSet(IdentChars + {'/', '`'})

proc rewritePyImports*(source: string): (string, bool) =
  ## Python modules have no Nim declarations: for the checker,
  ## `import py/math` becomes `let math = pyImport("math")` (a dynamic
  ## `PyObject`). Lines are rewritten in place so positions stay the same.
  ## Also renames `=destroy` (see below).
  var lines = source.splitLines
  var changed = false
  for line in lines.mitems:
    var code = line
    let hashPos = code.find('#')
    if hashPos >= 0: code = code[0..<hashPos]
    let body = code.strip
    let indent = line[0 ..< line.len - line.strip(trailing = false).len]
    if body.startsWith("import py/"):
      let parts = body["import py/".len .. ^1].splitWhitespace
      if parts.len notin [1, 3] or (parts.len == 3 and parts[1] != "as") or
          not validModule(parts[0]):
        continue
      let name = if parts.len == 3: parts[2] else: parts[0].split('/')[^1]
      line = indent & "let " & name & " = pyImport(" &
        parts[0].replace("/", ".").replace("`", "").escape & ")"
      changed = true
    elif body.startsWith("from py/"):
      let rest = body["from py/".len .. ^1]
      let at = rest.find(" import ")
      if at < 0 or not validModule(rest[0..<at].strip): continue
      let module = rest[0..<at].strip.replace("/", ".").replace("`", "").escape
      var lets: seq[string]
      for item in rest[at + " import ".len .. ^1].split(','):
        # `Name` or `Name as Other`
        let words = item.splitWhitespace
        if words.len notin [1, 3]: continue
        lets.add "let " & words[^1] & " = pyImport(" & module & ")." & words[0]
      line = indent & lets.join("; ")
      changed = true
  # `raise ValueError("...")`: see `pyRaised` in cy.nim. (Not a bare
  # `raise`, nor Nim's own `raise newException(...)`.)
  for line in lines.mitems:
    var at = -1
    let body = line.strip
    if body.startsWith("raise "): at = line.find("raise ")
    else:
      let inl = line.find(": raise ")
      if inl >= 0 and line[0 ..< inl].count('"') mod 2 == 0: at = inl + 2
    if at >= 0:
      let rest = line[at + 6 .. ^1].strip
      if rest.len > 0 and not rest.startsWith("#") and
          not rest.startsWith("newException("):
        line = line[0 ..< at + 6] & "pyRaised " & line[at + 6 .. ^1]
        changed = true
  # A `{.pyclass.}` is a Python class: with no base in Nim's terms, it is
  # the first of its `bases`, or a Python object, whose attributes are open.
  for line in lines.mitems:
    let at = line.find("{.pyclass")
    if at < 0 or not line.strip(leading = false).endsWith("= ref object"):
      continue
    var base = "PyObject"
    let b = line.find("bases:", at)
    if b >= 0:
      let open = line.find('[', b)
      var stop = open + 1
      while stop < line.len and line[stop] notin {',', ']'}: inc stop
      if open >= 0 and line[open + 1 ..< stop].strip.len > 0:
        base = line[open + 1 ..< stop].strip
    line = line.strip(leading = false) & " of " & base
    changed = true
  # `ref` is no name for a Nim module: Cython's `cpython.ref` is `pyref`.
  for line in lines.mitems:
    if "cpython/`ref`" in line and (line.strip.startsWith("from ") or
        line.strip.startsWith("import ")):
      line = line.replace("cpython/`ref`", "cpython/pyref")
      changed = true
  # A pushed `nogil` would reach enum fields too, which Nim allows no custom
  # pragma on. (The checker does not model the GIL.)
  for line in lines.mitems:
    if line.strip.startsWith("{.push ") and "nogil" in line:
      for form in [", nogil", "nogil, ", " nogil"]:
        if form in line:
          line = line.replace(form, "")
          changed = true
          break
  # `=destroy` on a class is `__dealloc__`, but Nim only allows that hook on
  # a plain `object`; give the checker an ordinary proc of the same width.
  for line in lines.mitems:
    if "`=destroy`" in line:
      line = line.replace("`=destroy`", "`xdestroy`")
      changed = true
  (lines.join("\n"), changed)

proc nimExe(): string =
  result = getEnv("NIMTOCY_NIM")
  if result.len == 0: result = findExe("nim")
  if result.len == 0:
    raise newException(OSError, "`nim` not found on PATH (set NIMTOCY_NIM)")

const reorder = "{.experimental: \"codeReordering\".}"

type
  CheckResult* = object
    output*: string         ## the compiler's messages, with the files' own paths
    code*: int              ## its exit code
    failed*: seq[string]    ## the files (absolute paths) that have errors

proc mirrored(root, file: string): string =
  ## Where the checker's copy of `file` (an absolute path) is, below `root`.
  ## A file name that is no Nim identifier (`_core.nim`) gets one that is.
  var rel = file.replace(":", "")
  while rel.len > 0 and rel[0] in {DirSep, AltSep}: rel = rel[1..^1]
  let (dir, name, ext) = splitFile(rel)
  let valid = name.len > 0 and name[0] in IdentStartChars - {'_'} and
    name.allCharsInSet(IdentChars) and "__" notin name and name[^1] != '_'
  root / dir / (if valid: name else: "nimtocyModule" & $name.len & "x" &
    name.multiReplace(("_", "u"), ("-", "d"), (".", "p"))) & ext

proc errorFile(line: string): string =
  ## The file of a `file(line, col) Error: ...` message, or "".
  let at = line.find(") Error: ")
  if at < 0: return
  let open = line.rfind('(', 0, at)
  if open > 0 and line[open + 1 ..< at].allCharsInSet(Digits + {',', ' '}):
    result = line[0 ..< open]

proc checkFiles*(files: seq[string]; modules: seq[string] = @[];
                 extraPaths: seq[string] = @[];
                 defines: seq[string] = @[]; cache = true): CheckResult =
  ## Runs one `nim check` over `files`. `modules` are the other `.nim` files
  ## they import, directly or not: the checker reads a copy of each file, in
  ## which `import py/...` is rewritten (see `rewritePyImports`), and an
  ## imported module that is not listed is read as it is.
  ##
  ## With `cache`, a check that passed is not run again while the files,
  ## the options and the Nim compiler stay the same (`NIMTOCY_NO_CACHE=1`
  ## runs it anyway). That takes `modules` to be complete.
  let support = supportDir()
  let nim = nimExe()
  let inputs = files.mapIt(absolutePath(it)).deduplicate
  var all = inputs
  for m in modules:
    if absolutePath(m) notin all: all.add absolutePath(m)
  var sources: seq[string]
  var stamp = nim & "\n" & defines.join(" ") & "\n" & extraPaths.join("\n")
  try:
    let info = getFileInfo(nim)
    stamp.add "\n" & $info.size & " " & $info.lastWriteTime.toUnix
  except OSError: discard
  for i, f in all:
    sources.add rewritePyImports(readFile(f))[0]
    stamp.add "\n" & (if i < inputs.len: "check " else: "module ") & f &
      "\n" & $sources[^1].len & "\n" & sources[^1]
  let passed = support / ("passed-" & toHex(cast[uint64](hash(stamp))) & "-" &
    $stamp.len)
  let cached = cache and getEnv("NIMTOCY_NO_CACHE").len == 0
  if cached and fileExists(passed): return

  # A tree of its own for each run: nothing stale can satisfy an import.
  let root = support / ("run" & $getCurrentProcessId())
  removeDir(root)
  defer: removeDir(root)
  for i, f in all:
    createDir(mirrored(root, f).parentDir)
    # As the translator does, take declarations in any order. (Not for
    # every module of the run: Nim's own library does not stand it.) The
    # line this adds is taken off the positions in the messages, below.
    writeFile(mirrored(root, f), reorder & "\n" & sources[i])
  var umbrella = ""
  for i, f in inputs:
    umbrella.add "import " & mirrored(root, f).changeFileExt("").escape &
      " as nimtocyChecked" & $i & "\n"
  let target = root / "nimtocy_check_all.nim"
  writeFile(target, umbrella)

  # `from libav as lib import X`: the translator spells X as `lib.X`, but
  # Nim sees `lib` as unused; that warning is noise here.
  var args = @["check", "--hints:off", "--colors:off",
    "--warning:UnusedImport:off", "--listFullPaths:on",
    # (Nim warns, as a `User` warning, of what `codeReordering` can't do.)
    "--warning:User:off",
    # (Nim deprecates `IndexError` and others, which here are Python's.)
    "--warning:Deprecated:off",
    # (A Python exception class is an `Exception`.)
    "--warning:InheritFromException:off",
    "--import:" & (support / "nimtocy" / "cy.nim")]
  # A module is looked for where the translator looks: beside the files,
  # then in the search paths. The copies come first.
  var dirs: seq[string]
  for d in inputs.mapIt(it.parentDir) & extraPaths.mapIt(absolutePath(it)):
    if d notin dirs: dirs.add d
  # (Nim looks in the path given last first.)
  args.add "--path:" & support
  for i in countdown(dirs.high, 0): args.add "--path:" & dirs[i]
  for i in countdown(dirs.high, 0):
    args.add "--path:" & mirrored(root, dirs[i] / "x.nim").parentDir
  for d in defines: args.add "-d:" & d
  args.add target
  var (output, code) = execCmdEx(quoteShell(nim) & " " &
    args.map(quoteShell).join(" "))
  # Back to the files' own paths. (The temp dir may be reached through a
  # symlink; macOS: /var -> /private/var.)
  for f in all:
    let copy = mirrored(root, f)
    for path in [expandFilename(copy), copy]:
      var at = output.find(path & "(")
      while at >= 0:
        let open = at + path.len
        var stop = open + 1
        while stop < output.len and output[stop] in Digits: inc stop
        var fixed = f & "("
        if stop > open + 1 and stop < output.len and output[stop] == ',':
          fixed.add $(parseInt(output[open + 1 ..< stop]) - 1)
        else:
          stop = open + 1
        output = output[0 ..< at] & fixed & output[stop .. ^1]
        at = output.find(path & "(", at + fixed.len)
      output = output.replace(path, f)
  var failed: HashSet[string]
  var lines: seq[string]
  for line in output.strip.splitLines:
    if "nimtocy_check_all.nim" in line and " Error: " notin line: continue
    lines.add line
    let f = errorFile(line)
    if f.len > 0: failed.incl f
  result.output = lines.join("\n")
  result.code = code
  for f in all:
    if f in failed: result.failed.add f
  if code != 0 and result.failed.len == 0:
    result.failed = inputs   # an error that names no file of ours
  if cached and code == 0 and result.output.len == 0:
    writeFile(passed, "")

proc checkFile*(file: string; extraPaths: seq[string] = @[];
                defines: seq[string] = @[]): (string, int) =
  ## Runs `nim check` on `file`. Returns the compiler's messages (with paths
  ## pointing at `file`) and its exit code.
  let res = checkFiles(@[file], @[], extraPaths, defines, cache = false)
  (res.output, res.code)
