# Python's `print` is a Nim file's only when it imports it.
proc greet(name: PyStr) {.def.} =
  print("hello", name)
