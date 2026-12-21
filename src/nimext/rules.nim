# Included by emit.nim: the rules of nimext's Nim beyond Nim's own, checked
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
#   rules_decl.nim    declarations, imports, fields, and what nimext can't
#                     compile
#   rules_init.nim    class fields assigned where an object is made

proc sourceCol(checker, source: string; col: int): int =
  ## The column of the source's line that the column `col` of the checker's
  ## copy of it is at. The checker inserts text (`*`, `@~`) and rewrites
  ## some (`=@=`), which the lines' longest common subsequence sees past.
  let (m, k) = (checker.len, source.len)
  if checker == source or col notin 0 ..< m: return col
  var dp = newSeq[seq[int]](m + 1)
  for i in 0 .. m: dp[i] = newSeq[int](k + 1)
  for i in countdown(m - 1, 0):
    for j in countdown(k - 1, 0):
      dp[i][j] = if checker[i] == source[j]: dp[i + 1][j + 1] + 1
                 else: max(dp[i + 1][j], dp[i][j + 1])
  var (i, j) = (0, 0)
  while i < m and j < k:
    if checker[i] == source[j] and dp[i][j] == dp[i + 1][j + 1] + 1 or
        dp[i + 1][j] >= dp[i][j + 1]:
      if i == col: return j
      if checker[i] == source[j] and dp[i][j] == dp[i + 1][j + 1] + 1: inc j
      inc i
    else: inc j
  min(j, k)

proc report(e: var Emitter; n: PNode; msg: string) =
  ## An error at `n`, in the source's file, line and column (the checker's
  ## copy of a line may have more text than the source's: see `sourceCol`).
  var file = e.ownFile
  var line = 0
  var col = 0
  if n != nil:
    let path = toFullPath(e.conf, n.info.fileIndex)
    line = n.info.line.int
    col = n.info.col.int + 1
    file = path
    if path in e.lines and line in 1 .. e.lines[path].len:
      let at = e.lines[path][line - 1]
      let own = absPath(at[0])
      if own notin e.sourceLines:
        e.sourceLines[own] = (try: readFile(own).splitLines except IOError: @[])
      let source = e.sourceLines[own]
      if path in e.sources and line <= e.sources[path].len and
          at[1] in 1 .. source.len:
        col = sourceCol(e.sources[path][line - 1], source[at[1] - 1], col - 1) + 1
      (file, line) = at
  e.ruleErrors.add (absPath(file), line, col, msg)

include rules_raises
include rules_owner
include rules_expr
include rules_decl
include rules_init

proc checkRules*(e: var Emitter): seq[string] =
  ## Every rule's errors of the module, in order, as Nim prints its own:
  ## `file(line, col) Error: msg`, of the file as given (relative to the
  ## current directory where it is below it).
  e.ruleErrors.setLen 0
  e.checkRaisesRules()
  e.checkOwnerRules()
  e.checkExprRules()
  e.checkDeclRules()
  e.checkInitRules()
  var errs = e.ruleErrors
  errs.sort()
  for (file, line, col, msg) in errs.deduplicate(isSorted = true):
    let shown = relativePath(file, getCurrentDir())
    result.add (if shown.startsWith(".."): file else: shown) &
      "(" & $line & ", " & $col & ") Error: " & msg
