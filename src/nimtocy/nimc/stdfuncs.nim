## The functions of Cython's own modules (`libc.string`, `cpython.bytes`),
## as the C backend declares them (see cgen/stdpxd.nim): what nimc calls of
## them, and how each fails.

import std/[strutils, tables]
import ../cgen/[stdpxd, pxdparse]

type StdFunc* = object
  ## A function of Cython's own modules, as the C backend declares it.
  c*, header*, exc*: string   ## its C name, its header, and its `except` value
  check*: bool              ## `except? v`: with an error set

var stdFuncs: Table[string, Table[string, StdFunc]]   # (by module, then name)

proc stdFunc*(stub, name: string): StdFunc =
  ## `name` of the stub's module, as cgen's stdpxd declares it (its name and
  ## no error, if it does not).
  let module = stub.replace('/', '.')
  if module notin stdFuncs:
    var fs: Table[string, StdFunc]
    proc walk(ds: seq[PxdDecl]; header: string; fs: var Table[string, StdFunc]) =
      for d in ds:
        case d.kind
        of pdExtern: walk(d.body, d.header, fs)
        of pdFunc:
          fs[d.fn.name] = StdFunc(c: (if d.fn.cname.len > 0: d.fn.cname else: d.fn.name),
            header: header, exc: d.fn.sig.exceptVal, check: d.fn.sig.exceptCheck)
        of pdVar:
          # (a variable or constant: C's, by its name, as `EAGAIN`)
          fs[d.name] = StdFunc(c: (if d.cname.len > 0: d.cname else: d.name), header: header)
        of pdEnum:
          for it in d.items:
            fs[it.name] = StdFunc(c: (if it.cname.len > 0: it.cname else: it.name), header: header)
        else: discard
    let src = stdPxd(module)
    if src.strip.len > 0: walk(parsePxd(src, module & ".pxd").decls, "", fs)
    stdFuncs[module] = fs
  stdFuncs[module].getOrDefault(name, StdFunc(c: name))

