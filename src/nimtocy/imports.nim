## The modules a run's files import, read from their source alone: what
## the checker needs to know before Nim reads them (see `checkFiles`).
## Each file named or imported is parsed once; `import std/...`,
## `nimtocy/...`, `cython` and `py/...` are not files of the project, and
## a module found in no search path is C's (`libc/stdint`), not read.
##
## A `when` whose condition is `defined(X)`, `true`, `false` or
## `isMainModule` (false: an extension module is imported), joined by
## `not`, `and` and `or`, takes the branch Nim would; any other condition
## takes all its branches, as the checker then reads the imports of
## each.

import std/[os, strutils, tables, sequtils]
import compiler/[ast, idents]
import ./parse, ./check

type
  Scan = object
    paths: seq[string]
    defines: seq[string]

var loaded: seq[string]
var included: seq[string]
var sites: Imports
var done: Table[string, bool]

proc importedModules*(): seq[string] =
  ## The files of every module imported so far, directly or through
  ## another module, by the files scanned.
  loaded

proc includedModules*(): seq[string] =
  ## The files that a module scanned so far `include`s: parts of that
  ## module, which need not stand on their own.
  included

proc moduleImports*(): Imports =
  ## For each module scanned so far, by file: the line of each of its
  ## import statements that names a `.nim` module, and that module's file.
  sites

proc identText(n: PNode): string =
  case n.kind
  of nkIdent: result = n.ident.s
  of nkAccQuoted:
    for c in n: result.add identText(c)
  of nkPostfix: result = identText(n[1])
  else: discard

proc modulePath(n: PNode): seq[string] =
  case n.kind
  of nkIdent, nkAccQuoted: @[identText(n)]
  of nkStrLit..nkTripleStrLit: n.strVal.split('/')
  of nkInfix:
    if identText(n[0]) == "/": modulePath(n[1]) & modulePath(n[2]) else: @[]
  of nkDotExpr: modulePath(n[0]) & modulePath(n[1])
  else: @[]

proc unaliased(n: PNode): PNode =
  if n.kind == nkInfix and identText(n[0]) == "as": n[1] else: n

proc findModule(s: Scan; dir: string; path: seq[string]): string =
  ## The `.nim` file of a module the project has, or "".
  if path.len == 0 or path[0] in ["std", "nimtocy", "py"] or
      path == @["cython"]:
    return ""
  let rel = path.join($DirSep) & ".nim"
  for d in @[dir] & s.paths:
    if fileExists(d / rel): return absolutePath(d / rel)

var targetOS* = ""
  ## The system the C is for, as Nim's `--os` names it (`windows`,
  ## `macosx`, `linux`), or "" for the host's.

proc hostDefined(name: string): bool =
  ## The platform symbols Nim defines for the target (as `defined` sees
  ## them when the checker runs for it): the host's, or `targetOS`'s.
  if targetOS.len > 0:
    let os = targetOS.normalize
    return case name.normalize
      of "posix", "unix": os != "windows"
      of "windows": os == "windows"
      of "macosx", "osx", "macos": os == "macosx"
      of "linux": os == "linux"
      else: false
  case name.normalize
  of "posix": defined(posix)
  of "windows": defined(windows)
  of "macosx": defined(macosx)
  of "linux": defined(linux)
  of "bsd": defined(bsd)
  of "unix": defined(unix)
  else: false

proc decide(s: Scan; n: PNode): int =
  ## A `when` condition's value: 1 true, 0 false, -1 not known here.
  case n.kind
  of nkIdent:
    case n.ident.s
    of "true": 1
    of "false", "isMainModule": 0
    else: -1
  of nkPar:
    if n.len == 1: s.decide(n[0]) else: -1
  of nkCall, nkCommand:
    if n.len == 2 and identText(n[0]) == "defined":
      let name = identText(n[1])
      if name.len == 0: -1
      elif s.defines.anyIt(it.split('=', 1)[0].normalize == name.normalize) or
          hostDefined(name): 1
      else: 0
    else: -1
  of nkPrefix:
    if identText(n[0]) == "not":
      let v = s.decide(n[1])
      if v < 0: -1 else: 1 - v
    else: -1
  of nkInfix:
    let a = s.decide(n[1])
    let b = s.decide(n[2])
    case identText(n[0])
    of "and":
      if a == 0 or b == 0: 0 elif a == 1 and b == 1: 1 else: -1
    of "or":
      if a == 1 or b == 1: 1 elif a == 0 and b == 0: 0 else: -1
    else: -1
  else: -1

proc scanFile(s: Scan; file: string; text = "")

proc note(s: Scan; me: string; n: PNode; dir: string; path: seq[string]) =
  let file = s.findModule(dir, path)
  if file.len == 0: return
  let site = (lineOf(n), file)
  if site notin sites.mgetOrPut(me, @[]): sites[me].add site
  if file notin loaded: loaded.add file
  s.scanFile(file)

proc walk(s: Scan; me, dir: string; n: PNode) =
  case n.kind
  of nkStmtList, nkStmtListExpr:
    for it in n: s.walk(me, dir, it)
  of nkWhenStmt:
    for branch in n:
      if branch.kind == nkElifBranch:
        case s.decide(branch[0])
        of 1:
          s.walk(me, dir, branch[^1])
          return
        of 0: discard
        else: s.walk(me, dir, branch[^1])
      else:
        s.walk(me, dir, branch[^1])
  of nkImportStmt:
    for it in n:
      if it.kind == nkInfix and identText(it[0]) == "/" and
          it[2].kind == nkBracket:
        # `import pkg/[a, b]`: each of them
        let base = modulePath(it[1])
        for m in it[2]: s.note(me, m, dir, base & modulePath(unaliased(m)))
      elif it.kind != nkImportExceptStmt:
        s.note(me, it, dir, modulePath(unaliased(it)))
  of nkFromStmt:
    s.note(me, n, dir, modulePath(unaliased(n[0])))
  of nkIncludeStmt:
    for it in n:
      let file = s.findModule(dir, modulePath(it))
      if file.len == 0: continue
      if file notin included: included.add file
      if file notin loaded: loaded.add file
      s.scanFile(file)
  else: discard

proc scanFile(s: Scan; file: string; text = "") =
  let file = absolutePath(file)
  if done.hasKey(file): return
  done[file] = true
  let tree = parseNim(if text.len > 0: text else: readFile(file), file).tree
  s.walk(file, parentDir(file), tree)

proc scanImports*(file: string; searchPaths, defines: seq[string];
                  text = "") =
  ## Reads what `file` imports, and what those import, adding them to
  ## `importedModules`, `includedModules` and `moduleImports`. `text` is
  ## the file's, if already read. Raises `NimSyntaxError` (the compiler has
  ## said where) of a file that does not parse.
  let s = Scan(paths: searchPaths.mapIt(absolutePath(it)), defines: defines)
  s.scanFile(file, text)
