## Declarations nimext can't compile, or that Python would read otherwise.

proc ident*[T](x: T): T {.def.} = x
proc twice*(a: cint): cint {.def.} = a * 2

type Holder* = ref object of RootObj
  x*: cint
  where {.readonly.}: ptr cint
  sizes {.public.}: array[3, cint]
  name {.readonly.}: array[8, char]

proc made*(a: cint): Holder {.def.} =
  result = Holder(x: a)
  let empty = Holder()
  empty.x = a

type Handle {.importc: "struct handle", header: "handle.h".} = ref object
type Spot {.anonymous.} = object
  x: cint
type Choice = PyStr | cint | PyInt

proc owner(self: Holder): PyStr {.def, property.} =
  ## Who holds it.
  ##
  ## :type: str | None
  return "me"

proc maybe(self: Holder): OrNone[PyStr] {.def, property.} =
  ## Who may hold it.
  ##
  ## :type: str
  return nil
