## `nimtocy --check`: run the real Nim checker (`nim check`) on NimToCy
## source, with `cy.nim` imported implicitly so Python types, NimToCy pragmas
## and GIL blocks are understood.

import std/[os, osproc, strutils, sequtils]

const cySource = staticRead("cy.nim")

proc fnv1a(s: string): uint32 =
  ## Only used to name the temp dir after the support module's content.
  result = 2166136261'u32
  for c in s:
    result = (result xor uint32(ord(c))) * 16777619'u32

proc supportDir(): string =
  ## Writes the embedded `cy.nim` to a private temp dir.
  result = getTempDir() / ("nimtocy-check-" & toHex(fnv1a(cySource)))
  let cy = result / "nimtocy" / "cy.nim"
  if not fileExists(cy) or readFile(cy) != cySource:
    createDir(result / "nimtocy")
    writeFile(cy, cySource)

proc validModule(m: string): bool =
  m.len > 0 and m.allCharsInSet(IdentChars + {'/'})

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
        parts[0].replace("/", ".").escape & ")"
      changed = true
    elif body.startsWith("from py/"):
      let rest = body["from py/".len .. ^1]
      let at = rest.find(" import ")
      if at < 0 or not validModule(rest[0..<at].strip): continue
      let module = rest[0..<at].strip.replace("/", ".").escape
      var lets: seq[string]
      for name in rest[at + " import ".len .. ^1].split(','):
        lets.add "let " & name.strip & " = pyImport(" & module & ")." & name.strip
      line = indent & lets.join("; ")
      changed = true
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

proc checkFile*(file: string; extraPaths: seq[string] = @[];
                defines: seq[string] = @[]): (string, int) =
  ## Runs `nim check` on `file`. Returns the compiler's messages (with paths
  ## pointing at `file`) and its exit code.
  let support = supportDir()
  let absFile = absolutePath(file)
  var target = absFile
  let (rewritten, changed) = rewritePyImports(readFile(file))
  if changed:
    target = support / "src" / extractFilename(file)
    createDir(target.parentDir)
    writeFile(target, rewritten)
  # `from libav as lib import X`: the translator spells X as `lib.X`, but
  # Nim sees `lib` as unused; that warning is noise here.
  var args = @["check", "--hints:off", "--colors:off",
    "--warning:UnusedImport:off",
    "--import:" & (support / "nimtocy" / "cy.nim"),
    "--path:" & absFile.parentDir, "--path:" & support]
  for p in extraPaths: args.add "--path:" & absolutePath(p)
  for d in defines: args.add "-d:" & d
  args.add target
  let cmd = quoteShell(nimExe()) & " " & args.map(quoteShell).join(" ")
  var (output, code) = execCmdEx(cmd)
  if changed:
    # The temp dir may be reached through a symlink (macOS: /var -> /private/var).
    output = output.replace(expandFilename(target), absFile).replace(target, absFile)
  (output.strip, code)
