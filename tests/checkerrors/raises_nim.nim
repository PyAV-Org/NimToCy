# What Nim's checker tells of `{.raises.}` (nimext runs it first): what a
# proc may raise that its list does not allow, a method's override, a
# proc that a proc type of `{.raises: [].}` can't take.
proc parse(n: cint): cint {.raises: [ValueError].} =
  if n < 0:
    raise newException(ValueError, "negative")
  n

proc quiet(n: cint): cint {.raises: [].} =
  parse(n)

proc narrow(n: cint): cint {.raises: [KeyError].} =
  parse(n)

proc inferred(n: cint): cint =
  parse(n)

proc viaInferred(n: cint): cint {.raises: [].} =
  inferred(n)

proc reraised(n: cint): cint {.raises: [].} =
  try:
    result = parse(n)
  except ValueError:
    raise

proc wrongCatch(n: cint): cint {.raises: [].} =
  try:
    result = parse(n)
  except KeyError:
    result = 0

proc noexceptSpelling(): cint {.noexcept.} = 0

type Animal = ref object of RootObj
type Dog = ref object of Animal
method speak(self: Animal): cint {.base.} = 0
method speak(self: Dog): cint = raise newException(KeyError, "x")
proc dispatch(a: Animal): cint {.raises: [].} = a.speak()

type Callback = proc (x: cint): cint {.cdecl.}
proc callIt(f: Callback): cint {.raises: [].} = f(1)

proc parenless(n: cint): cint {.raises: [].} = n.parse

type Holder = ref object of RootObj
  level0: cint
proc level(self: Holder): cint {.def, property.} = self.level0
proc `level=`(self: Holder; value: cint) {.def.} =
  if value < 0:
    raise newException(ValueError, "negative")
  self.level0 = value
proc setLevel(h: Holder): cint {.raises: [].} =
  h.level = -1
  0

proc raiseArg(n: cint) {.raises: [KeyError].} =
  raise newException(KeyError, $parse(n))

method bark(self: Animal): cint {.base, raises: [KeyError].} = 0
method bark(self: Dog): cint {.raises: [ValueError].} = 0

type Quiet = proc (x: cint): cint {.cdecl, raises: [].}
proc keyed(x: cint): cint {.cdecl, raises: [KeyError].} = raise newException(KeyError, "k")
proc takeQuiet(f: Quiet): cint {.raises: [].} = f(1)
proc passKeyed(): cint = takeQuiet(keyed)
