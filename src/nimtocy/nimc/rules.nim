# Included by emit.nim: the rules of NimToCy's Nim beyond Nim's own, checked
# over the typed tree of each module once the run's modules are known
# (`settle` has found which procs may raise), before any C is written.
# Each one's message is Nim's kind of error, `file(line, col) Error: ...`,
# at the source's line (see `srcLine`); a module's are all reported, in
# order, and then nothing is written.
#
# The rules are in groups, each a file of its own:
#   rules_raises.nim  {.raises.}, overrides, procs and their hooks' names
#   rules_owner.nim   `=destroy` and the GC, lent/sink, var parameters,
#                     tuple targets, default arguments
#   rules_expr.nim    comparisons, nil, conditions, indexing, blocks, ...
#   rules_decl.nim    declarations, imports, fields, and what nimc can't
#                     compile

proc report(e: var Emitter; n: PNode; msg: string) =
  ## An error at `n`, in the source's file, line and column.
  var file = e.ownFile
  var line = 0
  var col = 0
  if n != nil:
    let path = toFullPath(e.conf, n.info.fileIndex)
    line = n.info.line.int
    col = n.info.col.int + 1
    file = path
    if path in e.lines and line in 1 .. e.lines[path].len:
      if path in e.shifts and line <= e.shifts[path].len:
        col = max(col - e.shifts[path][line - 1], 1)
      (file, line) = e.lines[path][line - 1]
  e.ruleErrors.add (absolutePath(file), line, col, msg)

include rules_raises
include rules_owner
include rules_expr
include rules_decl

proc checkRules*(e: var Emitter): seq[string] =
  ## Every rule's errors of the module, in order, as Nim prints its own:
  ## `file(line, col) Error: msg`, of the file as given (relative to the
  ## current directory where it is below it).
  e.ruleErrors.setLen 0
  e.checkRaisesRules()
  e.checkOwnerRules()
  e.checkExprRules()
  e.checkDeclRules()
  var errs = e.ruleErrors
  errs.sort()
  for (file, line, col, msg) in errs.deduplicate(isSorted = true):
    let shown = relativePath(file, getCurrentDir())
    result.add (if shown.startsWith(".."): file else: shown) &
      "(" & $line & ", " & $col & ") Error: " & msg
