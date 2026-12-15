type Box = ref object of RootObj
  items: PyList

proc notFirst(a: PyList; b: PyList): lent PyList = b
proc escapes(b: Box): lent PyList =
  var x = PyList()
  x
proc noAddress(b: Box): lent PyList = PyList()
proc sliced(a: PyList): lent PyList = a[0 .. 1]
var held: sink PyList
proc lentParam(x: lent PyList) = discard

# A list is a value: a parameter's or a `let`'s is not changed in place.
proc changed(a: PyList) =
  a.add 1
  a.append(2)
  a[0] = 3
  del a[0]
  let xs = PyList()
  xs.add 1

# fine: a `sink` parameter is the proc's own, a field is the class's
proc owned(b: Box; xs: sink PyList) =
  xs.add 1
  b.items.add 2
  b.items[0] = 3
