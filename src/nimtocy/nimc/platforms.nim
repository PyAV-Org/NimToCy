## The C of every system Python runs on, from one file: nimc checks and
## emits a module once for each (`targets`), as Nim compiles it there, and
## merges their C line by line. What they share is written once; what
## differs is under `#if`, for each system the C it compiled. (A `when`
## that names a system is then each system's, as in Nim.)

import std/[strutils, sequtils]

const libModules* = ["monotimes", "times", "winlean"]
  ## Modules of Nim's library whose procs, generic or not, nimc compiles
  ## from their Nim, as the module's own, where it uses them (see emit.nim's
  ## `libProc`). Each tests the system: a module that imports one is each
  ## system's.

const plainLibModules* = ["strutils", "parseutils", "strimpl"]
  ## Modules of Nim's library whose procs nimc compiles from their Nim too,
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

proc mergeSystems*(texts: seq[string]): string =
  ## One C of `texts`, each `targets`' C of a module, in that order.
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
          whole.add (if t == 0: "#if " else: "#elif ") & cCondition(targets[t])
          whole.add text.strip(leading = false)
        whole.add "#endif"
        return whole.join("\n") & "\n"
      var conds: seq[string]
      for t, on in merged[i].on:
        if on: conds.add cCondition(targets[t])
      outLines.add "#if " & conds.join(" || ")
      for k in i ..< j: outLines.add merged[k].text
      outLines.add "#endif"
    i = j
  outLines.join("\n")
