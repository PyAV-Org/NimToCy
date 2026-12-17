import py/time

type Item* = ref object of RootObj
  n: cint

type Other* = ref object of RootObj
  m: cint

proc weigh(item: OrNone[Item]): cint =
  if item == nil: return 0
  return item.n

proc total(items: PyListOf[Item]): cint =
  result = 0
  for item in items: result += item.n

iterator each(self: Item; upto: cint): auto {.def.} =
  # (`auto` is Nim's: the type of what is first yielded)
  yield self
  yield upto

proc pair(): (cint, PyStr) =
  return (cint(1), "a")

proc wrong(o: Other; os: PyListOf[Other]; d: PyDict): cint {.def.} =
  var count: cint
  var name: PyStr
  var size, kind: PyObject
  (count, name) = pair()
  let order = (2, 0, *absent)
  (size, kind) = nowhere
  return weigh(o) + total(os) + cint(len(name))
