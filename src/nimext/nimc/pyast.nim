## Syntax trees of Cython's declarations (`.pxd`), as pxdparse.nim reads
## them.

type
  Alias* = object
    name*, asname*: string

  TypeExprKind* = enum
    tyName      ## name: `int`, `unsigned long long`, `lib.AVCodec`, `Shape`,
                ## `c_bool`; a Python generic keeps only its head (`list` of
                ## `list[Stream]`, `object` of `A | B`)
    tyPtr       ## base
    tyConst     ## base
    tyArray     ## base; size: the length as written ("" for `[]`)
    tyFunc      ## base: result; params; varargs; the `sig` suffixes.
                ## A function, not a pointer to one: `int (*f)(int)` is a
                ## tyPtr of a tyFunc.
    tyMemView   ## base; contiguous (`T[::1]`)

  FuncSig* = object
    ## What follows a function's parameters.
    noexcept*: bool         ## `noexcept`
    nogil*: bool            ## `nogil`
    withGil*: bool          ## `with gil`
    exceptVal*: string      ## `except -1` / `except? -1`: the value; "*" for
                            ## `except *`; "" if none
    exceptCheck*: bool      ## `except? v`

  PxdParam* = object
    name*: string           ## "" when the declaration gives none
    typ*: TypeExpr          ## nil for an untyped `self`
    hasDefault*: bool       ## `=*`
    default*: string        ## an extern function's own default, as written

  TypeExpr* = ref object
    kind*: TypeExprKind
    name*: string
    base*: TypeExpr
    size*: string
    params*: seq[PxdParam]
    varargs*: bool
    sig*: FuncSig
    contiguous*: bool

  PxdField* = object
    name*, cname*: string   ## cname: "" unless given (`int x "c_x"`)
    typ*: TypeExpr
    visibility*: string     ## "", "public" or "readonly" (a class's)
    doc*: string

  PxdEnumItem* = object
    name*, cname*: string
    value*: string          ## as written; "" if none

  PxdFunc* = ref object
    name*, cname*: string
    ret*: TypeExpr
    params*: seq[PxdParam]
    varargs*: bool
    cpdef*, inline*: bool
    sig*: FuncSig
    line*: int

  PxdDeclKind* = enum
    pdCimport       ## `cimport a.b as c`: module; asname
    pdFromCimport   ## `from a.b cimport x as y, z`: module; aliases
    pdInclude       ## `include "x.pxd"`: name
    pdExtern        ## `cdef extern from "h" nogil:`: header ("*" for `*`);
                    ## nogil; verbatim (its docstring's C code); body
    pdCtypedef      ## `ctypedef T name`: name; typ
    pdStruct        ## name; cname; fields; isUnion; isTypedef (`ctypedef
                    ## struct X`: no tag in C);
    pdEnum          ## name ("" if anonymous); cname; items; isTypedef; cpdef
    pdClass         ## `cdef class name(base)`: name; base (dotted or "");
                    ## fields; methods
    pdFunc          ## fn
    pdVar           ## a variable or constant: name; cname; typ

  PxdDecl* = ref object
    kind*: PxdDeclKind
    line*: int
    name*, cname*, module*, asname*, header*, verbatim*, base*: string
    aliases*: seq[Alias]
    nogil*, isUnion*, isTypedef*, cpdef*: bool
    forward*: bool    ## pdStruct: `cdef struct X` with no body at all (a
                      ## forward declaration), as opposed to an empty body
                      ## (`X:` then `pass`)
    typ*: TypeExpr
    fields*: seq[PxdField]
    items*: seq[PxdEnumItem]
    methods*: seq[PxdFunc]
    fn*: PxdFunc
    body*: seq[PxdDecl]
    doc*: string

  Pxd* = ref object
    decls*: seq[PxdDecl]

  ParseError* = object of CatchableError
    ## `file(line, col) Error: ...`, raised by the parser.
