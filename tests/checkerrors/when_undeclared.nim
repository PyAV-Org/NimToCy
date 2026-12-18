# A `when` condition is evaluated as Nim evaluates it
const Limit = 3

when Limit > missing:
  discard
