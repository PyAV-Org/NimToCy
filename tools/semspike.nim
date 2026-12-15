## Stage 0 spike (docs/nim-to-c.md): runs Nim's semantic pass in process,
## with the arguments of the `nim check` that `--check` runs, and prints
## what it typed in one module: each proc's signature, and each call in
## its body with the proc it resolved to and the type of its result.
##
##   semspike MODULE <nim check's arguments...>
##
## (`NIMTOCY_KEEP_CHECK=1 nimtocy --check x.nim` leaves them in
## nim-command.txt.) `NIMROOT` names the Nim whose lib/ and config/ to use
## (else the `nim` on the PATH's). Not part of NimToCy; build it with
##
##   nim c -d:release -d:nimcore tools/semspike.nim

import std/[os, parseopt, strutils, times]
import compiler/[ast, astalgo, commands, condsyms, idents, lineinfos,
  modulegraphs, msgs, options, pathutils, renderer, types, cmdlinehelper,
  extccomp, pipelines, nimconf]

let module = paramStr(1)
var args: seq[string]
for i in 2 .. paramCount(): args.add paramStr(i)

proc processCmdLine(pass: TCmdLinePass; cmd: string; conf: ConfigRef) =
  var p = initOptParser(args)
  var n = 0
  while true:
    p.next()
    case p.kind
    of cmdEnd: break
    of cmdLongOption, cmdShortOption: processSwitch(pass, p, conf)
    of cmdArgument:
      if processArgument(pass, p, n, conf): break

let t0 = epochTime()
let cache = newIdentCache()
let conf = newConfigRef()
let self = NimProg(supportsStdinFile: false, processCmdLine: processCmdLine)
self.initDefinesProg(conf, "nim_compiler")
# (the Nim whose lib/ and config/ to use: as the `nim` binary's)
conf.prefixDir = AbsoluteDir(if existsEnv("NIMROOT"): getEnv("NIMROOT")
  else: findExe("nim").expandFilename.parentDir.parentDir)
self.processCmdLineAndProjectPath(conf)
let graph = newModuleGraph(cache, conf)
if not self.loadConfigsAndProcessCmdLine(cache, conf, graph): quit 1
if conf.backend == backendInvalid: conf.backend = backendC
if conf.selectedGC == gcUnselected: initOrcDefines(conf)
# (what `nim check`'s commandCheck does)
conf.setErrorMaxHighMaybe
defineSymbol(conf.symbols, "nimcheck")
setPipeLinePass(graph, SemPass)
compilePipelineProject(graph)
let tSem = epochTime() - t0

proc where(n: PNode): string = $n.info.line

proc cPattern(s: PSym): string =
  ## The `{.c: "..."}` of a proc (the Stage 0 prototype), or "".
  if s.ast == nil or s.ast.len <= pragmasPos: return
  for p in s.ast[pragmasPos]:
    if p.kind == nkExprColonExpr and p[0].kind == nkSym and
        p[0].sym.name.s == "c" and p[1].kind in {nkStrLit .. nkTripleStrLit}:
      return p[1].strVal

proc expand(pattern: string; call: PNode): string =
  ## `#1` .. `#9` of the pattern as the call's arguments (here, as Nim
  ## writes them; a back end would put its C for each there).
  var i = 0
  while i < pattern.len:
    if pattern[i] == '#' and i + 1 < pattern.len and pattern[i + 1] in '1'..'9':
      let k = ord(pattern[i + 1]) - ord('0')
      result.add(if k < call.len: "{" & renderTree(call[k]) & ": " &
        (if call[k].typ != nil: typeToString(call[k].typ) else: "?") & "}"
        else: "#?")
      inc i, 2
    else:
      result.add pattern[i]
      inc i

proc show(n: PNode; depth: int) =
  if n == nil: return
  case n.kind
  of nkCallKinds:
    if n[0].kind == nkSym:
      let s = n[0].sym
      let owner = if s.owner != nil: s.owner.name.s else: "?"
      echo "    ", "  ".repeat(depth), where(n), ": ", s.name.s, " [",
        $s.kind, " of ", owner,
        (if sfImportc in s.flags: ", importc " & s.loc.snippet else: ""),
        "] -> ", (if n.typ != nil: typeToString(n.typ) else: "void")
      let pattern = cPattern(s)
      if pattern.len > 0:
        echo "    ", "  ".repeat(depth), "  C: ", expand(pattern, n)
    for i in 1 ..< n.len: show(n[i], depth + 1)
    return
  else: discard
  for i in 0 ..< n.safeLen: show(n[i], depth)

var found = false
for m in graph.ifaces:
  if m.module == nil or m.module.name.s != module: continue
  found = true
  for s in allSyms(graph, m.module):
    if s.kind notin {skProc, skFunc, skMethod, skIterator, skConverter}: continue
    echo s.name.s, ": ", typeToString(s.typ), "  (line ", s.info.line, ")"
    if existsEnv("SPIKE_TYPES"):
      # each parameter's type as Nim holds it: the kinds it wraps
      for i in 1 ..< s.typ.n.len:
        var t = s.typ.n[i].sym.typ
        var chain = ""
        var depth = 0
        while t != nil and depth < 6:
          chain.add $t.kind & (if t.sym != nil: "(" & t.sym.name.s & ")" else: "") & " "
          t = if t.kind in {tyGenericInst, tyAlias, tyDistinct, tyPtr, tyVar,
                            tySink}: t.skipModifier else: nil
          inc depth
        echo "    ", s.typ.n[i].sym.name.s, ": ", chain
    if s.ast != nil and s.ast.len > bodyPos: show(s.ast[bodyPos], 0)
if not found: echo "no module ", module
stderr.writeLine "errors: ", conf.errorCounter, "  sem: ",
  formatFloat(tSem, ffDecimal, 3), " s"
