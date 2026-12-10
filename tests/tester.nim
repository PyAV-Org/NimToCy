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

import std/[os, osproc, strutils, algorithm]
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
    msg = e.msg & "\n"
  let expectedPath = file.changeFileExt("expected")
  if update:
    writeFile(expectedPath, msg)
    continue
  check msg == readFile(expectedPath), "errors " & file.relativePath(root)
  if msg != readFile(expectedPath): showDiff(expectedPath, msg)

echo "nim checker"
let examples = root / "examples"
proc checkOne(file: string; defines: seq[string]): (string, int) =
  ## As the command line checks a file: with the modules it imports, and
  ## which of them import each other, as the translator found them.
  let res = checkFiles(@[file], importedModules(), @[examples], defines,
    cache = false, imports = moduleImports())
  (res.output, res.code)

for (file, _) in generated:
  let (output, code) = checkOne(file, @["nimtocyTest"])
  check code == 0 and output.len == 0, "check " & file.relativePath(root)
  if code != 0 or output.len > 0: echo output.indent(8)
block:
  # One `nim check` for many files, which says which of them have errors.
  let bad = sources("tests/checkerrors")
  var files: seq[string]
  for (file, _) in generated: files.add file
  for file in bad:
    # (for the translator to see what they import; their mistakes are the
    # checker's to find)
    try:
      discard translate(parseNim(readFile(file), file).tree,
        file.extractFilename, dir = file.parentDir)
    except TranslateError: discard
  let res = checkFiles(files & bad, importedModules(), @[examples],
    @["nimtocyTest"], cache = false, imports = moduleImports())
  check res.code != 0 and res.failed == bad, "check all the files in one run"
  if res.failed != bad: echo res.output.indent(8)
for file in sources("tests/checkerrors"):
  let (output, code) = checkOne(file, @[])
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
  for (file, res) in generated:
    if res.py.len == 0: continue   # declarations only: used via cimport
    let name = file.splitFile.name
    let checkScript = file.parentDir / name & "_check.py"
    var cmd: string
    if fileExists(checkScript):
      copyFile(checkScript, build / name & "_check.py")
      cmd = "cd " & quoteShell(build) & " && " & quoteShell(python) &
        " -m Cython.Build.Cythonize -3 -q -i " & name &
        ".py >/dev/null 2>build_" & name & ".log && " & quoteShell(python) &
        " " & name & "_check.py"
    else:
      cmd = "cd " & quoteShell(build) & " && " & quoteShell(python) &
        " -m cython -3 -I . " & name & ".py"
    let (output, code) = execCmdEx(cmd)
    check code == 0, "cython " & name
    if code != 0:
      echo output.indent(8)
      let log = build / "build_" & name & ".log"
      if fileExists(log): echo readFile(log).indent(8)

if failures > 0:
  echo failures, " failure(s)"
  quit 1
echo "all tests passed"
