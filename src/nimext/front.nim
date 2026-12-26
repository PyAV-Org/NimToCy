## nimext's front end: Nim's semantic pass, run in process over the files
## that `--check` prepares (see check.nim), so that what it typed stays in
## memory for the back end.

import std/[exitprocs, os, parseopt, strtabs, strutils, tables]
import compiler/[ast, commands, condsyms, idents, lineinfos,
  modulegraphs, options, pathutils, pipelines, cmdlinehelper, msgs, parser]
import ./check

type
  Typed* = ref object
    ## What a run of the semantic pass leaves.
    graph*: ModuleGraph
    conf*: ConfigRef
    sources*: Table[string, seq[string]]
      ## the lines of the checker's copies, which are gone when it ends

proc nimRoot(nim: string): string =
  ## The Nim whose `lib/` and `config/` to use: the `nim` binary's, as
  ## `nim check` would.
  if existsEnv("NIMROOT"): getEnv("NIMROOT")
  else: nim.expandFilename.parentDir.parentDir

var unsaid = ""
  ## What Nim has said of a run that has not ended: an error that Nim
  ## can't go on from ends the process where it is, with that to say.
var watched = false

proc sayUnsaid() {.noconv.} =
  if unsaid.len > 0: stderr.write unsaid

proc runner*(typed: Typed): CheckRunner =
  ## A `CheckRunner` that runs `sem` here, as `nim check` would, and keeps
  ## the module graph in `typed`.
  result = proc (nim: string; args: seq[string]): (string, int) =
    var output = ""
    let cache = newIdentCache()
    let conf = newConfigRef()
    if not watched:
      watched = true
      addExitProc(sayUnsaid)
    unsaid = ""
    defer: unsaid = ""   # (said by the caller, with each line's own place)
    conf.writelnHook = proc (s: string) =
      # (as Nim writes them: not inside `compiles`, which silences them)
      if eStdErr in conf.m.errorOutputs:
        output.add s & "\n"
        {.cast(gcsafe).}: unsaid.add s & "\n"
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
    let self = NimProg(supportsStdinFile: false, processCmdLine: processCmdLine)
    self.initDefinesProg(conf, "nim_compiler")
    conf.prefixDir = AbsoluteDir(nimRoot(nim))
    self.processCmdLineAndProjectPath(conf)
    let graph = newModuleGraph(cache, conf)
    if not self.loadConfigsAndProcessCmdLine(cache, conf, graph):
      return (output, 1)
    if conf.backend == backendInvalid: conf.backend = backendC
    for arg in args:
      # (the checker's support folder, its first path: nimext's sources of
      # some of Nim's library)
      if arg.startsWith("--path:") and "nimext-check-" in arg:
        for (key, file) in libOverrides:
          conf.moduleOverrides[key] = arg["--path:".len .. ^1] / file & ".nim"
        break
    # (an extension module is a dynamic library: Nim's `appType` is "lib",
    # by which `std/cmdline` has no `paramStr` of a Posix one)
    conf.globalOptions.incl optGenDynLib
    if conf.selectedGC == gcUnselected: initOrcDefines(conf)
    # (what `nim check`'s commandCheck does)
    conf.setErrorMaxHighMaybe
    defineSymbol(conf.symbols, "nimcheck")
    # (`std/bitops` in Nim, not by a C compiler's builtins: the C is every
    # compiler's)
    defineSymbol(conf.symbols, "noIntrinsicsBitOpts")
    # (and of zero what Nim's documentation says, 0, where the builtins
    # leave it to the processor)
    defineSymbol(conf.symbols, "noUndefinedBitOpts")
    setPipeLinePass(graph, SemPass)
    compilePipelineProject(graph)
    typed.graph = graph
    typed.conf = conf
    for info in conf.m.fileInfos:
      let path = info.fullPath.string
      if "nimext-check-" in path and fileExists(path):
        typed.sources[path] = readFile(path).splitLines
    # (what Nim says after the check, as the back end asks it things)
    conf.writelnHook = proc (s: string) = stderr.writeLine s
    (output, if conf.errorCounter > 0: 1 else: 0)

proc moduleOf*(typed: Typed; file: string): PSym =
  ## The typed module of `file`: of the checker's copy of it (see
  ## `mirrored`), which is at its path below the checker's folder.
  let want = DirSep & mirrored("", absPath(file))
  for m in typed.graph.ifaces:
    if m.module != nil and
        toFullPath(typed.conf, m.module.info.fileIndex).endsWith(want):
      return m.module

proc cycleModules*(typed: Typed): seq[PSym] =
  ## The modules the checker makes of import cycles, each of several files.
  for m in typed.graph.ifaces:
    if m.module != nil and m.module.name.s.startsWith("nimext_cycle"):
      result.add m.module

proc homeFile*(typed: Typed; lines: Table[string, seq[(string, int)]];
               s: PSym): string =
  ## The source file (an absolute path) that `s` is declared in: of a
  ## file that its module includes, the module's.
  let path = toFullPath(typed.conf, s.info.fileIndex)
  let line = s.info.line.int
  if path in lines and line in 1 .. lines[path].len:
    var m = s.owner
    while m != nil and m.kind != skModule: m = m.owner
    if m != nil:
      let whole = toFullPath(typed.conf, m.info.fileIndex)
      if whole != path and whole in lines:
        for (file, _) in lines[whole]:
          # (the first line that is the module's own, not the checker's)
          if file.len > 0 and file[0] != '\1': return absPath(file)
    return absPath(lines[path][line - 1][0])
  path

proc symbols*(typed: Typed; m: PSym): seq[PSym] =
  ## Every symbol the module declares at its top level.
  orderedInterface(typed.graph, m, hidden = true)

proc parsed*(typed: Typed; file, text: string): PNode =
  ## The source file, of `text` as the check read it (the file may have
  ## changed since), as Nim parses it: its top-level statements, which a
  ## check does not keep typed.
  parseString(text, typed.graph.cache, typed.conf, file.absPath)

proc pyStrType*(typed: Typed): PType =
  ## pytypes' `PyStr`, Python's str (nil if no module imports it).
  for m in typed.graph.ifaces:
    if m.module != nil and m.module.name.s == "pytypes":
      for s in orderedInterface(typed.graph, m.module, hidden = true):
        if s.kind == skType and s.name.s == "PyStr": return s.typ
