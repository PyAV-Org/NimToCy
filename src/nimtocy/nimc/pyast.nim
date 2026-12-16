## Syntax trees of what the translator writes: the pure-Python `.py` (as
## Python's own `ast` module shapes it) and the `.pxd` declarations. The C
## backend compiles these, so it reads exactly what Cython would.

type
  ExprKind* = enum
    ekName        ## s: the identifier
    ekInt         ## s: the value in decimal (any size)
    ekFloat       ## s: the literal as written (`1.5`, `1e9`, `inf` is a name)
    ekStr         ## s: the text, decoded (UTF-8)
    ekBytes       ## s: the bytes
    ekConst       ## s: "None", "True", "False" or "..."
    ekFStr        ## list: ekStr pieces and ekFormatted values
    ekFormatted   ## a: value; s: conversion ("", "r", "s", "a"); b: the
                  ## format spec, an ekFStr, or nil
    ekTuple, ekList, ekSet   ## list: the items (an ekStarred for `*x`)
    ekDict        ## list: keys (nil for `**x`); list2: values
    ekAttr        ## a: object; s: attribute
    ekSubscript   ## a: object; b: index (an ekSlice, or an ekTuple of them)
    ekSlice       ## a: lower; b: upper; c: step (each nil when left out)
    ekCall        ## a: callee; list: positional (ekStarred for `*x`);
                  ## names/list2: keywords ("" names `**x`)
    ekUnary       ## s: "-", "+", "~" or "not"; a: operand
    ekBin         ## s: "+", "-", "*", "/", "//", "%", "**", "<<", ">>",
                  ## "&", "|", "^", "@"; a, b
    ekBoolOp      ## s: "and" or "or"; list: two or more operands
    ekCompare     ## a: first operand; names: the operators ("==", "!=", "<",
                  ## "<=", ">", ">=", "in", "not in", "is", "is not");
                  ## list: the other operands
    ekIfExp       ## a: test; b: value if true; c: value if false
    ekLambda      ## args; a: body
    ekListComp, ekSetComp, ekGenExp   ## a: the item; gens
    ekDictComp    ## a: key; b: value; gens
    ekStarred     ## a: value
    ekNamedExpr   ## a: target (an ekName); b: value
    ekYield       ## a: value or nil
    ekYieldFrom   ## a: value

  Expr* = ref object
    kind*: ExprKind
    line*, col*: int        ## 1-based line, 0-based column, as Python's ast
    s*: string
    a*, b*, c*: Expr
    list*, list2*: seq[Expr]
    names*: seq[string]
    args*: Arguments
    gens*: seq[Comprehension]
    note*: RootRef          ## the backend's: what it has worked out

  Comprehension* = object
    target*, iter*: Expr
    ifs*: seq[Expr]

  Arg* = ref object
    name*: string
    annotation*: Expr       ## nil if none
    default*: Expr          ## nil if none
    line*: int
    note*: RootRef

  Arguments* = ref object
    posonly*, args*, kwonly*: seq[Arg]
    vararg*, kwarg*: Arg    ## nil if none

  StmtKind* = enum
    skExpr        ## value
    skAssign      ## targets (`a = b = v` has two); value
    skAugAssign   ## target; op ("+", "|", "//", ...); value
    skAnnAssign   ## target; annotation; value (nil for a bare declaration)
    skReturn      ## value or nil
    skDelete      ## targets
    skPass, skBreak, skContinue
    skIf          ## test; body; orelse (an `elif` is an skIf alone in it)
    skWhile       ## test; body; orelse
    skFor         ## target; iter; body; orelse
    skTry         ## body; handlers; orelse; finalbody
    skWith        ## items; body
    skRaise       ## value (nil for a bare `raise`); cause or nil
    skAssert      ## test; value: the message or nil
    skImport      ## aliases: (dotted name, asname or "")
    skImportFrom  ## module (dotted, "" for `from . import`); level; aliases
    skGlobal, skNonlocal   ## names
    skFuncDef     ## name; args; body; decorators; returns (nil if none)
    skClassDef    ## name; bases; keywords/kwvalues; body; decorators

  Alias* = object
    name*, asname*: string

  Handler* = object
    typ*: Expr              ## nil for a bare `except:`
    name*: string           ## "" without `as`
    body*: seq[Stmt]
    line*: int

  WithItem* = object
    ctx*: Expr
    vars*: Expr             ## nil without `as`

  Stmt* = ref object
    kind*: StmtKind
    line*, col*: int
    endLine*: int
    name*, op*, module*: string
    level*: int
    target*, value*, test*, annotation*, iter*, cause*, returns*: Expr
    targets*, decorators*, bases*, kwvalues*: seq[Expr]
    keywords*, names*: seq[string]
    body*, orelse*, finalbody*: seq[Stmt]
    handlers*: seq[Handler]
    items*: seq[WithItem]
    aliases*: seq[Alias]
    args*: Arguments
    note*: RootRef

  Module* = ref object
    body*: seq[Stmt]

# ---------------------------------------------------------------------------
# .pxd

type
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
    ## `file(line, col) Error: ...`, raised by both parsers.
