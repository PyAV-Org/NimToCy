## The C of every system Python runs on, from one file: nimext checks and
## emits a module once for each (`targets`), as Nim compiles it there, and
## merges their C line by line. What they share is written once; what
## differs is under `#if`, for each system the C it compiled. (A `when`
## that names a system is then each system's, as in Nim.)

import std/[strutils, sequtils]

const libModules* = ["monotimes", "times", "winlean", "os", "ospaths2", "osseps",
  "pathnorm", "oscommon", "envvars", "osappdirs", "oserrors", "osfiles", "osdirs",
  "ossymlinks", "widestrs", "posix", "win_setenv", "syncio", "cmdline",
  "osproc", "streams", "strtabs", "cpuinfo", "streamwrapper", "parseopt",
  "terminal"]
  ## Modules of Nim's library whose procs, generic or not, nimext compiles
  ## from their Nim, as the module's own, where it uses them (see emit.nim's
  ## `libProc`). Each tests the system: a module that imports one is each
  ## system's.

const plainLibModules* = ["strutils", "parseutils", "strimpl", "ntpath", "tables",
  "tableimpl", "hashcommon", "hashes", "endians", "sets", "setimpl", "options", "sequtils", "algorithm", "colors", "math",
  "bitops", "bitops_utils", "countbits_impl"]
  ## Modules of Nim's library whose procs nimext compiles from their Nim too,
  ## as `libModules`', but whose C is every system's.

const targets* = ["windows", "macosx", "linux"]
  ## The systems, as Nim's `--os` names them: Linux's C is every other
  ## Unix's too.

proc cCondition(os: string): string =
  ## The C preprocessor's test of a system of `targets`.
  case os
  of "windows": "defined(_WIN32)"
  of "macosx": "defined(__APPLE__)"
  else: "(!defined(_WIN32) && !defined(__APPLE__))"

const cpus* = ["amd64", "arm64", "i386", "arm", "riscv64"]
  ## The processors, as Nim's `--cpu` names them, that a module which tests
  ## the processor it is compiled for (`sizeof(int)`, `defined(amd64)`,
  ## `hostCPU`) is compiled for, each: amd64's C is every other's.

proc cpusOf*(os: string): seq[string] =
  ## The processors Python runs on with the system `os` ("" for any).
  case os
  of "windows": @["amd64", "arm64", "i386"]
  of "macosx": @["amd64", "arm64"]
  else: @cpus   # (Linux's: riscv64 too)

proc cpuCondition(cpu: string): string =
  ## The C preprocessor's test of a processor of `cpus`.
  const arm64 = "(defined(__aarch64__) || defined(_M_ARM64))"
  const i386 = "(defined(__i386__) || defined(_M_IX86))"
  const arm = "(defined(__arm__) || defined(_M_ARM))"
  const riscv64 = "(defined(__riscv) && __riscv_xlen == 64)"
  case cpu
  of "arm64": arm64
  of "i386": i386
  of "arm": arm
  of "riscv64": riscv64
  else: "(!" & arm64 & " && !" & i386 & " && !" & arm & " && !" & riscv64 & ")"

type Target* = tuple[os, cpu: string]
  ## A system and processor nimext compiles a module for: "" for either is
  ## any (the module tests only the other).

proc label*(t: Target): string =
  ## `windows`, `i386`, `windows/i386`: as nimext tells it.
  if t.os.len > 0 and t.cpu.len > 0: t.os & "/" & t.cpu
  else: t.os & t.cpu

proc condition(t: Target): string =
  var parts: seq[string]
  if t.os.len > 0: parts.add cCondition(t.os)
  if t.cpu.len > 0: parts.add cpuCondition(t.cpu)
  if parts.len == 1: parts[0] else: "(" & parts.join(" && ") & ")"

proc importsCompiler(text: string): bool =
  ## Whether a module imports one of Nim's compiler's (`compiler/ast`),
  ## which nimext compiles from its Nim: what tests the system and the
  ## processor, so the module's C is each one's.
  for line in text.splitLines:
    let l = line.strip
    if (l.startsWith("import ") or l.startsWith("from ")) and
        "compiler/" in l.replace(" ", ""):
      return true

const cpuNames = ["amd64", "x8664", "i386", "x86", "arm", "arm64", "aarch64",
                  "cpu16", "cpu32", "cpu64", "powerpc", "powerpc64", "powerpc64el",
                  "riscv32", "riscv64", "mips", "mipsel", "mips64", "mips64el",
                  "sparc", "sparc64", "s390x", "wasm32", "littleendian", "bigendian"]

proc dependsOnCpu*(text: string): bool =
  ## Whether a module's Nim tests the processor it is compiled for (a
  ## `when` of `sizeof(int)`, `defined(amd64)`, `hostCPU`, `high(int)`):
  ## then its C is each processor's.
  if importsCompiler(text): return true
  let flat = text.multiReplace((" ", ""), ("\t", ""))
  for form in ["sizeof(int)", "sizeof(uint)", "sizeof(pointer)", "sizeof(ByteAddress)",
               "sizeof(csize_t)", "int.sizeof", "uint.sizeof", "pointer.sizeof",
               "high(int)", "int.high", "low(int)", "int.low", "high(uint)", "uint.high",
               "cpuEndian"]:
    var at = flat.find(form)
    while at >= 0:
      if at == 0 or flat[at - 1] notin IdentChars: return true
      at = flat.find(form, at + 1)
  var at = text.find("defined(")
  while at >= 0:
    var k = at + "defined(".len
    while k < text.len and text[k] == ' ': inc k
    var name = ""
    while k < text.len and text[k] in IdentChars:
      name.add text[k]
      inc k
    if name.normalize.replace("_", "") in cpuNames and
        (at == 0 or text[at - 1] notin IdentChars):
      return true
    at = text.find("defined(", at + 1)
  at = text.find("hostCPU")
  while at >= 0:
    if (at == 0 or text[at - 1] notin IdentChars) and
        (at + 7 >= text.len or text[at + 7] notin IdentChars):
      return true
    at = text.find("hostCPU", at + 1)
  false

const systemNames = ["windows", "posix", "unix", "macosx", "macos", "osx", "linux",
                     "bsd", "freebsd", "openbsd", "netbsd", "android"]

proc dependsOnSystem*(text: string): bool =
  ## Whether a module's Nim tests the system it is compiled for (a `when`
  ## of `defined(windows)`, `hostOS`): then its C is each system's.
  var at = text.find("defined(")
  while at >= 0:
    var k = at + "defined(".len
    while k < text.len and text[k] == ' ': inc k
    var name = ""
    while k < text.len and text[k] in IdentChars:
      name.add text[k]
      inc k
    if name.normalize in systemNames and
        (at == 0 or text[at - 1] notin IdentChars):
      return true
    at = text.find("defined(", at + 1)
  if importsCompiler(text): return true
  for line in text.splitLines:
    # (an import of one of `libModules`)
    let l = line.strip
    if not (l.startsWith("import ") or l.startsWith("from ")): continue
    for m in libModules:
      var k = l.find(m)
      while k >= 0:
        if (k == 0 or l[k - 1] notin IdentChars) and
            (k + m.len >= l.len or l[k + m.len] notin IdentChars):
          return true
        k = l.find(m, k + 1)
  at = text.find("hostOS")
  while at >= 0:
    if (at == 0 or text[at - 1] notin IdentChars) and
        (at + 6 >= text.len or text[at + 6] notin IdentChars):
      return true
    at = text.find("hostOS", at + 1)
  false

proc units(text: string): seq[string] =
  ## The C's lines, one with the lines a `\` at its end continues (one
  ## `#define`), so that no `#if` falls inside one.
  var cur = ""
  var open = false
  for line in text.split('\n'):
    if open: cur.add "\n" & line else: cur = line
    open = line.endsWith("\\")
    if not open: result.add cur
  if open: result.add cur

proc lcs(a, b: seq[string]): seq[(int, int)] =
  ## The pairs of lines of `a` and `b` that a shortest edit keeps
  ## (Myers'), in order.
  let n = a.len
  let m = b.len
  let max = n + m
  var v = newSeq[int](2 * max + 2)
  var trace: seq[seq[int]]
  block search:
    for d in 0 .. max:
      trace.add v
      for k in countup(-d, d, 2):
        var x = if k == -d or k != d and v[max + k - 1] < v[max + k + 1]: v[max + k + 1]
                else: v[max + k - 1] + 1
        var y = x - k
        while x < n and y < m and a[x] == b[y]:
          inc x
          inc y
        v[max + k] = x
        if x >= n and y >= m: break search
  # (back through the trace, from the end)
  var x = n
  var y = m
  var pairs: seq[(int, int)]
  for d in countdown(trace.len - 1, 0):
    let v = trace[d]
    let k = x - y
    let prevK = if k == -d or k != d and v[max + k - 1] < v[max + k + 1]: k + 1 else: k - 1
    let prevX = v[max + prevK]
    let prevY = prevX - prevK
    while x > prevX and y > prevY:
      dec x
      dec y
      pairs.add (x, y)
    if d > 0:
      x = prevX
      y = prevY
  for i in countdown(pairs.high, 0): result.add pairs[i]

type Line = object
  text: string
  on: seq[bool]   ## which of `targets` have it

proc balanced(lines: seq[Line]; i, j: int): bool =
  ## Whether lines `i ..< j` open as many preprocessor conditionals as
  ## they close, none closed before it opens: then `#if` may hold them.
  var depth = 0
  for k in i ..< j:
    let t = lines[k].text.strip
    if t.startsWith("#if"): inc depth
    elif t.startsWith("#endif"):
      dec depth
      if depth < 0: return false
  depth == 0

proc covering(on: seq[Target]; has: seq[bool]): string =
  ## The C test of the targets of `on` that `has` marks: a system whose
  ## processors all are, by its test alone, and a processor of every
  ## system's so too.
  var tests: seq[string]
  var covered = newSeq[bool](on.len)
  proc group(os, cpu: string): bool =
    # (every target of the system `os`, or of the processor `cpu`, is had)
    var any = false
    for i, t in on:
      if os.len > 0 and t.os == os or cpu.len > 0 and t.cpu == cpu:
        if not has[i]: return false
        any = true
    any
  var oses, cpusSeen: seq[string]
  for t in on:
    if t.os notin oses: oses.add t.os
    if t.cpu notin cpusSeen: cpusSeen.add t.cpu
  if oses.len > 1 and cpusSeen.len > 1:
    for o in oses:
      if group(o, ""):
        tests.add cCondition(o)
        for i, t in on:
          if t.os == o: covered[i] = true
    for c in cpusSeen:
      var rest = false
      for i, t in on:
        if t.cpu == c and not covered[i]: rest = true
      if rest and group("", c):
        tests.add cpuCondition(c)
        for i, t in on:
          if t.cpu == c: covered[i] = true
  for i, t in on:
    if has[i] and not covered[i]: tests.add condition(t)
  tests.join(" || ")

proc mergeSystems*(texts: seq[string]; on: seq[Target]): string =
  ## One C of `texts`, the C of a module for each of `on`, in that order.
  var merged: seq[Line]
  for u in units(texts[0]):
    var on = newSeq[bool](texts.len)
    on[0] = true
    merged.add Line(text: u, on: on)
  for t in 1 ..< texts.len:
    let b = units(texts[t])
    let pairs = lcs(merged.mapIt(it.text), b)
    var next: seq[Line]
    var i = 0
    var j = 0
    for (pi, pj) in pairs & @[(merged.len, b.len)]:
      while i < pi:
        next.add merged[i]
        inc i
      while j < pj:
        var on = newSeq[bool](texts.len)
        on[t] = true
        next.add Line(text: b[j], on: on)
        inc j
      if pi < merged.len:
        var l = merged[pi]
        l.on[t] = true
        next.add l
        i = pi + 1
        j = pj + 1
    merged = next
  # (each run of lines of the same systems, under `#if` if not all have it)
  var outLines: seq[string]
  var i = 0
  while i < merged.len:
    var j = i
    while j < merged.len and merged[j].on == merged[i].on: inc j
    if merged[i].on.allIt(it):
      for k in i ..< j: outLines.add merged[k].text
    else:
      if not balanced(merged, i, j):
        # (a conditional that the systems open and close in different
        # places: each system's whole C, under its own `#if`)
        var whole: seq[string]
        for t, text in texts:
          whole.add (if t == 0: "#if " else: "#elif ") & condition(on[t])
          whole.add text.strip(leading = false)
        whole.add "#endif"
        return whole.join("\n") & "\n"
      outLines.add "#if " & covering(on, merged[i].on)
      for k in i ..< j: outLines.add merged[k].text
      outLines.add "#endif"
    i = j
  outLines.join("\n")
