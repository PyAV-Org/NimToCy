## Docstrings: of the module, a class, its fields, methods and properties,
## and functions.

type Doc* = ref object of RootObj
  ## A documented class.
  ##
  ## Over two paragraphs.
  n {.readonly.}: int   ## Its number.

proc `=init`(self: Doc; n: int) =
  self.n = n

proc twice*(self: Doc): int {.def.} =
  ## Twice its number.
  self.n * 2

proc size*(self: Doc): int {.def, property.} =
  ## Its size.
  self.n

proc `=format`(self: Doc; spec: PyStr): PyStr =
  ## Formatted.
  "Doc"

proc shout*(_: typedesc[Doc]): PyStr {.def.} =
  ## Loudly.
  "hi"

proc made*(n: int): Doc {.def.} =
  ## A new one,
  ## of `n`.
  Doc(n)

type Note* {.pyclass.} = ref object
  ## A Python class.
  text: PyStr

proc read(self: Note): PyStr =
  ## Its text.
  self.text
