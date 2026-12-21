## A variable of a Python builtin declared with no value, and a proc's
## result of one never assigned, start empty, as Nim's string and seq do:
## `""`, `b""`, `()`, `[]`, `{}`. Where every path assigns it before anything
## reads it, nothing is made for it.

proc strLen*(): int {.def.} =
  var s: PyStr
  len(s)
proc bytesLen*(): int {.def.} =
  var b: PyBytes
  len(b)
proc tupLen*(): int {.def.} =
  var t: PyTuple
  len(t)
proc typedTupLen*(): int {.def.} =
  var t: PyTupleOf[PyStr]
  len(t)
proc listLen*(): int {.def.} =
  var l: PyList
  len(l)
proc dictLen*(): int {.def.} =
  var d: PyDict
  len(d)

proc noStr*(): PyStr {.def.} = discard
proc noBytes*(): PyBytes {.def.} = discard
proc noTuple*(): PyTuple {.def.} = discard
proc noList*(): PyList {.def.} = discard
proc noDict*(): PyDict {.def.} = discard

proc appended*(x: int): PyList {.def.} =
  var l: PyList
  l.append(x)
  l

proc setFirst*(x: bool): PyStr {.def.} =
  var s: PyStr
  var d: PyDict
  if x:
    s = "yes"
    d = {"a": 1}
  else:
    s = "no"
    d = {:}
  s & $len(d)
