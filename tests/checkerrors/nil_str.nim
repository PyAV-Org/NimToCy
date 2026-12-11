# never nil: a str, bytes, a list, a dict, a set, a tuple, a number, a bool
# and one of a `Literal`'s values; an `OrNone[T]` may be
let Mode = Literal["fast", "slow"]
var top: PyStr = nil

proc pick(name: PyStr): PyStr =
  var held: PyStr = nil
  let items: PyList = nil
  let table: PyDict = nil
  let pair: PyTuple = nil
  let names: PyListOf[PyStr] = nil
  let count: PyInt = nil
  let ratio: PyFloat = nil
  var n: int = nil
  var x: float = nil
  var y: float64 = nil
  var raw: PyBytes = nil
  var buf: bytearray = nil
  var seen: PySet = nil
  var words: PySetOf[PyStr] = nil
  var flag: PyBool = nil
  var on: bool = nil
  var options: PyKwargs = nil
  var both: (PyStr, cint) = nil
  var mode: Mode = nil
  var other: OrNone[Mode] = nil
  let maybe: OrNone[PyStr] = nil
  let perhaps: OrNone[PyList] = nil
  if maybe != nil:
    held = name
  return held

# any object may be none already
proc whatever(x: OrNone[PyObject] = nil): PyObject =
  return x
