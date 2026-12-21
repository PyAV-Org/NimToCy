# A variable of a class that is not `OrNone[T]`, and a proc's result of
# one, are never nil: Nim starts them nil, so each is read only once it is
# assigned on every path, never assigned nil, and a proc gives its result
# on every path.

type Inner* = ref object of RootObj
  n*: int

proc noResult*(): Inner = discard                  # error: nothing assigned
proc nilResult*(): Inner = nil                     # error: nil
proc returnsNil*(x: bool): Inner =                 # error: return nil
  if x: return nil
  Inner()
proc someBranch*(x: bool): Inner =                 # error: only if x
  if x: result = Inner()
proc bareReturn*(x: bool): Inner =                 # error: the bare return
  if x: return
  result = Inner()
proc bothBranches*(x: bool): Inner =               # fine
  if x: result = Inner()
  else: result = Inner()
proc raisesElse*(x: bool): Inner =                 # fine: raise gives nothing back
  if x: result = Inner()
  else: raise newException(ValueError, "no")
proc maybe*(x: bool): OrNone[Inner] =              # fine: OrNone
  if x: result = Inner()

proc readFirst*(): int =                           # error: read before assigned
  var i: Inner
  result = i.n
proc readSome*(x: bool): int =                     # error: assigned on one path
  var i: Inner
  if x: i = Inner()
  result = i.n
proc storeNil*(): int =                            # error: nil
  var i: Inner = nil
  i = Inner()
  result = i.n
proc assigned*(x: bool): int =                     # fine
  var i: Inner
  if x: i = Inner()
  else: i = Inner()
  result = i.n
proc optional*(x: bool): int =                     # fine: OrNone
  var i: OrNone[Inner]
  if x: i = Inner()
  if i != nil: result = i.n
proc fill(i: var Inner) = i = Inner()
proc viaVar*(): int =                              # fine: a var parameter assigns it
  var i: Inner
  fill(i)
  result = i.n
