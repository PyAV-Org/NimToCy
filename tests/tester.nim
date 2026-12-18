## Test runner.
##
## 1. Golden files: every `tests/cases/*.nim` and `examples/*.nim` is
##    translated and compared with `tests/expected/<name>.py|.pxd`.
##    Run with `--update` to rewrite the golden files.
## 2. Errors: every `tests/errors/*.nim` must fail with exactly the messages
##    in the matching `.expected` file.
## 3. Checker: every case and example must pass `nimtocy --check`; every
##    `tests/checkerrors/*.nim` must fail with each line of its `.expected`
##    file appearing in the output (substring match: Nim's wording varies).
## 4. Cython (when a Python with Cython is available, `$NIMTOCY_PYTHON` or
##    `python3`): every generated module must cythonize; cases that have a
##    `<name>_check.py` are compiled to an extension module and the check
##    script is run against it.
## 5. `nimc` (`--c`, docs/nim-to-c.md): every case and example must compile
##    to C, once, for the free-threaded stable ABI (abi3t: 3.15 and later).
##    When a C compiler and a Python 3.15 or later are there
##    (`$NIMTOCY_PYTHON_ABI3T`, `python3.15t`, `python3.15`), the cases are
##    built as `.abi3t.so`, with `-Wall -Werror` (and the warnings of
##    unreachable code and of a sign compare), and with each such
##    Python every one is imported and the `<name>_check.py` scripts are
##    run: the same binary, with and without the GIL. On an arm64 Mac,
##    x86-64's compiler checks the C as well. (The examples, which need a
##    library's headers, need only compile to C.) The same C is then built
##    again for two more targets, each skipped (with its own Python
##    missing): `-DPy_LIMITED_API=0x030C0000` against a 3.12's headers
##    (`$NIMTOCY_PYTHON_312`, `python3.12`; run by it, and by 3.13 and 3.14
##    too, `$NIMTOCY_PYTHON_313`/`$NIMTOCY_PYTHON_314`, when the GIL and
##    found), and the full API against a free-threaded 3.14's headers
##    (`$NIMTOCY_PYTHON_314T`, `python3.14t`).
## 6. Speed: `tests/bench/guard.nim`, built by nimc and by Cython
##    (its abi3 build, with the first such Python that has the GIL and
##    Cython), is timed in one process; nimc's must be no more than
##    `$NIMTOCY_BENCH_LIMIT` (1.2) times slower at any case. Set
##    `NIMTOCY_BENCH=0` to skip it.
##
## What runs another program (`nim check`, Cython, nimc, the C compiler,
## Python) runs as many at once as there are processors, and its results
## are shown in order. nimc is built only when a source of it is newer
## than the last build. The builds are in the temp dir, shared by testers:
## a second one stops while one runs.

import std/[os, osproc, strutils, algorithm, tables, times, exitprocs]
import ../src/nimtocy/[parse, translate, check]

let root = currentSourcePath.parentDir.parentDir
let update = "--update" in commandLineParams()
var failures = 0

proc check(ok: bool; what: string) =
  if ok:
    echo "  ok    ", what
  else:
    echo "  FAIL  ", what
    inc failures

proc showDiff(expectedPath, actual: string) =
  let tmp = getTempDir() / "nimtocy_actual.txt"
  writeFile(tmp, actual)
  discard execCmd("diff -u " & quoteShell(expectedPath) & " " & quoteShell(tmp))

proc golden(path, actual: string) =
  if update:
    if actual.len > 0: writeFile(path, actual)
    elif fileExists(path): removeFile(path)
    return
  let expected = if fileExists(path): readFile(path) else: ""
  check expected == actual, "golden " & path.relativePath(root)
  if expected != actual and fileExists(path): showDiff(path, actual)

proc sources(dir: string): seq[string] =
  for f in walkFiles(root / dir / "*.nim"): result.add f
  result.sort()

# (one tester at a time: the builds below are in shared directories)
let lockFile = getTempDir() / "nimtocy_tester.lock"
if fileExists(lockFile):
  let pid = readFile(lockFile).strip
  if pid.len > 0 and pid != $getCurrentProcessId() and
      execCmdEx("kill -0 " & pid).exitCode == 0:
    echo "another tester (process ", pid, ") is running; its builds are in ",
      getTempDir()
    quit 1
writeFile(lockFile, $getCurrentProcessId())
addExitProc(proc () = removeFile(lockFile))

let jobsDir = getTempDir() / "nimtocy_jobs"
removeDir(jobsDir)
createDir(jobsDir)
var jobCount = 0

proc runAll(cmds: seq[string]): seq[(string, int)] =
  ## Shell commands, as many at once as there are processors: what each
  ## printed (its output and errors) and its exit code, in the order given.
  result.newSeq(cmds.len)
  let n = max(1, countProcessors())
  var running: seq[(int, Process, string)]
  var next = 0
  while next < cmds.len or running.len > 0:
    while next < cmds.len and running.len < n:
      let log = jobsDir / $jobCount & ".log"
      inc jobCount
      running.add (next, startProcess("(" & cmds[next] & ") >" & quoteShell(log) &
        " 2>&1", options = {poEvalCommand}), log)
      inc next
    var finished = false
    var i = 0
    while i < running.len:
      let code = running[i][1].peekExitCode
      if code == -1:
        inc i
        continue
      running[i][1].close()
      result[running[i][0]] = (readFile(running[i][2]), code)
      running.del i
      finished = true
    if not finished: sleep 5

echo "golden files"
var generated: seq[(string, TranslateResult)]
for file in sources("tests/cases") & sources("examples"):
  let name = file.splitFile.name
  let res = translate(parseNim(readFile(file), file).tree, file.extractFilename,
    dir = file.parentDir, defines = @["nimtocyTest"])
  golden(root / "tests/expected" / name & ".py", res.py)
  golden(root / "tests/expected" / name & ".pxd", res.pxd)
  generated.add (file, res)

# The files of one run share the modules they import: a file's output must
# not depend on the files translated before it.
for i in countdown(generated.high, 0):
  let (file, first) = generated[i]
  let res = translate(parseNim(readFile(file), file).tree, file.extractFilename,
    dir = file.parentDir, defines = @["nimtocyTest"])
  check res.py == first.py and res.pxd == first.pxd,
    "same in any order " & file.relativePath(root)

echo "error reporting"
for file in sources("tests/errors"):
  var msg = ""
  try:
    discard translate(parseNim(readFile(file), file).tree, file.extractFilename,
      dir = file.parentDir)
  except TranslateError as e:
    msg = e.msg.replace(root & "/", "") & "\n"   # (an import's path)
  let expectedPath = file.changeFileExt("expected")
  if update:
    writeFile(expectedPath, msg)
    continue
  check msg == readFile(expectedPath), "errors " & file.relativePath(root)
  if msg != readFile(expectedPath): showDiff(expectedPath, msg)

echo "nim checker"
let examples = root / "examples"
type CheckJob = object
  ## One `nim check`, as the command line checks its files: with the
  ## modules they import, and which of them import each other, as the
  ## translator found them by then.
  files, modules, defines: seq[string]
  imports: Imports
  cmd: string
var checkJobs: seq[CheckJob]

proc checkLater(files, defines: seq[string]): int =
  ## A check to run with the others (see `checkResult`): its number.
  result = checkJobs.len
  var job = CheckJob(files: files, modules: importedModules(), defines: defines,
    imports: moduleImports())
  var cmd = ""
  discard checkFiles(files, job.modules, @[examples], defines, cache = false,
    imports = job.imports, runName = "job" & $result, keep = true,
    runner = proc (nim: string; args: seq[string]): (string, int) =
      cmd = quoteShell(nim)
      for a in args: cmd.add " " & quoteShell(a)
      ("", 0))
  job.cmd = cmd
  checkJobs.add job

var checkOutputs: seq[(string, int)]
proc checkResult(k: int): CheckResult =
  ## What check `k` found, of what its `nim check` printed.
  let job = checkJobs[k]
  let printed = checkOutputs[k]
  checkFiles(job.files, job.modules, @[examples], job.defines, cache = false,
    imports = job.imports, runName = "job" & $k,
    runner = proc (nim: string; args: seq[string]): (string, int) = printed)

var eachCase: seq[(string, int)]
for (file, _) in generated:
  eachCase.add (file, checkLater(@[file], @["nimtocyTest"]))
let bad = sources("tests/checkerrors")
for file in bad:
  # (for the translator to see what they import; their mistakes are the
  # checker's to find)
  try:
    discard translate(parseNim(readFile(file), file).tree,
      file.extractFilename, dir = file.parentDir)
  except TranslateError: discard
var all: seq[string]
for (file, _) in generated: all.add file
# (one `nim check` for many files, which says which of them have errors)
let together = checkLater(all & bad, @["nimtocyTest"])
var eachBad: seq[(string, int)]
for file in bad: eachBad.add (file, checkLater(@[file], @[]))
var cmds: seq[string]
for job in checkJobs: cmds.add job.cmd
checkOutputs = runAll(cmds)

for (file, k) in eachCase:
  let res = checkResult(k)
  check res.code == 0 and res.output.len == 0, "check " & file.relativePath(root)
  if res.code != 0 or res.output.len > 0: echo res.output.indent(8)
block:
  let res = checkResult(together)
  check res.code != 0 and res.failed == bad, "check all the files in one run"
  if res.failed != bad: echo res.output.indent(8)
for (file, k) in eachBad:
  let res = checkResult(k)
  let (output, code) = (res.output, res.code)
  let expectedPath = file.changeFileExt("expected")
  if update:
    var lines: seq[string]
    for line in output.splitLines:
      if " Error: " in line and "has no type" notin line:
        # Keep `file(line, col) Error: summary`, without directories.
        var l = line.split(" [")[0].split(" for type")[0]
        let at = l.find(".nim(")
        l = l[l.rfind('/', 0, at) + 1 .. ^1]
        if l notin lines: lines.add l
    writeFile(expectedPath, lines.join("\n") & "\n")
    continue
  var missing: seq[string]
  for want in readFile(expectedPath).strip.splitLines:
    if want notin output: missing.add want
  check code != 0 and missing.len == 0, "check errors " & file.relativePath(root)
  for m in missing: echo "        missing: ", m

echo "cython"
const cythonVersion = "3.3.2"   # the version generated code is tested against
let python = getEnv("NIMTOCY_PYTHON", "python3")
let probe = execCmdEx(quoteShell(python) &
  " -c \"import Cython; print(Cython.__version__)\"")
if probe.exitCode != 0:
  echo "  skip  (no Cython for ", python, "; set NIMTOCY_PYTHON)"
elif probe.output.strip != cythonVersion:
  check false, "Cython " & cythonVersion & " required, " & python & " has " &
    probe.output.strip
else:
  let build = getTempDir() / "nimtocy_build"
  removeDir(build)
  createDir(build)
  # Write everything first: modules cimport each other (e.g. libav.pxd).
  for (file, res) in generated:
    let name = file.splitFile.name
    if res.py.len > 0: writeFile(build / name & ".py", res.py)
    if res.pxd.len > 0: writeFile(build / name & ".pxd", res.pxd)
  # Every module is built before any check runs: a check may import the
  # others.
  var names, cmds, checks: seq[string]
  for (file, res) in generated:
    if res.py.len == 0: continue   # declarations only: used via cimport
    let name = file.splitFile.name
    let checkScript = file.parentDir / name & "_check.py"
    if fileExists(checkScript):
      copyFile(checkScript, build / name & "_check.py")
      cmds.add "cd " & quoteShell(build) & " && " & quoteShell(python) &
        " -m Cython.Build.Cythonize -3 -q -i " & name &
        ".py >/dev/null 2>build_" & name & ".log"
      checks.add "cd " & quoteShell(build) & " && " & quoteShell(python) &
        " " & name & "_check.py"
    else:
      cmds.add "cd " & quoteShell(build) & " && " & quoteShell(python) &
        " -m cython -3 -I . " & name & ".py"
      checks.add ""
    names.add name
  let builds = runAll(cmds)
  var checkCmds: seq[string]
  for i, c in checks:
    if c.len > 0 and builds[i][1] == 0: checkCmds.add c
  let checked = runAll(checkCmds)
  var k = 0
  for i, name in names:
    var (output, code) = builds[i]
    if checks[i].len > 0 and code == 0:
      (output, code) = checked[k]
      inc k
    check code == 0, "cython " & name
    if code != 0:
      echo output.indent(8)
      let log = build / "build_" & name & ".log"
      if fileExists(log): echo readFile(log).indent(8)

echo "nimc"
block nimcStep:
  # the cases, of which each group's modules use each other (in one run)
  const nimcCases = ["cints", "carrays", "scalars", "plain", "objects",
    "raising", "calls", "comprehensions", "counters", "dispatch", "specials",
    "iters", "pyclasses", "statics", "hooks", "pyextras", "docs", "closures",
    "idioms", "classes", "blocks", "literals", "forms", "gaps", "narrow",
    "features", "fastpaths", "enumsets", "asciicase", "algorithms", "compiletime", "seqs",
    "cursors", "objtuples"]
  const nimcGroups = [@["mods_base", "mods_use"], @["ring_a", "ring_b"],
    @["shapes", "tiles", "shapes_use"], @["cnums", "cnums_use"],
    @["ways", "ways_use"]]
  let nbuild = getTempDir() / "nimtocy_nimc"
  removeDir(nbuild)
  createDir(nbuild / "out")
  # (built again only when a source of it is newer: it takes a while)
  let nimcExe = getTempDir() / ("nimtocy_nimc_bin-" & NimVersion) / "nimc"
  var stale = not fileExists(nimcExe)
  if not stale:
    let built = getLastModificationTime(nimcExe)
    for f in walkDirRec(root / "src"):
      if getLastModificationTime(f) > built:
        stale = true
        break
  if stale:
    createDir(nimcExe.parentDir)
    let (bout, bcode) = execCmdEx("nim c --hints:off -d:release -o:" &
      quoteShell(nimcExe) & " " & quoteShell(root / "src/nimc.nim"))
    check bcode == 0, "build nimc"
    if bcode != 0:
      echo bout.indent(8)
      break nimcStep
  else: check true, "nimc built already"
  let nimRoot = findExe("nim").expandFilename.parentDir.parentDir
  var compiler = ""   # the nimble package of the compiler's sources
  for d in walkDirs(getHomeDir() / ".nimble/pkgs2/nim-" & NimVersion & "-*"):
    compiler = d
  let env = if compiler.len > 0 and not dirExists(nimRoot / "dist"):
              "NIMROOT=" & quoteShell(compiler) & " " else: ""
  const exampleNames = ["libav", "codec_context", "filters"]
  var groups: seq[seq[string]]
  for name in nimcCases: groups.add @[name]
  groups.add nimcGroups
  var nimcCmds: seq[string]
  for ex in exampleNames:
    nimcCmds.add env & quoteShell(nimcExe) &
      " -d:nimtocyTest -p:" & quoteShell(examples) & " --outdir:" &
      quoteShell(nbuild / "examples") & " " & quoteShell(examples / ex & ".nim")
  for group in groups:
    var srcs = ""
    for name in group:
      srcs.add " " & quoteShell(root / "tests/cases" / name & ".nim")
    nimcCmds.add env & quoteShell(nimcExe) &
      " -d:nimtocyTest --outdir:" & quoteShell(nbuild / "out") & srcs
  let nimcRuns = runAll(nimcCmds)
  for i, ex in exampleNames:
    let (xout, xcode) = nimcRuns[i]
    check xcode == 0, "nimc " & ex
    if xcode != 0: echo xout.indent(8)
  var cases: seq[string]   # (those whose C nimc wrote)
  for i, group in groups:
    let (gout, gcode) = nimcRuns[exampleNames.len + i]
    check gcode == 0, "nimc " & group.join(" ")
    if gcode == 0: cases.add group
    else: echo gout.indent(8)
  # Pythons that load the free-threaded stable ABI: 3.15 and later.
  var pythons: seq[string]
  var includeDir = ""
  for candidate in [getEnv("NIMTOCY_PYTHON_ABI3T"), "python3.15t", "python3.15"]:
    if candidate.len == 0: continue
    let (output, code) = execCmdEx(quoteShell(candidate) & " -c \"import sys, " &
      "sysconfig; print(int(sys.version_info >= (3, 15)), " &
      "sysconfig.get_paths()['include'])\"")
    let parts = output.strip.split(' ', 1)
    if code != 0 or parts.len != 2 or parts[0] != "1": continue
    if includeDir.len == 0: includeDir = parts[1]
    pythons.add candidate
  let cc = getEnv("CC", "cc")
  when defined(windows):
    echo "  skip  (building the modules: not on Windows)"
    break nimcStep
  if pythons.len == 0 or execCmdEx(quoteShell(cc) & " --version").exitCode != 0:
    echo "  skip  (building the modules: needs a C compiler and Python 3.15;",
      " set NIMTOCY_PYTHON_ABI3T)"
    break nimcStep
  let shared = when defined(macosx): "-shared -undefined dynamic_lookup"
               else: "-shared -fPIC"
  const x86 = defined(macosx) and hostCPU == "arm64"
    # (and as x86-64's compiler sees it, whose C differs: a `va_list` is an
    # array there)
  var ccCmds: seq[string]
  for name in cases:
    let c = nbuild / "out" / name & ".c"
    ccCmds.add quoteShell(cc) & " " & shared &
      " -O1 -Wall -Wsign-compare -Wunreachable-code -Werror -Wno-unused -I" & quoteShell(includeDir) &
      " -o " & quoteShell(nbuild / "out" / name & ".abi3t.so") & " " & quoteShell(c)
    if x86:
      ccCmds.add quoteShell(cc) & " -arch x86_64 " &
        "-fsyntax-only -Wall -Wsign-compare -Wunreachable-code -Werror -Wno-unused -I" & quoteShell(includeDir) &
        " " & quoteShell(c)
  let ccRuns = runAll(ccCmds)
  var built: seq[string]
  let per = if x86: 2 else: 1
  for i, name in cases:
    let (cout, ccode) = ccRuns[i * per]
    check ccode == 0, "cc " & name
    if ccode == 0: built.add name
    else: echo cout.indent(8)
    if x86:
      let (xout, xcode) = ccRuns[i * per + 1]
      check xcode == 0, "cc x86_64 " & name
      if xcode != 0: echo xout.indent(8)
  var runs: seq[(string, string)]   # (a Python, a module)
  var runCmds: seq[string]
  for python in pythons:
    for name in built:
      let checkScript = root / "tests/cases" / name & "_check.py"
      let cmd =
        if fileExists(checkScript): quoteShell(python) & " " & quoteShell(checkScript)
        else: quoteShell(python) & " -c \"import " & name & "\""
      # (the check script is not in the build directory, the modules are)
      runs.add (python, name)
      runCmds.add "cd " & quoteShell(nbuild / "out") &
        " && PYTHONPATH=. PYTHONDONTWRITEBYTECODE=1 " & cmd
  for i, (output, code) in runAll(runCmds):
    check code == 0, runs[i][0].extractFilename & " " & runs[i][1]
    if code != 0: echo output.indent(8)

  # Target 2: -DPy_LIMITED_API=0x030C0000 against 3.12 headers, run by
  # 3.12 itself and (if there, the GIL) by 3.13 and 3.14 too.
  block target312:
    var py312, inc312 = ""
    for candidate in [getEnv("NIMTOCY_PYTHON_312"), "python3.12"]:
      if candidate.len == 0: continue
      let (output, code) = execCmdEx(quoteShell(candidate) &
        " -c \"import sys, sysconfig; print(int(sys.version_info >= (3, 12) " &
        "and not sysconfig.get_config_var('Py_GIL_DISABLED')), " &
        "sysconfig.get_paths()['include'])\"")
      let parts = output.strip.split(' ', 1)
      if code != 0 or parts.len != 2 or parts[0] != "1": continue
      py312 = candidate
      inc312 = parts[1]
      break
    if py312.len == 0:
      echo "  skip  (target 2: needs a 3.12 Python; set NIMTOCY_PYTHON_312)"
      break target312
    var pythons312 = @[py312]
    var seen312 = @[findExe(py312).expandFilename]
    for candidate in [getEnv("NIMTOCY_PYTHON_313"), "python3.13",
                      getEnv("NIMTOCY_PYTHON_314"), "python3.14"]:
      if candidate.len == 0: continue
      let found = findExe(candidate)
      let resolved = if found.len > 0: found.expandFilename else: ""
      if resolved.len == 0 or resolved in seen312: continue
      seen312.add resolved
      let (output, code) = execCmdEx(quoteShell(candidate) &
        " -c \"import sys, sysconfig; print(int(sys.version_info >= (3, 12) " &
        "and not sysconfig.get_config_var('Py_GIL_DISABLED')))\"")
      if code == 0 and output.strip == "1": pythons312.add candidate
    let dir312 = nbuild / "out312"
    createDir(dir312)
    var ccCmds312: seq[string]
    for name in built:
      ccCmds312.add quoteShell(cc) & " " & shared &
        " -O1 -Wall -Wsign-compare -Wunreachable-code -Werror -Wno-unused " &
        "-DPy_LIMITED_API=0x030C0000 -I" & quoteShell(inc312) & " -o " &
        quoteShell(dir312 / name & ".so") & " " &
        quoteShell(nbuild / "out" / name & ".c")
    let ccRuns312 = runAll(ccCmds312)
    var built312: seq[string]
    for i, name in built:
      let (cout, ccode) = ccRuns312[i]
      check ccode == 0, "cc(3.12) " & name
      if ccode == 0: built312.add name
      else: echo cout.indent(8)
    var runs312: seq[(string, string)]
    var runCmds312: seq[string]
    for python in pythons312:
      for name in built312:
        let checkScript = root / "tests/cases" / name & "_check.py"
        let cmd =
          if fileExists(checkScript): quoteShell(python) & " " & quoteShell(checkScript)
          else: quoteShell(python) & " -c \"import " & name & "\""
        runs312.add (python, name)
        runCmds312.add "cd " & quoteShell(dir312) &
          " && PYTHONPATH=. PYTHONDONTWRITEBYTECODE=1 " & cmd
    for i, (output, code) in runAll(runCmds312):
      check code == 0, runs312[i][0].extractFilename & " " & runs312[i][1]
      if code != 0: echo output.indent(8)

  # Target 3: the full API, no limited macro, against free-threaded 3.14
  # headers (Py_GIL_DISABLED): a 3.14t build, run by 3.14t itself.
  block target314t:
    var py314t, inc314t = ""
    for candidate in [getEnv("NIMTOCY_PYTHON_314T"), "python3.14t"]:
      if candidate.len == 0: continue
      let (output, code) = execCmdEx(quoteShell(candidate) &
        " -c \"import sys, sysconfig; print(int(sys.version_info >= (3, 14) " &
        "and bool(sysconfig.get_config_var('Py_GIL_DISABLED'))), " &
        "sysconfig.get_paths()['include'])\"")
      let parts = output.strip.split(' ', 1)
      if code != 0 or parts.len != 2 or parts[0] != "1": continue
      py314t = candidate
      inc314t = parts[1]
      break
    if py314t.len == 0:
      echo "  skip  (target 3: needs a free-threaded 3.14; set NIMTOCY_PYTHON_314T)"
      break target314t
    let dir314t = nbuild / "out314t"
    createDir(dir314t)
    var ccCmds314t: seq[string]
    for name in built:
      ccCmds314t.add quoteShell(cc) & " " & shared &
        " -O1 -Wall -Wsign-compare -Wunreachable-code -Werror -Wno-unused -I" &
        quoteShell(inc314t) & " -o " & quoteShell(dir314t / name & ".so") & " " &
        quoteShell(nbuild / "out" / name & ".c")
    let ccRuns314t = runAll(ccCmds314t)
    var built314t: seq[string]
    for i, name in built:
      let (cout, ccode) = ccRuns314t[i]
      check ccode == 0, "cc(3.14t) " & name
      if ccode == 0: built314t.add name
      else: echo cout.indent(8)
    var runCmds314t: seq[string]
    for name in built314t:
      let checkScript = root / "tests/cases" / name & "_check.py"
      let cmd =
        if fileExists(checkScript): quoteShell(py314t) & " " & quoteShell(checkScript)
        else: quoteShell(py314t) & " -c \"import " & name & "\""
      runCmds314t.add "cd " & quoteShell(dir314t) &
        " && PYTHONPATH=. PYTHONDONTWRITEBYTECODE=1 " & cmd
    for i, (output, code) in runAll(runCmds314t):
      check code == 0, py314t.extractFilename & " " & built314t[i]
      if code != 0: echo output.indent(8)

  echo "speed"
  if getEnv("NIMTOCY_BENCH") == "0":
    echo "  skip  (NIMTOCY_BENCH=0)"
    break nimcStep
  # a 3.15 with the GIL and the Cython the tests want
  var bpy, binc = ""
  for python in pythons:
    let (output, code) = execCmdEx(quoteShell(python) & " -c \"import " &
      "sysconfig, Cython; print(sysconfig.get_config_var('Py_GIL_DISABLED')" &
      " or 0, Cython.__version__, sysconfig.get_paths()['include'])\"")
    let parts = output.strip.split(' ', 2)
    if code == 0 and parts.len == 3 and parts[0] == "0" and
        parts[1] == cythonVersion:
      bpy = python
      binc = parts[2]
      break
  if bpy.len == 0:
    echo "  skip  (needs a Python 3.15 with the GIL and Cython ",
      cythonVersion, ")"
    break nimcStep
  let bench = getTempDir() / "nimtocy_bench"
  removeDir(bench)
  createDir(bench / "c")
  createDir(bench / "cython")
  let src = root / "tests/bench/guard.nim"
  let res = translate(parseNim(readFile(src), src).tree, "guard.nim",
    dir = src.parentDir)
  let (nout, ncode) = execCmdEx(env & quoteShell(nimcExe) & " --outdir:" &
    quoteShell(bench / "c") & " " & quoteShell(src))
  check ncode == 0, "nimc guard"
  if ncode != 0:
    echo nout.indent(8)
    break nimcStep
  writeFile(bench / "cython/guard.py", res.py)
  writeFile(bench / "cython/guard.pxd", res.pxd)
  let flags = " " & shared & " -O2 -I" & quoteShell(binc) & " -o "
  let (output, code) = execCmdEx(
    quoteShell(cc) & flags & quoteShell(bench / "c/guard.abi3t.so") &
      " " & quoteShell(bench / "c/guard.c") & " && cd " &
      quoteShell(bench / "cython") & " && " & quoteShell(bpy) &
      " -m cython -3 guard.py && " & quoteShell(cc) &
      " -DCYTHON_LIMITED_API=1 -DPy_LIMITED_API=0x030F0000 -w" & flags &
      "guard.abi3.so guard.c && " & quoteShell(bpy) & " " &
      quoteShell(root / "tests/bench/guard_run.py") & " " &
      getEnv("NIMTOCY_BENCH_LIMIT", "1.2") & " " &
      quoteShell(bench / "c") & " " & quoteShell(bench / "cython"))
  check code == 0, "nimc's C no slower than Cython"
  echo output.strip(leading = false)

if failures > 0:
  echo failures, " failure(s)"
  quit 1
echo "all tests passed"
