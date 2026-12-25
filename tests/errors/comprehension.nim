proc doubled(xs: PyList): PyList {.def.} = [for x in xs: x * 2]
proc inverted(d: PyDict): PyDict {.def.} = {for k, v in d: {v: k}}
