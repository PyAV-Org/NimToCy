#!/usr/bin/env python3
"""cy2nim: bootstrap a NimToCy port from Cython pure-Python mode.

    python3 tools/cy2nim.py [-o OUTDIR] [--root DIR] FILE.py|FILE.pxd ...

For `X.py` (with an optional `X.pxd` next to it) writes `X.nim`; a `.pxd`
with no `.py` (C declarations, e.g. libav bindings) becomes a `.nim` on its
own. The output is meant to be reviewed and then maintained as Nim: this is
a one-shot porting aid, not part of the build.

Reads `.py` with Python's `ast` (comments recovered with `tokenize`) and
`.pxd` with Cython's own parser, so it needs Cython importable.
"""

from __future__ import annotations

import argparse
import ast
import builtins
import io
import keyword
import os
import re
import sys
import tokenize
from dataclasses import dataclass, field

NIM_KEYWORDS = set("""
addr and as asm bind block break case cast concept const continue converter
defer discard distinct div do elif else end enum except export finally for from
func if import in include interface is isnot iterator let macro method mixin mod
nil not notin object of or out proc ptr raise ref return shl shr static template
try tuple type using var when while xor yield
""".split())

# Names the translator treats as builtins; a Python name that collides is
# still written as-is (they behave the same) except where noted.
PY_BUILTIN_TYPES = {
    "int": "PyInt", "float": "PyFloat", "bool": "PyBool", "str": "PyStr",
    "bytes": "PyBytes", "dict": "PyDict", "list": "PyList",
    "tuple": "PyTuple", "set": "PySet", "object": "PyObject",
}

CYTHON_TYPES = {
    "int": "cint", "uint": "cuint", "long": "clong", "ulong": "culong",
    "longlong": "clonglong", "ulonglong": "culonglong", "short": "cshort",
    "ushort": "cushort", "char": "cchar", "uchar": "cuchar", "schar": "cschar",
    "float": "cfloat", "double": "cdouble", "longdouble": "clongdouble",
    "bint": "bint", "Py_ssize_t": "Py_ssize_t", "size_t": "csize_t",
    "void": "void", "p_void": "pointer", "pp_void": "ptr pointer",
    "p_char": "ptr cchar", "p_uchar": "ptr cuchar",
    "p_const_char": "ptr Const[cchar]", "p_const_uchar": "ptr Const[cuchar]",
    "p_int": "ptr cint", "p_double": "ptr cdouble", "p_float": "ptr cfloat",
    "str": "PyStr",
}

C_BASIC = {
    # Cython C type spelling -> Nim
    "int": "cint", "unsigned int": "cuint", "long": "clong",
    "unsigned long": "culong", "long long": "clonglong",
    "unsigned long long": "culonglong", "short": "cshort",
    "unsigned short": "cushort", "char": "cchar", "unsigned char": "cuchar",
    "signed char": "cschar", "float": "cfloat", "double": "cdouble",
    "long double": "clongdouble", "bint": "bint", "void": "void",
    "Py_ssize_t": "Py_ssize_t", "size_t": "csize_t", "object": "PyObject",
    "ptrdiff_t": "ptrdiff_t",
    "unsigned": "cuint", "dict": "PyDict", "list": "PyList", "str": "PyStr",
    "bytes": "PyBytes", "tuple": "PyTuple", "set": "PySet",
}


class Unsupported(Exception):
    pass


# ---------------------------------------------------------------------------
# names

_NIM_IDENT = re.compile(r"^[A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)*$")


def nim_name(name: str) -> str:
    """Spell a Python identifier in Nim. Names Nim cannot write directly
    (leading, trailing or doubled underscores) use backticks, where `_` is a
    token of its own: `_time_base` -> `` `_ time_base` ``."""
    if _NIM_IDENT.match(name):
        return f"`{name}`" if name in NIM_KEYWORDS else name
    if name == "__all__":
        return "PyDunderAll"
    if name == "__name__":
        return "`=name`"
    if name == "__new__":
        return "`=new`"
    if name == "__set__":
        return "`=set`"
    if name in ("__getbuffer__", "__releasebuffer__") or name[2:-2] in (
            "eq", "hash", "reduce", "lt", "le", "gt", "ge", "neg", "add", "radd",
            "sub", "rsub", "mul", "rmul", "truediv", "rtruediv", "float") \
            and name.startswith("__") and name.endswith("__"):
        return f"`={name[2:-2]}`"
    tokens = re.findall(r"_|[A-Za-z0-9]+(?:_[A-Za-z0-9]+)*", name)
    if "".join(tokens) != name or (tokens and tokens[0][0].isdigit()):
        raise Unsupported(f"cannot spell {name!r} in Nim")
    return "`" + " ".join(tokens) + "`"


def modpath(dotted: str) -> str:
    """`a.enum.b` -> a/`enum`/b (module path segments may be keywords)."""
    return "/".join(nim_name(p) for p in dotted.split("."))


def nim_str(s: str) -> str:
    out = ['"']
    for ch in s:
        o = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif o < 32 or o == 127:
            out.append(f"\\x{o:02x}")
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def nim_bytes(b: bytes) -> str:
    # Generalized raw literal: b"..." keeps Python escapes verbatim for the
    # translator; a `"` inside is written `""`.
    body = repr(b)[2:-1]
    if repr(b)[1] == "'":
        body = body.replace("\\'", "'")
    return 'b"' + body.replace('"', '""').replace('\\""', '""') + '"'


# ---------------------------------------------------------------------------
# .pxd model (via Cython's parser)


@dataclass
class CFunc:
    name: str
    ret: str                      # Nim type
    params: list                  # [(name, nimtype, has_default)]
    flavor: str = "cdef"          # cdef | cpdef
    noexcept: bool = False
    exceptval: str | None = None
    exceptcheck: bool = False
    nogil: bool = False
    with_gil: bool = False
    inline: bool = False
    varargs: bool = False
    cname: str | None = None


@dataclass
class CClass:
    name: str
    base: str | None
    fields: list = field(default_factory=list)    # [(name, nimtype, vis)]
    methods: dict = field(default_factory=dict)   # name -> CFunc
    final: bool = False
    docs: dict = field(default_factory=dict)      # field -> docstring


@dataclass
class PxdModel:
    cimports: list = field(default_factory=list)  # Nim import lines
    classes: dict = field(default_factory=dict)
    funcs: dict = field(default_factory=dict)
    globals: list = field(default_factory=list)   # [(name, nimtype, vis)]
    decls: list = field(default_factory=list)     # Nim lines (types etc.)
    order: list = field(default_factory=list)     # class names in pxd order
    includes: list = field(default_factory=list)  # included .pxd basenames


def load_cython():
    try:
        from Cython.Compiler.TreeFragment import parse_from_strings  # noqa
        from Cython.Compiler import Nodes, ExprNodes  # noqa
    except ImportError:
        sys.exit("cy2nim: Cython must be importable to read .pxd files")
    return parse_from_strings, Nodes, ExprNodes


class PxdReader:
    def __init__(self, path: str, modname: str):
        self.path = path
        self.modname = modname
        self.m = PxdModel()
        self.anon = 0
        self.parse, self.N, self.E = load_cython()

    def read(self) -> PxdModel:
        src = open(self.path, encoding="utf-8").read()
        # `include "x.pxd"` needs a real file loader; record and drop them.
        self.m.includes = re.findall(r'^include\s+"([^"]+)\.pxd"\s*$', src, re.M)
        src = re.sub(r'^include\s+"[^"]+"\s*$', "", src, flags=re.M)
        self.src_lines = src.splitlines()
        tree = self.parse(self.modname, src, level="module_pxd")
        self.stats(tree.body, extern=None)
        return self.m

    # --- helpers -------------------------------------------------------
    def flat(self, node):
        N = self.N
        if isinstance(node, N.StatListNode):
            for s in node.stats:
                yield from self.flat(s)
        elif node is not None:
            yield node

    def expr(self, e) -> str:
        E = self.E
        if e is None:
            return ""
        if isinstance(e, E.IntNode):
            v = e.value
            return str(int(v, 0)) if isinstance(v, str) else str(v)
        if isinstance(e, E.UnaryMinusNode):
            return "-" + self.expr(e.operand)
        if isinstance(e, E.NameNode):
            return nim_name(e.name)
        if isinstance(e, E.AttributeNode):
            return self.expr(e.obj) + "." + nim_name(e.attribute)
        if isinstance(e, E.NoneNode):
            return "nil"
        if isinstance(e, E.FloatNode):
            return e.value
        if isinstance(e, (E.CharNode,)):
            return f"'{e.value}'"
        if isinstance(e, E.BinopNode):
            ops = {"|": "or", "&": "and", "<<": "shl", ">>": "shr",
                   "+": "+", "-": "-", "*": "*"}
            return f"({self.expr(e.operand1)} {ops.get(e.operator, e.operator)} {self.expr(e.operand2)})"
        raise Unsupported(f"{self.path}: pxd expression {type(e).__name__}")

    def base_type(self, bt) -> str:
        N = self.N
        if isinstance(bt, N.CQualifierTypeNode):
            inner = self.base_type(bt.base_type)
            return f"Const[{inner}]" if bt.is_const else inner
        if isinstance(bt, N.CSimpleBaseTypeNode):
            name = bt.name
            if name is None:
                return "auto"  # no type given: a Python object
            if bt.is_basic_c_type:
                words = []
                if name in ("char", "int", "short", "long"):
                    if bt.signed == 0:
                        words.append("unsigned")
                    elif bt.signed == 2:
                        words.append("signed")
                words += ["long"] * bt.longness if bt.longness > 0 else []
                if bt.longness < 0:
                    words.append("short")
                if name != "int" or not words or words == ["unsigned"] or words == ["signed"]:
                    words.append(name)
                spelled = " ".join(words)
                if spelled in C_BASIC:
                    return C_BASIC[spelled]
                raise Unsupported(f"{self.path}: C type {spelled!r}")
            path = list(bt.module_path or [])
            if not path and name in C_BASIC:
                return C_BASIC[name]
            return ".".join([*path, nim_name(name)]) if path else nim_name(name)
        if isinstance(bt, N.TemplatedTypeNode):
            base = self.base_type(bt.base_type_node)
            return self.generic(base, bt.positional_args, self.type_arg)
        raise Unsupported(f"{self.path}: base type {type(bt).__name__}")

    def type_arg(self, e) -> str:
        E, N = self.E, self.N
        if isinstance(e, N.CComplexBaseTypeNode):
            return self.declarator(e.declarator, self.base_type(e.base_type))[1]
        if isinstance(e, N.CBaseTypeNode):
            return self.base_type(e)
        if isinstance(e, E.NameNode):
            return C_BASIC.get(e.name, nim_name(e.name))
        if isinstance(e, E.AttributeNode):
            return self.expr(e)
        if isinstance(e, E.BitwiseOrNode):
            parts = []

            def flat(x):
                if isinstance(x, E.BitwiseOrNode):
                    flat(x.operand1)
                    flat(x.operand2)
                else:
                    parts.append(x)
            flat(e)
            if len(parts) == 2 and isinstance(parts[1], E.NoneNode):
                return f"OrNone[{self.type_arg(parts[0])}]"
            return "PyUnion[" + ", ".join(
                "NoneType" if isinstance(x, E.NoneNode) else self.type_arg(x)
                for x in parts) + "]"
        if isinstance(e, E.IndexNode):
            base = self.type_arg(e.base)
            idx = e.index
            args = idx.args if isinstance(idx, E.TupleNode) else [idx]
            return self.generic(base, args, self.type_arg)
        raise Unsupported(f"{self.path}: type argument {type(e).__name__}")

    def generic(self, base, args, conv) -> str:
        E = self.E
        names = {"PyList": "PyListOf", "PySet": "PySetOf", "PyDict": "PyDictOf"}
        if base in names:
            return f"{names[base]}[{', '.join(conv(x) for x in args)}]"
        if base == "PyTuple":
            if len(args) == 2 and isinstance(args[1], E.EllipsisNode):
                return f"PyTupleOf[{conv(args[0])}]"
            return "(" + ", ".join(conv(x) for x in args) + ")"
        raise Unsupported(f"{self.path}: templated type {base}")

    def declarator(self, d, base: str):
        """Returns (name, nimtype, funcinfo-or-None)."""
        N = self.N
        if isinstance(d, N.CNameDeclaratorNode):
            return d.name, base, None, d.cname
        if isinstance(d, N.CPtrDeclaratorNode):
            # `T *f(...)` is Ptr(Func(Name)): a function returning `T*`;
            # a function pointer `T (*f)(...)` is Func(Ptr(Name)).
            if base == "void":
                return self.declarator(d.base, "pointer")
            return self.declarator(d.base, f"ptr {base}")
        if isinstance(d, N.CQualifierDeclaratorNode):
            return self.declarator(d.base, f"Const[{base}]" if d.is_const else base)
        if isinstance(d, N.CArrayDeclaratorNode):
            dim = self.expr(d.dimension) if d.dimension is not None else ""
            if not dim:
                return self.declarator(d.base, f"ptr {self.paren(base)}")
            return self.declarator(d.base, f"array[{dim}, {base}]")
        if isinstance(d, N.CFuncDeclaratorNode):
            params = []
            for i, a in enumerate(d.args):
                pname, ptype = self.arg(a, i)
                params.append((pname, ptype, a.default is not None))
            info = CFunc(name="", ret=base, params=params)
            info.varargs = bool(d.has_varargs)
            info.nogil = bool(d.nogil)
            info.with_gil = bool(getattr(d, "with_gil", False))
            ev = d.exception_value
            chk = d.exception_check
            if ev is None and not chk:
                info.noexcept = True
            elif ev is not None:
                info.exceptval = self.expr(ev)
                info.exceptcheck = bool(chk)
            # A function declarator nested in a pointer is a function type.
            if isinstance(d.base, N.CNameDeclaratorNode):
                info.name = d.base.name
                info.cname = d.base.cname
                return d.base.name, base, info, d.base.cname
            name, _, _, cname = self.declarator(d.base, base)
            ps = "; ".join(f"{p}: {t}" for p, t, _ in params)
            if info.varargs:
                ps += ("; " if ps else "") + "args: varargs[pointer]"
            ret = "" if base == "void" else f": {base}"
            fp = ["cdecl"] + (["noexcept"] if info.noexcept else []) + \
                (["nogil"] if info.nogil else [])
            return name, f"proc ({ps}){ret} {{.{', '.join(fp)}.}}", None, cname
        raise Unsupported(f"{self.path}: declarator {type(d).__name__}")

    @staticmethod
    def paren(t: str) -> str:
        return t

    def arg(self, a, i):
        N = self.N
        base = self.base_type(a.base_type)
        name, typ, _, _ = self.declarator(a.declarator, base)
        if not name:
            bt = a.base_type
            # `(self, lib.AVRational)`: Cython parses an unnamed parameter's
            # type as the base type with an empty declarator.
            if isinstance(bt, N.CSimpleBaseTypeNode) and bt.name == "self" \
                    and not bt.module_path:
                return "self", "self"
            # `f(obj)`: Cython parses a lone name as a type; a lower-case
            # name that is no C type is an untyped (object) parameter.
            if isinstance(bt, N.CSimpleBaseTypeNode) and not bt.module_path \
                    and not bt.is_basic_c_type and bt.name and bt.name[0].islower() \
                    and bt.name not in C_BASIC and not bt.name.endswith("_t") and bt.name != "va_list" \
                    and isinstance(a.declarator, N.CNameDeclaratorNode):
                return bt.name, "auto"
            name = f"arg{i}"
        return name, typ

    # --- statements --------------------------------------------------------
    def stats(self, node, extern):
        N = self.N
        for s in self.flat(node):
            if isinstance(s, N.CImportStatNode):
                mod = modpath(s.module_name)
                self.m.cimports.append(
                    f"import {mod}" + (f" as {s.as_name}" if s.as_name else ""))
            elif isinstance(s, N.FromCImportStatNode):
                name = s.module_name
                level = getattr(s, "relative_level", 0) or 0
                if level:
                    pkg = self.modname.split(".")[:-level]
                    name = ".".join(pkg + [name])
                mod = modpath(name)
                names = []
                for item in s.imported_names:
                    _, nm, alias = item[0], item[1], item[2]
                    names.append(nim_name(nm) + (f" as {nim_name(alias)}" if alias else ""))
                self.m.cimports.append(f"from {mod} import " + ", ".join(names))
            elif isinstance(s, N.CDefExternNode):
                self.extern_block(s)
            elif isinstance(s, N.CClassDefNode):
                self.cclass(s)
            elif isinstance(s, N.CVarDefNode):
                self.cvar(s, extern=None, cls=None)
            elif isinstance(s, (N.CStructOrUnionDefNode, N.CEnumDefNode,
                                N.CTypeDefNode)):
                self.m.decls += self.ctype(s, extern=None)
            elif isinstance(s, N.IncludeNode if hasattr(N, "IncludeNode") else ()):
                pass
            elif isinstance(s, N.PassStatNode):
                pass
            elif isinstance(s, N.FromImportStatNode) and \
                    s.module.module_name.value.startswith("cython.cimports."):
                mod = modpath(s.module.module_name.value[len("cython.cimports."):])
                names = [nim_name(nm) + (f" as {nim_name(t.name)}" if t.name != nm else "")
                         for nm, t in s.items]
                self.m.cimports.append(f"from {mod} import " + ", ".join(names))
            else:
                raise Unsupported(f"{self.path}: pxd statement {type(s).__name__}")

    def cvar(self, s, extern, cls):
        base = self.base_type(s.base_type)
        out = []
        for d in s.declarators:
            name, typ, func, cname = self.declarator(d, base)
            if func is not None:
                func.flavor = "cpdef" if s.overridable else "cdef"
                func.inline = "inline" in (s.modifiers or [])
                func.cname = cname
                if extern is not None:
                    out.append(self.extern_proc(func, extern))
                elif cls is not None:
                    cls.methods[name] = func
                else:
                    self.m.funcs[name] = func
            else:
                vis = s.visibility if s.visibility in ("public", "readonly") else ""
                if extern is not None:
                    pr = f" {{.importc: {nim_str(cname)}.}}" if cname else ""
                    out.append(f"var {nim_name(name)}*{pr}: {typ}")
                elif cls is not None:
                    cls.fields.append((name, typ, vis))
                    doc = self.attr_doc(s.pos[1])
                    if doc:
                        cls.docs[name] = doc
                else:
                    self.m.globals.append((name, typ, vis))
        return out

    def attr_doc(self, line: int) -> str | None:
        """A string literal on the lines right after a pxd attribute."""
        lines = self.src_lines
        i = line  # 1-based line of the declaration -> next line index
        if i >= len(lines):
            return None
        first = lines[i].strip()
        for q in ('"""', "'''"):
            if first.startswith(q):
                body = first[3:]
                if body.endswith(q) and len(body) >= 3:
                    return body[:-3]
                parts = [body]
                j = i + 1
                while j < len(lines) and q not in lines[j]:
                    parts.append(lines[j])
                    j += 1
                if j < len(lines):
                    parts.append(lines[j].split(q)[0])
                return "\n".join(parts)
        return None

    def extern_proc(self, f: CFunc, extern) -> str:
        ps = []
        for p, t, _ in f.params:
            ps.append(f"{nim_name(p)}: {t}")
        prag = []
        if f.cname:
            prag.append(f"importc: {nim_str(f.cname)}")
        if f.varargs:
            prag.append("varargs")
        if f.nogil and not extern["nogil"]:
            prag.append("nogil")
        if f.exceptval is not None:
            prag.append(f"exceptval: {f.exceptval}" if not f.exceptcheck
                        else f"exceptvalCheck: {f.exceptval}")
        ret = "" if f.ret == "void" else f": {f.ret}"
        prs = f" {{.{', '.join(prag)}.}}" if prag else ""
        return f"proc {nim_name(f.name)}*({'; '.join(ps)}){ret}{prs}"

    def extern_block(self, s):
        header = s.include_file
        nogil = bool(getattr(s, "nogil", False))
        extern = {"header": header, "nogil": nogil}
        push = []
        if header and header != "*":
            push.append(f"header: {nim_str(header)}")
        push.append("importc")
        if s.verbatim_include:
            text = s.verbatim_include
            if '"""' in text:
                raise Unsupported(f"{self.path}: triple quote in verbatim C")
            push.append('verbatim: """\n' + text.rstrip() + '\n"""')
        if nogil:
            push.append("nogil")
        lines = [f"{{.push {', '.join(push)}.}}", ""]
        N = self.N
        body = []
        for st in self.flat(s.body):
            if isinstance(st, N.CVarDefNode):
                body += self.cvar(st, extern, None)
            elif isinstance(st, (N.CStructOrUnionDefNode, N.CEnumDefNode,
                                 N.CTypeDefNode)):
                if body and body[-1] != "":
                    body.append("")
                body += self.ctype(st, extern)
                body.append("")
            elif isinstance(st, N.PassStatNode):
                pass
            else:
                raise Unsupported(f"{self.path}: extern item {type(st).__name__}")
        while body and body[-1] == "":
            body.pop()
        # Cython applies a block's `nogil` to each function; fold it back.
        procs = [i for i, b in enumerate(body) if b.startswith("proc ")]
        if procs and all(re.search(r"\{\..*\bnogil\b.*\.\}$", body[i]) for i in procs):
            for i in procs:
                b = re.sub(r"(\{\.)nogil, |, nogil(?=[,.])", r"\1", body[i])
                body[i] = b.replace(" {.nogil.}", "")
            lines[0] = lines[0][:-2] + ", nogil.}"
        lines += body + ["", "{.pop.}"]
        self.m.decls += lines

    def ctype(self, s, extern) -> list[str]:
        N = self.N
        out = []
        imported = extern is not None
        if isinstance(s, N.CStructOrUnionDefNode):
            kind = s.kind  # struct | union
            prag = []
            if imported:
                if s.typedef_flag:
                    if s.cname and s.cname != s.name:
                        prag.append(f"importc: {nim_str(s.cname)}")
                else:
                    prag.append(f"importc: {nim_str(kind + ' ' + (s.cname or s.name))}")
            if not s.attributes and not imported:
                return []   # forward declaration: the translator adds them
            if s.typedef_flag and not imported:
                prag.append("ctypedef")
            if kind == "union":
                prag.append("union")
            if s.attributes is None or not s.attributes:
                if imported:
                    prag.append("incompleteStruct")
            ps = f" {{.{', '.join(prag)}.}}" if prag else ""
            exp = "*"
            out.append(f"type {nim_name(s.name)}{exp}{ps} = object")
            for attr in s.attributes or []:
                base = self.base_type(attr.base_type)
                for d in attr.declarators:
                    name, typ, func, _ = self.declarator(d, base)
                    if func is not None:
                        raise Unsupported(f"{self.path}: function in struct")
                    out.append(f"  {nim_name(name)}*: {typ}")
            return out
        if isinstance(s, N.CEnumDefNode):
            prag = []
            name = s.name
            if not name:
                self.anon += 1
                name = f"AnonymousEnum{self.anon}"
                prag.append("anonymous")
            elif imported:
                if s.typedef_flag:
                    if s.cname and s.cname != s.name:
                        prag.append(f"importc: {nim_str(s.cname)}")
                else:
                    prag.append(f"importc: {nim_str('enum ' + (s.cname or s.name))}")
            if getattr(s, "visibility", "") == "public" or s.create_wrapper:
                prag.append("cpdef")
            if not s.items:
                prag.append("incompleteEnum")
                ps = f" {{.{', '.join(prag)}.}}"
                out.append(f"type {nim_name(name)}*{ps} = cint")
                return out
            ps = f" {{.{', '.join(prag)}.}}" if prag else ""
            out.append(f"type {nim_name(name)}*{ps} = enum")
            for item in s.items:
                val = f" = {self.expr(item.value)}" if item.value is not None else ""
                cn = f" {{.importc: {nim_str(item.cname)}.}}" if item.cname else ""
                out.append(f"  {nim_name(item.name)}{cn}{val}")
            return out
        if isinstance(s, N.CTypeDefNode):
            base = self.base_type(s.base_type)
            name, typ, func, cname = self.declarator(s.declarator, base)
            if func is not None:
                ps = "; ".join(f"{nim_name(p)}: {t}" for p, t, _ in func.params)
                ret = "" if func.ret == "void" else f": {func.ret}"
                typ = f"proc ({ps}){ret} {{.cdecl.}}"
            prag = ""
            if imported and cname:
                prag = f" {{.importc: {nim_str(cname)}.}}"
            out.append(f"type {nim_name(name)}*{prag} = {typ}")
            return out
        raise Unsupported(type(s).__name__)

    def cclass(self, s):
        N = self.N
        bases = [self.expr(b) for b in (s.bases.args if s.bases else [])]
        if len(bases) > 1:
            raise Unsupported(f"{self.path}: multiple bases for {s.class_name}")
        cls = CClass(name=s.class_name, base=bases[0] if bases else None)
        for d in getattr(s, "decorators", None) or []:
            if "final" in str(getattr(d.decorator, "attribute", "")):
                cls.final = True
        for st in self.flat(s.body):
            if isinstance(st, N.CVarDefNode):
                self.cvar(st, extern=None, cls=cls)
            elif isinstance(st, N.PassStatNode):
                pass
            else:
                raise Unsupported(f"{self.path}: class item {type(st).__name__}")
        self.m.classes[cls.name] = cls
        self.m.order.append(cls.name)


# ---------------------------------------------------------------------------
# Nim expression emission from Python AST

# Nim binary precedence (higher binds tighter).
NIM_PREC = {"or": 3, "xor": 3, "and": 4, "cmp": 5, "..": 6, "&": 7,
            "+": 8, "-": 8, "*": 9, "/": 9, "div": 9, "mod": 9, "%": 9,
            "shl": 9, "shr": 9, "^": 10}
ATOM = 100
PREFIX = 90

# `x.__class__.__name__` / `.__module__`
CLASS_ATTRS = {"__name__": "className", "__module__": "classModule"}

# Special methods NimToCy spells with Nim's own names: Python name ->
# (Nim name, number of parameters including self; None for any).
SPECIAL_METHODS = {
    "__cinit__": ("`=cinit`", None),
    "__init__": ("`=init`", None),
    "__dealloc__": ("`=destroy`", 1),
    "__repr__": ("`=repr`", 1),
    "__bool__": ("`=bool`", 1),
    "__str__": ("`$`", 1),
    "__len__": ("len", 1),
    "__getitem__": ("`[]`", 2),
    "__setitem__": ("`[]=`", 3),
    "__delitem__": ("`=del`", 2),
    "__contains__": ("contains", 2),
    "__iter__": ("items", 1),   # only as a generator (a Nim iterator)
}


def is_int_const(n):
    return isinstance(n, ast.Constant) and type(n.value) is int


INT_TYPES = {"cint", "cuint", "clong", "culong", "clonglong", "culonglong",
             "cshort", "cushort", "cchar", "cuchar", "cschar", "Py_ssize_t",
             "csize_t", "ptrdiff_t"}


class Oracle:
    """C types known from every .pxd of the project: enough to tell which
    operands of Python's `and`/`or`/`not` are C integers (where Nim's
    operators would be bitwise)."""

    def __init__(self):
        self.fields: dict[str, set] = {}
        self.funcs: dict[str, str] = {}
        self.enums: set = set()

    def add(self, m: PxdModel):
        for line in m.decls:
            mt = re.match(r"\s*type (\w+)\*.*= enum", line)
            if mt:
                self.enums.add(mt.group(1))
            mt = re.match(r"\s+(\w+)\*: (.+)$", line)
            if mt:
                self.fields.setdefault(mt.group(1), set()).add(mt.group(2))
            mt = re.match(r"proc (\w+)\*\(.*\): ([^{]+?)( \{.*)?$", line)
            if mt:
                self.funcs[mt.group(1)] = mt.group(2).strip()
        for c in m.classes.values():
            for name, typ, _ in c.fields:
                self.fields.setdefault(name, set()).add(typ)
            for name, f in c.methods.items():
                self.funcs.setdefault(name, f.ret)
        for name, f in m.funcs.items():
            self.funcs[name] = f.ret

    def int_type(self, t: str | None) -> bool:
        if not t:
            return False
        t = t.removeprefix("Const[").removesuffix("]")
        if t.startswith("lib."):
            t = t[4:]
        return t in INT_TYPES or t in self.enums or (
            t.endswith("_t") and not t.startswith("ptr ") and t != "Py_buffer_t")


ORACLE = Oracle()


_TEXT_METHODS = {"join", "format", "replace", "title", "lower", "upper",
                 "strip", "lstrip", "rstrip", "decode", "encode"}


def is_text(n, local_types) -> bool:
    """Whether `n` is evidently a str or bytes: its `+` is Nim's `&`."""
    if isinstance(n, ast.JoinedStr):
        return True
    if isinstance(n, ast.Constant):
        return isinstance(n.value, (str, bytes))
    if isinstance(n, ast.Name):
        t = (local_types.get(n.id) or "").replace("OrNone[", "").rstrip("]")
        return t in ("PyStr", "PyBytes", "string")
    if isinstance(n, ast.BinOp) and isinstance(n.op, ast.Add):
        return is_text(n.left, local_types) or is_text(n.right, local_types)
    if isinstance(n, ast.IfExp):
        return is_text(n.body, local_types) or is_text(n.orelse, local_types)
    if isinstance(n, ast.Call):
        f = n.func
        if isinstance(f, ast.Name):
            return f.id in ("str", "repr", "bytes")
        return isinstance(f, ast.Attribute) and f.attr in _TEXT_METHODS
    return False


def is_c_int(n, local_types) -> bool:
    """Whether an expression is (as far as the pxd files tell) a C integer."""
    o = ORACLE
    if isinstance(n, ast.Constant):
        return type(n.value) is int
    if isinstance(n, ast.Name):
        return o.int_type(local_types.get(n.id))
    if isinstance(n, ast.Attribute):
        types = o.fields.get(n.attr)
        if isinstance(n.value, ast.Name) and n.value.id == "lib":
            return n.attr.isupper() or n.attr in o.enums  # constants / enum values
        return bool(types) and all(o.int_type(t) for t in types)
    if isinstance(n, ast.Call):
        f = n.func
        name = f.attr if isinstance(f, ast.Attribute) else getattr(f, "id", None)
        return name is not None and o.int_type(o.funcs.get(name))
    if isinstance(n, ast.Subscript) and isinstance(n.value, ast.Attribute):
        # `x.linesize[i]`: an element of a C array (or pointer) field
        types = o.fields.get(n.value.attr)
        elems = [re.sub(r"^(array\[\w+, (.+)\]|ptr (.+))$", r"\2\3", t) for t in types or ()]
        return bool(elems) and all(e != t for e, t in zip(elems, types)) and \
            all(o.int_type(e) for e in elems)
    if isinstance(n, ast.BinOp) and isinstance(n.op, (ast.Add, ast.Sub, ast.Mult,
                                                      ast.FloorDiv, ast.Mod,
                                                      ast.BitAnd, ast.BitOr, ast.BitXor,
                                                      ast.LShift, ast.RShift)):
        return is_c_int(n.left, local_types) and is_c_int(n.right, local_types)
    if isinstance(n, ast.UnaryOp) and isinstance(n.op, (ast.USub, ast.Invert)):
        return is_c_int(n.operand, local_types)
    return False


PY_BUILTINS = set(dir(builtins))


class Emitter:
    def __init__(self, conv: "Converter"):
        self.c = conv

    def __call__(self, n) -> str:
        return self.e(n)[0]

    def p(self, n, need: int) -> str:
        code, prec = self.e(n)
        return f"({code})" if prec < need else code

    # whether the expression being emitted is only tested for truth
    # (an `if`/`while` condition, ...), which lets `a or b` on C integers
    # become `a != 0 or b != 0`; elsewhere it keeps Python's value
    boolctx = False

    def test(self, n) -> str:
        self.boolctx = True
        try:
            return self.e(n)[0]
        finally:
            self.boolctx = False

    def e(self, n):  # -> (code, prec)
        m = getattr(self, "e_" + type(n).__name__, None)
        if m is None:
            raise Unsupported(f"line {getattr(n, 'lineno', '?')}: expression {type(n).__name__}")
        self.cur_bool, saved = self.boolctx, self.boolctx
        self.boolctx = False
        try:
            return m(n)
        finally:
            self.boolctx = saved

    # literals
    def e_Constant(self, n):
        v = n.value
        if v is None:
            return "nil", ATOM
        if v is True:
            return "true", ATOM
        if v is False:
            return "false", ATOM
        if isinstance(v, bool):
            pass
        if isinstance(v, int):
            if v < 0:
                return str(v), PREFIX
            return str(v), ATOM
        if isinstance(v, float):
            r = repr(v)
            if r in ("inf", "nan"):
                return f"PyFloat({nim_str(r)})", ATOM
            return r, ATOM
        if isinstance(v, str):
            return nim_str(v), ATOM
        if isinstance(v, bytes):
            return nim_bytes(v), ATOM
        if v is Ellipsis:
            return "Ellipsis", ATOM
        raise Unsupported(f"constant {v!r}")

    def e_Name(self, n):
        if n.id in self.c.renames:
            return self.c.renames[n.id], ATOM
        if n.id in PY_BUILTIN_TYPES:
            return PY_BUILTIN_TYPES[n.id], ATOM
        return nim_name(n.id), ATOM

    def e_Attribute(self, n):
        # cython.* specials
        dotted = self.c.dotted(n)
        if dotted == "cython.NULL":
            return "nil", ATOM
        if n.attr in CLASS_ATTRS and isinstance(n.value, ast.Attribute) \
                and n.value.attr == "__class__":
            return f"{self.p(n.value.value, ATOM)}.{CLASS_ATTRS[n.attr]}", ATOM
        if dotted and dotted.startswith("cython.") and dotted[7:] in CYTHON_TYPES:
            return CYTHON_TYPES[dotted[7:]], ATOM
        return f"{self.p(n.value, ATOM)}.{nim_name(n.attr)}", ATOM

    def e_List(self, n):
        return "[" + ", ".join(self(x) for x in n.elts) + "]", ATOM

    def e_Tuple(self, n):
        if len(n.elts) == 1:
            return f"({self(n.elts[0])},)", ATOM
        return "(" + ", ".join(self(x) for x in n.elts) + ")", ATOM

    def e_Set(self, n):
        return "{" + ", ".join(self(x) for x in n.elts) + "}", ATOM

    def e_Dict(self, n):
        if not n.keys:
            return "{:}", ATOM
        parts = []
        for k, v in zip(n.keys, n.values):
            if k is None:
                parts.append(f"**{self.p(v, PREFIX)}")
            else:
                parts.append(f"{self(k)}: {self(v)}")
        return "{" + ", ".join(parts) + "}", ATOM

    def e_Starred(self, n):
        return f"*{self.p(n.value, PREFIX)}", PREFIX

    def e_JoinedStr(self, n):
        # `&` is a prefix operator: `(&"...").encode()` needs parentheses
        return "&" + nim_str(self.fstring_body(n)), PREFIX

    def fstring_body(self, n) -> str:
        out = []
        for part in n.values:
            if isinstance(part, ast.Constant):
                out.append(part.value.replace("{", "{{").replace("}", "}}"))
            else:
                out.append(self.fvalue(part))
        return "".join(out)

    def fvalue(self, fv) -> str:
        expr = self(fv.value)
        conv = {-1: "", 115: "!s", 114: "!r", 97: "!a"}[fv.conversion]
        spec = ""
        if fv.format_spec is not None:
            spec = ":" + self.fstring_body(fv.format_spec)
        return "{" + expr + conv + spec + "}"

    # operators
    def e_BinOp(self, n):
        op = n.op
        simple = {ast.Add: "+", ast.Sub: "-", ast.Mult: "*", ast.Div: "/",
                  ast.FloorDiv: "div", ast.LShift: "shl", ast.RShift: "shr",
                  ast.Pow: "^"}
        if type(op) in simple:
            sym = simple[type(op)]
            if sym == "+" and (is_text(n.left, self.c.local_types)
                               or is_text(n.right, self.c.local_types)):
                sym = "&"   # Nim concatenates strings with `&`
            prec = NIM_PREC[sym]
            if sym == "^":  # right associative
                return f"{self.p(n.left, prec + 1)} ^ {self.p(n.right, prec)}", prec
            return f"{self.p(n.left, prec)} {sym} {self.p(n.right, prec + 1)}", prec
        if isinstance(op, ast.Mod):
            sym = "%" if isinstance(n.left, (ast.Constant, ast.JoinedStr)) and \
                isinstance(getattr(n.left, "value", None), str) else "mod"
            prec = NIM_PREC[sym]
            return f"{self.p(n.left, prec)} {sym} {self.p(n.right, prec + 1)}", prec
        bit = {ast.BitAnd: ("and", "bitand"), ast.BitOr: ("or", "bitor"),
               ast.BitXor: ("xor", "bitxor")}
        if type(op) in bit:
            # std/bitops spellings: unambiguous whatever the operand types
            word, fn = bit[type(op)]
            if is_c_int(n.left, self.c.local_types) and \
                    is_c_int(n.right, self.c.local_types):
                # Nim's own operators, bitwise on integers
                prec = NIM_PREC[word]
                return (f"{self.p(n.left, prec)} {word} "
                        f"{self.p(n.right, prec + 1)}"), prec
            return f"{fn}({self(n.left)}, {self(n.right)})", ATOM
        if isinstance(op, ast.MatMult):
            raise Unsupported("@ operator")
        raise Unsupported(f"binop {type(op).__name__}")

    def e_UnaryOp(self, n):
        if isinstance(n.op, ast.Not):
            if is_c_int(n.operand, self.c.local_types):
                # Nim's `not` on an integer is bitwise
                return f"{self.p(n.operand, NIM_PREC['cmp'] + 1)} == 0", NIM_PREC["cmp"]
            self.boolctx = True
            return f"not {self.p(n.operand, PREFIX)}", PREFIX
        if isinstance(n.op, ast.USub):
            if isinstance(n.operand, ast.Constant):
                return f"-{self(n.operand)}", PREFIX
            return f"-{self.p(n.operand, PREFIX)}", PREFIX
        if isinstance(n.op, ast.UAdd):
            return f"+{self.p(n.operand, PREFIX)}", PREFIX
        if isinstance(n.op, ast.Invert):
            if is_c_int(n.operand, self.c.local_types):
                return f"not {self.p(n.operand, PREFIX)}", PREFIX
            return f"bitnot({self(n.operand)})", ATOM
        raise Unsupported("unary op")

    def e_BoolOp(self, n):
        word = "and" if isinstance(n.op, ast.And) else "or"
        prec = NIM_PREC[word]
        ctx = self.cur_bool
        parts = []
        if not ctx and any(is_c_int(v, self.c.local_types) for v in n.values):
            # the value of `a or b` is used, and Nim's `or` is bitwise here
            fn = "pyAnd" if word == "and" else "pyOr"
            return f"{fn}({', '.join(self(v) for v in n.values)})", ATOM
        for v in n.values:
            self.boolctx = ctx
            if is_c_int(v, self.c.local_types):
                # Nim's `and`/`or` on integers are bitwise
                parts.append(f"{self.p(v, NIM_PREC['cmp'] + 1)} != 0")
            else:
                parts.append(self.p(v, prec + 1))
        return f" {word} ".join(parts), prec

    def e_Compare(self, n):
        ops = {ast.Eq: "==", ast.NotEq: "!=", ast.Lt: "<", ast.LtE: "<=",
               ast.Gt: ">", ast.GtE: ">=", ast.In: "in", ast.NotIn: "notin",
               ast.Is: "is", ast.IsNot: "isnot"}
        prec = NIM_PREC["cmp"]
        out = self.p(n.left, prec + 1)
        for op, right in zip(n.ops, n.comparators):
            sym = ops[type(op)]
            if sym in ("is", "isnot") and isinstance(right, ast.Constant) and right.value is None:
                sym = "==" if sym == "is" else "!="
            out += f" {sym} {self.p(right, prec + 1)}"
        return out, prec

    def e_IfExp(self, n):
        return f"(if {self.test(n.test)}: {self(n.body)} else: {self(n.orelse)})", ATOM

    def e_NamedExpr(self, n):
        # the value is named after the `;`, as Nim requires of a statement
        # list used as an expression
        t = self(n.target)
        return f"(var {t} = {self(n.value)}; {t})", ATOM

    def e_Lambda(self, n):
        params = self.c.params_of(n.args, is_lambda=True)
        return f"(proc ({params}): auto = {self(n.body)})", ATOM

    def e_Await(self, n):
        raise Unsupported("await")

    def e_Yield(self, n):
        return (f"yield {self(n.value)}" if n.value else "yield"), 0

    def e_YieldFrom(self, n):
        return f"yieldFrom {self(n.value)}", 0

    # subscripts / slices
    def e_Subscript(self, n):
        return f"{self.p(n.value, ATOM)}[{self.index(n.slice)}]", ATOM

    def index(self, s) -> str:
        if isinstance(s, ast.Slice):
            if s.step is not None:
                parts = [self(x) if x is not None else "nil"
                         for x in (s.lower, s.upper, s.step)]
                return f"slice({', '.join(parts)})"
            lo = self.p(s.lower, NIM_PREC[".."] + 1) if s.lower is not None else "0"
            if s.upper is None:
                return f"{lo}..^1"
            hi = self.p(s.upper, NIM_PREC[".."] + 1)
            if hi.startswith("-"):
                hi = f"({hi})"
            return f"{lo}..<{hi}"
        if isinstance(s, ast.Tuple):
            return ", ".join(self.index(x) for x in s.elts)
        return self(s)

    # calls
    def e_Call(self, n):
        f = n.func
        dotted = self.c.dotted(f)
        args = [self(a) for a in n.args]
        for kw in n.keywords:
            if kw.arg is None:
                args.append(f"**{self.p(kw.value, PREFIX)}")
            else:
                args.append(f"{nim_name(kw.arg)} = {self(kw.value)}")
        if dotted and dotted.startswith("cython."):
            name = dotted[7:]
            if name == "cast" and len(n.args) == 2 and not n.keywords:
                return f"cast[{self.c.ann(n.args[0])}]({self(n.args[1])})", ATOM
            if name == "cast" and len(n.args) == 2:
                kws = ", ".join(f"{k.arg} = {self(k.value)}" for k in n.keywords)
                return f"castChecked[{self.c.ann(n.args[0])}]({self(n.args[1])}, {kws})", ATOM
            if name == "address" and len(n.args) == 1:
                return f"addr({self(n.args[0])})", ATOM
            if name == "sizeof" and len(n.args) == 1:
                return f"sizeof({self.c.ann_or_expr(n.args[0])})", ATOM
            if name == "operator.dereference" and len(n.args) == 1:
                return f"{self.p(n.args[0], ATOM)}[]", ATOM
            if name in ("declare",):
                raise Unsupported("cython.declare in expression")
            if name in CYTHON_TYPES and len(n.args) == 1:
                return f"{CYTHON_TYPES[name]}({self(n.args[0])})", ATOM
        if isinstance(f, ast.Name) and f.id in PY_BUILTINS and f.id in self.c.members \
                and n.args and f.id not in self.c.renames:
            return f"builtins.{f.id}({', '.join(args)})", ATOM
        return f"{self.p(f, ATOM)}({', '.join(args)})", ATOM

    # comprehensions: `[for x in xs: (if c: f(x))]`
    def comp(self, gens, body: str) -> str:
        inner = body
        for g in reversed(gens):
            for cond in reversed(g.ifs):
                inner = f"(if {self.test(cond)}: {inner})"
            if g.is_async:
                raise Unsupported("async comprehension")
            inner = f"for {self.target(g.target)} in {self.iterable(g.iter)}: {inner}"
        return inner

    def iterable(self, n) -> str:
        """What a `for` iterates: `range(n)` and `range(a, b)` are Nim's
        `0 ..< n` and `a ..< b`."""
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id == "range" \
                and "range" not in self.c.renames and not n.keywords \
                and len(n.args) in (1, 2) and not any(isinstance(a, ast.Starred) for a in n.args):
            def operand(a):
                text = self(a)
                simple = isinstance(a, (ast.Name, ast.Constant, ast.Attribute, ast.Call, ast.Subscript)) \
                    and not (isinstance(a, ast.Constant) and isinstance(a.value, (int, float)) and a.value < 0)
                return text if simple else f"({text})"
            lo = "0" if len(n.args) == 1 else operand(n.args[0])
            return f"{lo} ..< {operand(n.args[-1])}"
        return self(n)

    def target(self, t, nested=False) -> str:
        if isinstance(t, ast.Tuple):
            inner = ", ".join(self.target(x, True) for x in t.elts)
            return f"({inner})" if nested else inner
        if isinstance(t, ast.Starred):
            raise Unsupported("starred loop target")
        return self(t)

    def e_ListComp(self, n):
        return "[" + self.comp(n.generators, self(n.elt)) + "]", ATOM

    def e_SetComp(self, n):
        return "{" + self.comp(n.generators, self(n.elt)) + "}", ATOM

    def e_GeneratorExp(self, n):
        return "(" + self.comp(n.generators, self(n.elt)) + ")", ATOM

    def e_DictComp(self, n):
        body = "{" + f"{self(n.key)}: {self(n.value)}" + "}"
        return "{" + self.comp(n.generators, body) + "}", ATOM


# ---------------------------------------------------------------------------
# Python module -> Nim


def gather_comments(src: str):
    """line -> (text, standalone)"""
    out = {}
    try:
        toks = tokenize.generate_tokens(io.StringIO(src).readline)
        prev_line_code = set()
        for tok in toks:
            if tok.type == tokenize.COMMENT:
                standalone = tok.line.strip().startswith("#")
                out[tok.start[0]] = (tok.string, standalone)
    except tokenize.TokenError:
        pass
    return out


class Converter:
    def __init__(self, py_path: str | None, pxd: PxdModel | None,
                 module_name: str):
        self.py_path = py_path
        self.pxd = pxd or PxdModel()
        self.modname = module_name
        self.out: list[str] = []
        self.em = Emitter(self)
        self.comments = {}
        self.emitted_comment_lines = set()
        self.classes: dict[str, str] = {}   # name -> "cclass" | "pyclass"
        self.cimports: list[str] = []
        self.imports: list[str] = []
        self.renames: dict[str, str] = {}   # Python local -> Nim name
        self.all_renames: dict[str, str] = {}
        self.local_types: dict[str, str] = {}  # typed locals/params -> Nim type
        self.members: set = set()

    # --- utilities ---------------------------------------------------------
    def dotted(self, n) -> str | None:
        parts = []
        while isinstance(n, ast.Attribute):
            parts.append(n.attr)
            n = n.value
        if isinstance(n, ast.Name):
            parts.append(n.id)
            return ".".join(reversed(parts))
        return None

    def ann(self, a) -> str:
        """Python annotation / cython type expression -> Nim type."""
        if a is None:
            return "auto"
        if isinstance(a, ast.Constant) and a.value is None:
            return "void"
        if isinstance(a, ast.Constant) and isinstance(a.value, str):
            try:
                inner = ast.parse(a.value, mode="eval").body
            except SyntaxError:
                raise Unsupported(f"line {a.lineno}: string annotation {a.value!r}")
            return self.ann(inner)
        d = self.dotted(a)
        if d is not None:
            if d.startswith("cython."):
                rest = d[7:]
                if rest in CYTHON_TYPES:
                    return CYTHON_TYPES[rest]
                return d
            if d in PY_BUILTIN_TYPES:
                return PY_BUILTIN_TYPES[d]
            return ".".join(nim_name(p) for p in d.split("."))
        if isinstance(a, ast.Subscript):
            base = self.dotted(a.value)
            sl = a.slice
            if base == "cython.pointer":
                return f"ptr {self.ann(sl)}"
            if base == "cython.const":
                return f"Const[{self.ann(sl)}]"
            if isinstance(sl, ast.Slice):
                # memoryview: T[:] / T[::1]
                if sl.lower is None and sl.upper is None and sl.step is None:
                    return f"MemoryView[{self.ann(a.value)}]"
                if sl.lower is None and sl.upper is None and is_int_const(sl.step) \
                        and sl.step.value == 1:
                    return f"MemoryViewC[{self.ann(a.value)}]"
                raise Unsupported(f"line {a.lineno}: memoryview {ast.unparse(a)}")
            if is_int_const(sl) or (isinstance(sl, ast.Name) and sl.id.isupper()):
                return f"array[{self.em(sl)}, {self.ann(a.value)}]"
            generic = {"list": "PyListOf", "set": "PySetOf", "dict": "PyDictOf"}
            args = sl.elts if isinstance(sl, ast.Tuple) else [sl]
            if base in generic:
                return f"{generic[base]}[{', '.join(self.ann(x) for x in args)}]"
            if base == "tuple":
                if len(args) == 2 and isinstance(args[1], ast.Constant) and args[1].value is Ellipsis:
                    return f"PyTupleOf[{self.ann(args[0])}]"
                return "(" + ", ".join(self.ann(x) for x in args) + ")"
            if base is not None:
                return f"{self.ann(a.value)}[{', '.join(self.ann(x) for x in args)}]"
        if isinstance(a, ast.Call):
            d = self.dotted(a.func)
            if d == "cython.pointer" and len(a.args) == 1:
                return f"ptr {self.ann(a.args[0])}"
        if isinstance(a, ast.BinOp) and isinstance(a.op, ast.BitOr):
            parts = []

            def flat(x):
                if isinstance(x, ast.BinOp) and isinstance(x.op, ast.BitOr):
                    flat(x.left)
                    flat(x.right)
                else:
                    parts.append(x)
            flat(a)
            none = [x for x in parts if isinstance(x, ast.Constant) and x.value is None]
            if len(parts) == 2 and none and parts[1] is none[0]:
                return f"OrNone[{self.ann(parts[0])}]"
            names = ["NoneType" if (isinstance(x, ast.Constant) and x.value is None)
                     else self.ann(x) for x in parts]
            return f"PyUnion[{', '.join(names)}]"
        raise Unsupported(f"line {getattr(a, 'lineno', '?')}: annotation {ast.unparse(a)}")

    def ann_or_expr(self, a) -> str:
        try:
            return self.ann(a)
        except Unsupported:
            return self.em(a)

    def emit(self, ind: int, line: str):
        self.out.append(("  " * ind + line) if line else "")

    def comments_before(self, line: int, ind: int):
        for ln in sorted(k for k in self.comments if k < line and k not in self.emitted_comment_lines):
            text, _ = self.comments[ln]
            self.emitted_comment_lines.add(ln)
            self.emit(ind, text)

    def trailing_comment(self, node) -> str:
        ln = getattr(node, "lineno", None)
        if ln is None or ln in self.emitted_comment_lines:
            return ""
        c = self.comments.get(ln)
        if c and not c[1] and getattr(node, "end_lineno", ln) == ln:
            self.emitted_comment_lines.add(ln)
            return "  " + c[0]
        return ""

    def doc_lines(self, doc: str, ind: int):
        import inspect
        text = inspect.cleandoc(doc)
        for line in text.splitlines():
            self.emit(ind, ("## " + line).rstrip())

    # --- params ----------------------------------------------------------
    def params_of(self, a: ast.arguments, self_type: str | None = None,
                  first_kind: str = "self", is_lambda=False) -> str:
        out = []
        posonly = list(a.posonlyargs)
        regular = list(a.args)
        allpos = posonly + regular
        defaults = [None] * (len(allpos) - len(a.defaults)) + list(a.defaults)
        for i, arg in enumerate(allpos):
            dflt = defaults[i]
            if i == 0 and self_type is not None and first_kind != "static":
                if first_kind == "self":
                    out.append(f"{nim_name(arg.arg)}: {self_type}")
                else:
                    out.append(f"{nim_name(arg.arg)}: typedesc[{self_type}]")
                continue
            out.append(self.param(arg, dflt, i))
            if posonly and i == len(posonly) - 1:
                out.append("_: PosOnly")
        if self_type is not None and first_kind == "static":
            out.insert(0, f"_: typedesc[{self_type}]")
        if a.vararg:
            t = self.ann(a.vararg.annotation) if a.vararg.annotation else "PyObject"
            out.append(f"{nim_name(a.vararg.arg)}: varargs[{t}]")
        elif a.kwonlyargs:
            out.append("_: KwOnly")
        for arg, dflt in zip(a.kwonlyargs, a.kw_defaults):
            out.append(self.param(arg, dflt))
        if a.kwarg:
            out.append(f"{nim_name(a.kwarg.arg)}: PyKwargs")
        return "; ".join(out)

    def param(self, arg, dflt, pos=None) -> str:
        t = self.ann(arg.annotation)
        name = self.local(arg.arg)
        pxd = getattr(self, "pxd_params", None)
        if pxd is not None and pos is not None and pos < len(pxd) and prefer_pxd(t, pxd[pos]):
            t = pxd[pos]
        s = f"{name}: {t}"
        if dflt is not None:
            s += f" = {self.em(dflt)}"
        return s

    # --- module ------------------------------------------------------------
    def convert(self) -> str:
        src = open(self.py_path, encoding="utf-8").read() if self.py_path else ""
        tree = ast.parse(src)
        self.comments = gather_comments(src)
        # members of classes, which a builtin call `id(self)` would reach
        # under Nim's call syntax (`id(x)` is `x.id`)
        self.members = set(ORACLE.fields) | set(ORACLE.funcs) | {
            x.name for c in ast.walk(tree) if isinstance(c, ast.ClassDef)
            for x in c.body if isinstance(x, ast.FunctionDef)}
        body = list(tree.body)
        if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
                and isinstance(body[0].value.value, str):
            self.doc_lines(body[0].value.value, 0)
            self.emit(0, "")
            body = body[1:]
        # imports first (py + pxd), deduplicated
        imports = list(self.pxd.cimports)
        rest = []
        for st in body:
            if isinstance(st, (ast.Import, ast.ImportFrom)) and not self.comments_between(st):
                imports += self.import_lines(st)
            else:
                rest.append(st)
        for line in merge_imports(imports):
            self.emit(0, line)
        # what the pxd cimports is part of its interface: `export` keeps it
        # there (and in its place, which decides the module's import order)
        exports = []
        for line in self.pxd.cimports:
            m = re.match(r"from \S+ import (.*)$", line)
            if m:
                exports += [x.split(" as ")[-1].strip() for x in m.group(1).split(",")]
        if exports:
            self.emit(0, "export " + ", ".join(dict.fromkeys(exports)))
        if imports:
            self.emit(0, "")
        # declarations from the pxd (externs, structs, typedefs)
        if self.pxd.decls:
            for line in self.pxd.decls:
                self.emit(0, line)
            self.emit(0, "")
        for name, typ, vis in self.pxd.globals:
            self.emit(0, f"var {nim_name(name)}*: {typ}")
        # classes declared in the pxd but never defined in the py
        defined = {st.name for st in rest if isinstance(st, ast.ClassDef)}
        for cname in self.pxd.order:
            if cname not in defined:
                self.cclass_type(self.pxd.classes[cname], None, 0)
                self.emit(0, "")
        for st in rest:
            self.module_stmt(st)
        self.comments_before(10**9, 0)
        while self.out and self.out[-1] == "":
            self.out.pop()
        return "\n".join(self.out) + "\n"

    def comments_between(self, st) -> bool:
        return False

    def import_lines(self, st) -> list[str]:
        if isinstance(st, ast.Import):
            out = []
            for a in st.names:
                if a.name == "cython":
                    continue
                if a.name.startswith("cython.cimports."):
                    path = modpath(a.name[len("cython.cimports."):])
                    out.append(f"import {path}" + (f" as {a.asname}" if a.asname else ""))
                    continue
                out.append(f"import py/{modpath(a.name)}" + (f" as {a.asname}" if a.asname else ""))
            return out
        mod = st.module or ""
        if st.level:
            pkg = self.modname.split(".")[:-st.level]
            mod = ".".join(pkg + ([mod] if mod else []))
        names = []
        for a in st.names:
            names.append(nim_name(a.name) + (f" as {nim_name(a.asname)}" if a.asname else ""))
        if mod == "cython.cimports":
            out = []
            for a in st.names:
                out.append(f"import {modpath(a.name)}" + (f" as {a.asname}" if a.asname else ""))
            return out
        if mod.startswith("cython.cimports."):
            path = modpath(mod[len("cython.cimports."):])
            return [f"from {path} import " + ", ".join(names)]
        if mod == "cython":
            return []
        if any(a.asname for a in st.names):
            out = []
            for a in st.names:
                if a.asname:
                    out.append(f"from py/{modpath(mod)} import {nim_name(a.name)} as {nim_name(a.asname)}")
                else:
                    out.append(f"from py/{modpath(mod)} import {nim_name(a.name)}")
            return out
        return [f"from py/{modpath(mod)} import " + ", ".join(names)]

    def module_stmt(self, st):
        self.comments_before(st.lineno, 0)
        if isinstance(st, ast.ClassDef):
            self.classdef(st)
            self.emit(0, "")
        elif isinstance(st, (ast.FunctionDef, ast.AsyncFunctionDef)):
            self.funcdef(st, 0, cls=None)
            self.emit(0, "")
        elif isinstance(st, ast.Assign) and len(st.targets) == 1 and \
                isinstance(st.targets[0], ast.Name) and isinstance(st.value, ast.Call) and \
                self.dotted(st.value.func) == "cython.typedef" and len(st.value.args) == 1 and \
                not isinstance(st.value.args[0], ast.Constant):
            # `Buf = cython.typedef(T)`: a type alias
            self.emit(0, f"type {nim_name(st.targets[0].id)} = {self.ann(st.value.args[0])}")
        else:
            scope = Scope(module=True)
            self.stmt(st, 0, scope)
            if isinstance(st, (ast.If, ast.For, ast.While, ast.Try, ast.With)):
                self.emit(0, "")

    # --- classes -----------------------------------------------------------
    def decorator_names(self, decs):
        return [ast.unparse(d) for d in decs]

    def classdef(self, c: ast.ClassDef):
        decs = self.decorator_names(c.decorator_list)
        is_cclass = "cython.cclass" in decs
        body = list(c.body)
        doc = None
        if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
                and isinstance(body[0].value.value, str):
            doc = body[0].value.value
            body = body[1:]
        if is_cclass:
            self.classes[c.name] = "cclass"
            decl = self.pxd.classes.get(c.name)
            if decl is None:
                bases = [self.em(b) for b in c.bases]
                decl = CClass(name=c.name, base=bases[0] if bases else None)
                decl.local = True
            decl.final = decl.final or "cython.final" in decs
            extra = [d for d in decs if d not in ("cython.cclass", "cython.final")]
            fields_from_body = []
            for st in body:
                if isinstance(st, ast.AnnAssign) and isinstance(st.target, ast.Name):
                    fields_from_body.append(st)
                elif self.is_declare_field(st):
                    fields_from_body.append(st)
            self.cclass_type(decl, doc, 0, extra, fields_from_body)
            for st in body:
                if isinstance(st, (ast.FunctionDef, ast.AsyncFunctionDef)):
                    self.emit(0, "")
                    self.comments_before(st.lineno, 0)
                    self.funcdef(st, 0, cls=c.name, cls_kind="cclass")
                elif isinstance(st, (ast.Pass, ast.AnnAssign)) or self.is_declare_field(st):
                    pass
                else:
                    raise Unsupported(f"line {st.lineno}: cdef class body statement {type(st).__name__}")
            return
        # Python class
        self.classes[c.name] = "pyclass"
        bases = [self.em(b) for b in c.bases]
        prag = ["pyclass"]
        if c.keywords:
            raise Unsupported(f"line {c.lineno}: class keywords")
        of = ""
        if len(bases) == 1:
            of = f" of {bases[0]}"
        elif len(bases) > 1:
            prag.append(f"bases: [{', '.join(bases)}]")
        for d in c.decorator_list:
            prag.append(f"decorator: {self.em(d)}")
        self.emit(0, "type")
        self.emit(1, f"{nim_name(c.name)} {{.{', '.join(prag)}.}} = ref object{of}")
        if doc:
            self.doc_lines(doc, 2)
        methods = []
        for st in body:
            self.comments_before(st.lineno, 2)
            if isinstance(st, ast.Assign) and len(st.targets) == 1 and isinstance(st.targets[0], ast.Name):
                self.emit(2, f"{nim_name(st.targets[0].id)} = {self.em(st.value)}{self.trailing_comment(st)}")
            elif isinstance(st, ast.AnnAssign) and isinstance(st.target, ast.Name):
                v = f" = {self.em(st.value)}" if st.value is not None else ""
                a = st.annotation
                if isinstance(a, ast.Constant) and isinstance(a.value, str) and st.value is not None:
                    # a string annotation documents an enum member
                    self.emit(2, f"{nim_name(st.target.id)} {{.annotation: {nim_str(a.value)}.}}"
                              f"{v}{self.trailing_comment(st)}")
                else:
                    self.emit(2, f"{nim_name(st.target.id)}: {self.ann(a)}{v}{self.trailing_comment(st)}")
            elif isinstance(st, (ast.FunctionDef, ast.AsyncFunctionDef)):
                methods.append(st)
            elif isinstance(st, ast.Pass):
                pass
            else:
                raise Unsupported(f"line {st.lineno}: class body statement {type(st).__name__}")
        for m in methods:
            self.emit(0, "")
            self.comments_before(m.lineno, 0)
            self.funcdef(m, 0, cls=c.name, cls_kind="pyclass")

    def is_declare_field(self, st) -> bool:
        return isinstance(st, ast.Assign) and len(st.targets) == 1 and \
            isinstance(st.targets[0], ast.Name) and isinstance(st.value, ast.Call) and \
            self.dotted(st.value.func) == "cython.declare"

    def cclass_type(self, decl: CClass, doc, ind, extra_decs=(), body_fields=()):
        prag = []
        if decl.final:
            prag.append("final")
        for d in extra_decs:
            prag.append(f"decorator: {d}")
        ps = f" {{.{', '.join(prag)}.}}" if prag else ""
        of = f" of {decl.base}" if decl.base else " of RootObj"
        self.emit(ind, "type")
        exp = "" if getattr(decl, "local", False) else "*"
        self.emit(ind + 1, f"{nim_name(decl.name)}{exp}{ps} = ref object{of}")
        if doc:
            self.doc_lines(doc, ind + 2)
        # pxd fields are visible to every module that cimports the class
        for name, typ, vis in decl.fields:
            vp = f" {{.{vis}.}}" if vis in ("public", "readonly") else ""
            self.emit(ind + 2, f"{nim_name(name)}*{vp}: {typ}")
            if name in decl.docs:
                self.doc_lines(decl.docs[name], ind + 3)
        known = {name for name, _, _ in decl.fields}
        for st in body_fields:
            tname = st.target.id if isinstance(st, ast.AnnAssign) else st.targets[0].id
            if tname in known:
                continue
            if isinstance(st, ast.AnnAssign):
                if st.value is not None:
                    raise Unsupported(f"line {st.lineno}: cdef class attribute with value")
                self.emit(ind + 2, f"{nim_name(st.target.id)}: {self.ann(st.annotation)}")
                continue
            call = st.value
            vis = ""
            for kw in call.keywords:
                if kw.arg == "visibility" and isinstance(kw.value, ast.Constant):
                    if kw.value.value in ("public", "readonly"):
                        vis = f" {{.{kw.value.value}.}}"
                else:
                    raise Unsupported(f"line {st.lineno}: declare keyword {kw.arg}")
            if len(call.args) != 1:
                raise Unsupported(f"line {st.lineno}: cdef class attribute with value")
            self.emit(ind + 2, f"{nim_name(st.targets[0].id)}{vis}: {self.ann(call.args[0])}")

    # --- functions -----------------------------------------------------------
    def funcdef(self, f, ind, cls, cls_kind=None):
        # Names that Nim cannot tell apart (identifier normalization, and
        # `result`, Nim's implicit return variable) get distinct spellings.
        saved_renames = dict(self.renames)
        names = {x.id for x in ast.walk(f) if isinstance(x, ast.Name)}
        params = {a.arg for a in ast.walk(f) if isinstance(a, ast.arg)}
        self.renames.update(collision_renames(names | params, keep=params))
        allpos = f.args.posonlyargs + f.args.args
        if not cls and allpos and allpos[0].arg == "self" and allpos[0].annotation:
            # a first parameter `self: SomeClass` would make it a method
            new = "selfArg"
            while new in names | params:
                new += "2"
            self.renames["self"] = new
        self.all_renames.update(self.renames)
        decs = list(f.decorator_list)
        prag = []
        kind = "proc"
        name = f.name
        first_kind = "self" if cls else None
        flavor = None
        setter = False
        for d in decs:
            s = ast.unparse(d)
            if s == "cython.cfunc":
                flavor = "cdef"
            elif s == "cython.ccall":
                flavor = "cpdef"
            elif s == "property":
                prag.append("property")
            elif s.endswith(".setter") and isinstance(d, ast.Attribute):
                setter = True
            elif s.endswith(".deleter"):
                raise Unsupported("property deleter")
            elif s == "staticmethod":
                prag.append("staticmethod")
                first_kind = "static"
            elif s == "classmethod":
                prag.append("classmethod")
                first_kind = "cls"
            elif s == "cython.inline":
                prag.append("inline")
            elif s == "cython.nogil":
                prag.append("nogil")
            elif s == "cython.final":
                prag.append("final")
            elif s == "cython.exceptval(check=False)":
                prag.append("noexcept")
            elif s.startswith("cython.exceptval(") and d.args:
                check = [k for k in d.keywords if k.arg == "check"]
                if check and isinstance(check[0].value, ast.Constant) and check[0].value.value:
                    prag.append(f"exceptvalCheck: {self.em(d.args[0])}")
                else:
                    prag.append(f"exceptval: {self.em(d.args[0])}")
            elif s.startswith("cython.exceptval("):
                raise Unsupported(f"decorator {s}")
            elif s == "cython.cdivision(True)":
                prag.append("cdivision")
            elif s == "cython.binding(True)":
                prag.append("binding")
            elif s == "cython.with_gil":
                prag.append("withGil")
            else:
                prag.append(f"decorator: {self.em(d)}")
        # exception spec / nogil from the pxd declaration
        pdecl = None
        if cls and cls in self.pxd.classes:
            pdecl = self.pxd.classes[cls].methods.get(name)
        elif not cls:
            pdecl = self.pxd.funcs.get(name)
        if pdecl:
            if flavor is None:
                # in pure mode a plain def declared cdef/cpdef in the pxd is one
                flavor = pdecl.flavor
            if pdecl.noexcept and "noexcept" not in prag and flavor:
                prag.append("noexcept")
            if pdecl.exceptval is not None and not any(p.startswith("exceptval") for p in prag):
                prag.append(("exceptvalCheck: " if pdecl.exceptcheck else "exceptval: ") + pdecl.exceptval)
            if pdecl.nogil and "nogil" not in prag:
                prag.append("nogil")
            if pdecl.with_gil and "withGil" not in prag:
                prag.append("withGil")
        if cls_kind == "pyclass":
            pass
        elif flavor == "cpdef":
            prag.insert(0, "cpdef")
        elif flavor is None:
            prag.insert(0, "def")
        is_gen = any(isinstance(x, (ast.Yield, ast.YieldFrom)) for x in self.walk_own(f))
        if is_gen:
            kind = "iterator"
        if setter:
            name = name + "="
            nname = f"`{name}`" if _NIM_IDENT.match(name[:-1]) else nim_name(name[:-1])[:-1] + "=`"
        else:
            nname = nim_name(name)
            special, arity = SPECIAL_METHODS.get(name, (None, None))
            plain = (not f.args.vararg and not f.args.kwarg and not f.args.kwonlyargs
                     and not f.args.defaults)
            if cls and special and flavor is None and prag in ([], ["def"]) \
                    and (arity is None or (plain and len(allpos) == arity)) \
                    and is_gen == (name == "__iter__"):
                nname = special
                prag = []   # these are always plain `def`s
        exported = ""
        if not cls and pdecl is not None:
            exported = "*"
        # The pxd declaration is authoritative for C-level types.
        self.pxd_params = [t for _, t, _ in pdecl.params] if pdecl else None
        params = self.params_of(f.args, self_type=nim_name(cls) if cls else None,
                                first_kind=first_kind or "self")
        self.pxd_params = None
        if pdecl is not None and pdecl.ret != "auto" and (
                f.returns is None or prefer_pxd(self.ann(f.returns), pdecl.ret)):
            r = pdecl.ret
            ret = "" if r == "void" else f": {r}"
        elif f.returns is not None:
            r = self.ann(f.returns)
            ret = "" if r == "void" else f": {r}"
        else:
            returns_value = any(isinstance(x, ast.Return) and x.value is not None
                                for x in self.walk_own(f))
            if is_gen or returns_value or flavor in ("cdef", "cpdef"):
                ret = ": auto"
            else:
                ret = ""
            if "property" in prag and not ret:
                ret = ": auto"
        ps = f" {{.{', '.join(prag)}.}}" if prag else ""
        header = f"{kind} {nname}{exported}({params}){ret}{ps} ="
        self.emit(ind, header)
        body = list(f.body)
        if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
                and isinstance(body[0].value.value, str):
            self.doc_lines(body[0].value.value, ind + 1)
            body = body[1:]
            if not body:
                self.renames = saved_renames
                return
        saved_types = self.local_types
        self.local_types = dict(saved_types)
        for a in f.args.posonlyargs + f.args.args + f.args.kwonlyargs:
            if a.annotation is not None:
                try:
                    self.local_types[a.arg] = self.ann(a.annotation)
                except Unsupported:
                    pass
        for x in self.walk_own(f):
            try:
                if isinstance(x, ast.AnnAssign) and isinstance(x.target, ast.Name):
                    self.local_types[x.target.id] = self.ann(x.annotation)
                elif isinstance(x, ast.Assign) and isinstance(x.value, ast.Call) and \
                        self.dotted(x.value.func) == "cython.declare":
                    for t in x.targets:
                        for nm in (t.elts if isinstance(t, ast.Tuple) else [t]):
                            if isinstance(nm, ast.Name):
                                self.local_types[nm.id] = self.ann(x.value.args[0])
            except Unsupported:
                pass
        scope = Scope(params=self.param_names(f.args))
        scope.globals = {n for x in self.walk_own(f) if isinstance(x, ast.Global) for n in x.names}
        scope.count_assignments(f)
        self.block(body, ind + 1, scope)
        self.renames = saved_renames
        self.local_types = saved_types

    def param_names(self, a):
        names = [x.arg for x in a.posonlyargs + a.args + a.kwonlyargs]
        if a.vararg:
            names.append(a.vararg.arg)
        if a.kwarg:
            names.append(a.kwarg.arg)
        return set(names)

    def walk_own(self, f):
        """ast.walk without descending into nested functions/classes."""
        stack = list(ast.iter_child_nodes(f))
        while stack:
            n = stack.pop()
            yield n
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.Lambda)):
                continue
            stack.extend(ast.iter_child_nodes(n))

    # --- statements --------------------------------------------------------
    def block(self, stmts, ind, scope):
        if not stmts:
            self.emit(ind, "discard")
            return
        for st in stmts:
            self.comments_before(st.lineno, ind)
            self.stmt(st, ind, scope)

    def stmt(self, st, ind, scope):
        m = getattr(self, "s_" + type(st).__name__, None)
        if m is None:
            raise Unsupported(f"line {st.lineno}: statement {type(st).__name__}")
        m(st, ind, scope)

    def s_Expr(self, st, ind, scope):
        v = st.value
        if isinstance(v, ast.Constant) and isinstance(v.value, str):
            # a stray string statement (not a docstring)
            self.emit(ind, f"discard {self.em(v)}")
            return
        if isinstance(v, ast.Yield):
            self.emit(ind, self.em(v) + self.trailing_comment(st))
            return
        if isinstance(v, ast.YieldFrom):
            self.emit(ind, self.em(v) + self.trailing_comment(st))
            return
        code = self.em(v)
        if not isinstance(v, (ast.Call,)):
            code = f"discard {code}"
        else:
            # NimToCy, like Nim, refuses to drop a value it can type: the
            # result of a C function or cdef method the .pxd files declare
            f = v.func
            name = f.attr if isinstance(f, ast.Attribute) else getattr(f, "id", None)
            ret = ORACLE.funcs.get(name) if name else None
            if ret and ret.strip() not in ("void", "None", "auto"):
                code = f"discard {code}"
        self.emit(ind, code + self.trailing_comment(st))

    def s_Pass(self, st, ind, scope):
        self.emit(ind, "discard" + self.trailing_comment(st))

    def s_Break(self, st, ind, scope):
        self.emit(ind, "break")

    def s_Continue(self, st, ind, scope):
        self.emit(ind, "continue")

    def s_Return(self, st, ind, scope):
        self.emit(ind, ("return " + self.em(st.value) if st.value is not None else "return")
                  + self.trailing_comment(st))

    def s_Global(self, st, ind, scope):
        self.emit(ind, "global " + ", ".join(nim_name(n) for n in st.names))

    def s_Delete(self, st, ind, scope):
        self.emit(ind, "del " + ", ".join(self.em(t) for t in st.targets))

    def s_Assert(self, st, ind, scope):
        msg = f", {self.em(st.msg)}" if st.msg is not None else ""
        self.emit(ind, f"assert {self.em.test(st.test)}{msg}")

    def s_Raise(self, st, ind, scope):
        if st.exc is None:
            self.emit(ind, "raise")
        elif st.cause is not None:
            self.emit(ind, f"raise {self.em(st.exc)} from {self.em(st.cause)}")
        else:
            self.emit(ind, f"raise {self.em(st.exc)}" + self.trailing_comment(st))

    def s_Import(self, st, ind, scope):
        for line in self.import_lines(st):
            self.emit(ind, line)

    def s_ImportFrom(self, st, ind, scope):
        for line in self.import_lines(st):
            self.emit(ind, line)

    def local(self, name: str) -> str:
        return self.renames.get(name) or nim_name(name)

    def decl_prefix(self, name: str, scope: "Scope") -> str:
        if scope.declare(name):
            return "let " if scope.assign_count.get(name, 0) <= 1 else "var "
        return ""

    def s_Assign(self, st, ind, scope):
        value = st.value
        tc = self.trailing_comment(st)
        if len(st.targets) != 1:
            # a = b = v  ->  b = v; a = b
            last = st.targets[-1]
            self.s_Assign(ast.Assign(targets=[last], value=value, lineno=st.lineno), ind, scope)
            for t in reversed(st.targets[:-1]):
                self.s_Assign(ast.Assign(targets=[t], value=last, lineno=st.lineno), ind, scope)
            return
        t = st.targets[0]
        if isinstance(value, ast.Call) and self.dotted(value.func) == "cython.declare":
            typ = self.ann(value.args[0])
            if isinstance(t, ast.Tuple) and len(value.args) == 1 and not value.keywords \
                    and all(isinstance(x, ast.Name) for x in t.elts):
                for x in t.elts:
                    scope.declare(x.id)
                names = ", ".join(self.local(x.id) for x in t.elts)
                self.emit(ind, f"var {names}: {typ}{tc}")
                return
            if not isinstance(t, ast.Name) or value.keywords:
                raise Unsupported(f"line {st.lineno}: declare target")
            init = f" = {self.em(value.args[1])}" if len(value.args) > 1 else ""
            scope.declare(t.id)
            self.emit(ind, f"var {self.local(t.id)}: {typ}{init}{tc}")
            return
        if isinstance(t, ast.Name):
            pre = self.decl_prefix(t.id, scope)
            self.emit(ind, f"{pre}{self.local(t.id)} = {self.em(value)}{tc}")
        elif isinstance(t, (ast.Tuple, ast.List)):
            names = [x.id for x in t.elts if isinstance(x, ast.Name)]
            if len(names) == len(t.elts) and all(scope.declare_check(n) for n in names):
                for n in names:
                    scope.declare(n)
                kw = "let" if all(scope.assign_count.get(n, 0) <= 1 for n in names) else "var"
                self.emit(ind, f"{kw} ({', '.join(self.local(n) for n in names)}) = {self.em(value)}{tc}")
            else:
                for n in names:
                    scope.declare(n)
                tgt = ", ".join(self.em(x) for x in t.elts)
                self.emit(ind, f"({tgt}) = {self.em(value)}{tc}")
        else:
            self.emit(ind, f"{self.em(t)} = {self.em(value)}{tc}")

    def s_AnnAssign(self, st, ind, scope):
        if not isinstance(st.target, ast.Name):
            if st.value is None:
                raise Unsupported(f"line {st.lineno}: annotated non-name")
            # `self.x: T = v`: the annotation means nothing to Cython here
            self.emit(ind, f"{self.em(st.target)} = {self.em(st.value)}{self.trailing_comment(st)}")
            return
        scope.declare(st.target.id)
        v = f" = {self.em(st.value)}" if st.value is not None else ""
        self.emit(ind, f"var {self.local(st.target.id)}: {self.ann(st.annotation)}{v}{self.trailing_comment(st)}")

    def s_AugAssign(self, st, ind, scope):
        ops = {ast.Add: "+=", ast.Sub: "-=", ast.Mult: "*=", ast.Div: "/="}
        t = self.em(st.target)
        if type(st.op) in ops:
            sym = ops[type(st.op)]
            if sym == "+=" and (is_text(st.target, self.local_types)
                                or is_text(st.value, self.local_types)):
                sym = "&="
            self.emit(ind, f"{t} {sym} {self.em(st.value)}{self.trailing_comment(st)}")
            return
        # x op= y  ->  x = x op y  (operator spelled like a BinOp)
        b = ast.BinOp(left=st.target, op=st.op, right=st.value)
        self.emit(ind, f"{t} = {self.em(b)}{self.trailing_comment(st)}")

    def s_If(self, st, ind, scope):
        self.emit(ind, f"if {self.em.test(st.test)}:{self.trailing_comment(st)}")
        self.block(st.body, ind + 1, scope)
        orelse = st.orelse
        while len(orelse) == 1 and isinstance(orelse[0], ast.If) and \
                orelse[0].col_offset == st.col_offset and self.is_elif(orelse[0]):
            st2 = orelse[0]
            self.comments_before(st2.lineno, ind)
            self.emit(ind, f"elif {self.em.test(st2.test)}:")
            self.block(st2.body, ind + 1, scope)
            orelse = st2.orelse
        if orelse:
            self.emit(ind, "else:")
            self.block(orelse, ind + 1, scope)

    def is_elif(self, node) -> bool:
        return True

    def s_While(self, st, ind, scope):
        if st.orelse:
            raise Unsupported(f"line {st.lineno}: while-else")
        self.emit(ind, f"while {self.em.test(st.test)}:")
        self.block(st.body, ind + 1, scope)

    def s_For(self, st, ind, scope):
        tgt = self.em.target(st.target)
        it = self.em.iterable(st.iter)
        if st.orelse:
            self.emit(ind, f"forElse {tgt} in {it}:")
            self.block(st.body, ind + 1, scope)
            self.emit(ind, "else:")
            self.block(st.orelse, ind + 1, scope)
            return
        self.emit(ind, f"for {tgt} in {it}:{self.trailing_comment(st)}")
        self.block(st.body, ind + 1, scope)

    def s_With(self, st, ind, scope):
        if len(st.items) != 1:
            raise Unsupported(f"line {st.lineno}: multi-item with")
        item = st.items[0]
        d = self.dotted(item.context_expr)
        if d == "cython.nogil" and item.optional_vars is None:
            self.emit(ind, "releaseGil:")
        elif d == "cython.gil" and item.optional_vars is None:
            self.emit(ind, "acquireGil:")
        else:
            ctx = self.em(item.context_expr)
            if item.optional_vars is not None:
                scope.declare(getattr(item.optional_vars, "id", ""))
                self.emit(ind, f"with {ctx} as {self.em(item.optional_vars)}:")
            else:
                self.emit(ind, f"with {ctx}:")
        self.block(st.body, ind + 1, scope)

    def s_Try(self, st, ind, scope):
        if st.orelse:
            raise Unsupported(f"line {st.lineno}: try-else")
        self.emit(ind, "try:")
        self.block(st.body, ind + 1, scope)
        for h in st.handlers:
            self.comments_before(h.lineno, ind)
            if h.type is None:
                head = "except"
            else:
                types = h.type.elts if isinstance(h.type, ast.Tuple) else [h.type]
                ts = [self.em(x) for x in types]
                if h.name:
                    ts[-1] = f"{ts[-1]} as {self.local(h.name)}"
                head = "except " + ", ".join(ts)
            self.emit(ind, head + ":")
            self.block(h.body, ind + 1, scope)
        if st.finalbody:
            self.emit(ind, "finally:")
            self.block(st.finalbody, ind + 1, scope)

    def s_FunctionDef(self, st, ind, scope):
        self.funcdef(st, ind, cls=None)

    def s_ClassDef(self, st, ind, scope):
        raise Unsupported(f"line {st.lineno}: nested class")


class Scope:
    def __init__(self, params=(), module=False):
        self.declared = set(params)
        self.globals = set()
        self.module = module
        self.assign_count = {}

    def count_assignments(self, f):
        for n in ast.walk(f):
            if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Store):
                self.assign_count[n.id] = self.assign_count.get(n.id, 0) + 1
            if isinstance(n, ast.AugAssign) and isinstance(n.target, ast.Name):
                self.assign_count[n.target.id] = self.assign_count.get(n.target.id, 0) + 2
            if isinstance(n, (ast.For, ast.comprehension)):
                for t in ast.walk(n.target):
                    if isinstance(t, ast.Name):
                        # loop variables don't make a later plain assignment a reassignment
                        self.assign_count[t.id] = self.assign_count.get(t.id, 0) + 2

    def declare_check(self, name) -> bool:
        return name not in self.declared and name not in self.globals

    def declare(self, name) -> bool:
        """True when this is the first assignment (needs var/let)."""
        if self.module:
            if name in self.declared:
                return False
            self.declared.add(name)
            return True
        if name in self.declared or name in self.globals:
            return False
        self.declared.add(name)
        return True


# ---------------------------------------------------------------------------


def prefer_pxd(py_type: str, pxd_type: str) -> bool:
    """Whether a pxd parameter/return type replaces the .py annotation."""
    if pxd_type in ("auto", "self") or py_type == pxd_type:
        return False
    if py_type == f"OrNone[{pxd_type}]":
        return False
    return True


def nim_norm(name: str) -> str:
    return name[:1] + name[1:].replace("_", "").lower()


def collision_renames(names, keep=()) -> dict:
    """Python name -> new name, for names equal under Nim's rules (names in
    `keep`, e.g. parameters, keep their spelling)."""
    taken = {nim_norm(n) for n in names}
    groups: dict[str, list] = {}
    for n in sorted(names, key=lambda n: (n not in keep, n)):
        groups.setdefault(nim_norm(n), []).append(n)
    out = {}
    if "result" in names:
        groups.setdefault("result", [])
        groups["result"].insert(0, "#")   # every `result` must move
    for key, group in groups.items():
        for n in group[1:]:
            i = 2
            new = f"{n}{i}" if n != "result" else "resultValue"
            while nim_norm(new) in taken:
                i += 1
                new = f"{n}{i}"
            taken.add(nim_norm(new))
            out[n] = new
    return out


def merge_imports(lines):
    """Deduplicate, folding `from m import ...` lines for the same module."""
    out, froms = [], {}
    for line in lines:
        m = re.match(r"from (\S+) import (.*)$", line)
        if m:
            if m.group(1) in froms:
                names = froms[m.group(1)]
                for n in m.group(2).split(", "):
                    if n not in names:
                        names.append(n)
                continue
            froms[m.group(1)] = m.group(2).split(", ")
            out.append(("from", m.group(1)))
        elif line not in out:
            out.append(line)
    return [f"from {x[1]} import {', '.join(froms[x[1]])}" if isinstance(x, tuple) else x
            for x in out]


def module_name(path: str, root: str) -> str:
    rel = os.path.relpath(os.path.splitext(path)[0], root)
    return rel.replace(os.sep, ".")


_CONTINUES = ("else", "elif", "except", "finally", "of")


def split0(s, sep):
    """`s` split on `sep` outside brackets, strings and backticks."""
    out=[]; d=0; cur=""; q=None; i=0
    while i<len(s):
        c=s[i]
        if q:
            cur+=c
            if c=="\\" and q=='"': cur+=s[i+1]; i+=1
            elif c==q: q=None
        elif c in '"`': q=c; cur+=c
        elif c in "([{": d+=1; cur+=c
        elif c in ")]}": d-=1; cur+=c
        elif d==0 and s.startswith(sep,i): out.append(cur); cur=""; i+=len(sep)-1
        else: cur+=c
        i+=1
    out.append(cur); return out
def merge_params(params):
    """`a: T; b: T` as Nim's `a, b: T` (same type and default), or None."""
    parts=[p.strip() for p in split0(params,";")]
    parsed=[]
    for p in parts:
        nt=split0(p,":")
        if len(nt)<2: return None
        names=nt[0].strip(); rest=":".join(nt[1:]).strip()
        td=split0(rest," = ")
        parsed.append([names, td[0].strip(), " = ".join(td[1:]) if len(td)>1 else None])
    out=[]; changed=False
    for names,typ,default in parsed:
        if out and out[-1][2]==default and out[-1][1]==typ and "{." not in names and "{." not in out[-1][0]:
            out[-1][0]+=", "+names; changed=True
        else: out.append([names,typ,default])
    if not changed: return None
    return "; ".join(n+": "+t+(" = "+d if d is not None else "") for n,t,d in out)
def group_params(l):
    """A proc header with adjacent same-typed parameters grouped."""
    m=re.match(r"(\s*(?:proc|iterator|func|method)\s+(?:`[^`]+`|\w+)\*?\s*)\(", l)
    if not m: return l
    a=m.end(); d=1; i=a; q=None
    while i<len(l) and d:
        c=l[i]
        if q:
            if c=="\\" and q=='"': i+=1
            elif c==q: q=None
        elif c in '"`': q=c
        elif c in "([{": d+=1
        elif c in ")]}": d-=1
        i+=1
    if d: return l
    new=merge_params(l[a:i-1])
    return l if new is None else l[:a]+new+l[i-1:]


# --- implicit returns -------------------------------------------------------
def _ir_indent(l): return len(l) - len(l.lstrip(" "))
def _ir_colon(s, start=0):
    d=0; q=None; i=start
    while i<len(s):
        c=s[i]
        if q:
            if c=="\\" and q=='"': i+=1
            elif c==q: q=None
        elif c in '"`': q=c
        elif c=="'" and i+2<len(s) and (s[i+2]=="'" or (s[i+1]=="\\" and i+3<len(s) and s[i+3]=="'")): i+= 3 if s[i+1]=="\\" else 2
        elif c in "([{": d+=1
        elif c in ")]}": d-=1
        elif c=="#" and d==0: return -1
        elif c==":" and d==0 and (i+1==len(s) or s[i+1]==" "): return i
        i+=1
    return -1
def _ir_is_code(l): return l.strip() and not l.lstrip().startswith("#")
def _ir_stmts(L, a, b, k):
    """statement start indices at indent k in L[a:b] (code lines only)"""
    return [i for i in range(a,b) if _ir_is_code(L[i]) and _ir_indent(L[i])==k]
def _ir_end(L, i, b, k):
    j=i+1
    while j<b and (not L[j].strip() or _ir_indent(L[j])>k or (not _ir_is_code(L[j]) and _ir_indent(L[j])>k)): j+=1
    # trim trailing blank/comment lines
    while j>i+1 and not L[j-1].strip(): j-=1
    return j
_IR_CHAIN=("elif ","else:","else ")
class _IrBranch:
    def __init__(s, head, inline, a, b): s.head=head; s.inline=inline; s.a=a; s.b=b
def _ir_parse_chain(L, i, b, k):
    """if-chain starting at line i. returns (branches, end) or None"""
    out=[]; j=i
    while True:
        line=L[j]; t=line.strip()
        c=_ir_colon(line)
        if c<0: return None
        head=line[:c+1]; rest=line[c+1:].strip()
        e=_ir_end(L,j,b,k)
        if rest and not rest.startswith("#"):
            if e!=j+1: return None
            out.append(_IrBranch(head, rest, j, j+1))
        else:
            if e==j+1: return None
            out.append(_IrBranch(head+line[c+1:], None, j+1, e))
        # next branch?
        n=e
        while n<b and not L[n].strip(): n+=1
        if n<b and _ir_indent(L[n])==k and L[n].strip().startswith(_IR_CHAIN) and _ir_is_code(L[n]): j=n; continue
        return out, e
def _ir_unparen_if(e):
    e=e.strip()
    if e.startswith("(if ") and e.endswith(")"):
        d=0; q=None
        for i,c in enumerate(e):
            if q:
                if c==q and e[i-1]!="\\": q=None
            elif c in '"`': q=c
            elif c=="(": d+=1
            elif c==")":
                d-=1
                if d==0 and i!=len(e)-1: return e
        return e[1:-1]
    return e
def _ir_inline(s):
    """inline branch body -> converted, or None. returns (text, terminal)"""
    if s.startswith("return "): 
        v=s[7:].strip()
        if v.startswith("(if "): return None
        return v, True
    if s.startswith("raise ") or s=="raise": return s, True
    return None
def _ir_block(L, a, b, k, ret, top):
    """convert tail of block L[a:b] at indent k. returns new list of lines or None (not convertible / not terminal)."""
    st=_ir_stmts(L,a,b,k)
    if not st: return None
    i=st[-1]; t=L[i].strip()
    # the last statement may be an else/elif of a chain: find chain start
    if t.startswith(_IR_CHAIN):
        x=len(st)-1
        while x>=0 and L[st[x]].strip().startswith(_IR_CHAIN): x-=1
        if x<0 or not L[st[x]].strip().startswith("if "): return None
        i=st[x]; t=L[i].strip(); st=st[:x+1]
    e=_ir_end(L,i,b,k)
    pad=" "*k
    if t.startswith("raise ") or t=="raise": return L[a:b]
    if t.startswith("return "):
        val=L[i][k+7:]
        cont=L[i+1:e]
        if len(st)>=2:
            p=st[-2]
            if L[p].strip().startswith("if ") and all(not _ir_is_code(L[x]) and not L[x].strip() for x in range(_ir_end(L,p,i,k), i)) and not cont:
                pc=_ir_parse_chain(L,p,i,k)
                if pc and pc[1]<=i and not any(br.head.strip().startswith("else") for br in pc[0]):
                    new=_ir_chain(L,pc[0],k,ret)
                    if new is not None and _ir_has_value(L,pc[0]):
                        v=val.strip()
                        if not v.startswith("(if "):
                            body=_ir_render(new, pad, v)
                            return L[a:p]+body+L[e:b]
        v=val
        if not cont: v=_ir_unparen_if(val)
        if v.strip().startswith("if ") and "\n" not in v and len(pad+v.strip())>100: v=val
        return L[a:i]+[pad+v.strip()]+cont+L[e:b]
    if t.startswith("if "):
        pc=_ir_parse_chain(L,i,b,k)
        if not pc: return None
        brs,ce=pc
        new=_ir_chain(L,brs,k,ret)
        if new is None: return None
        has_else=any(h.strip().startswith("else") for h,_ in new)
        if not has_else:
            if not top or not (ret.startswith("OrNone[") or ret=="PyObject"): return None
            return L[a:i]+_ir_render(new,pad,"nil")+L[ce:b]
        return L[a:i]+_ir_render(new,pad,None)+L[ce:b]
    return None
def _ir_has_value(L, brs):
    """whether some branch of the chain returns a value (not only raises)"""
    for br in brs:
        if br.inline is not None:
            if br.inline.startswith("return "): return True
        elif any(re.match(r"\s*return ", L[x]) for x in range(br.a, br.b)): return True
    return False
def _ir_chain(L, brs, k, ret):
    """-> list of (head, body) where body is str (inline) or list of lines; None if a branch isn't terminal"""
    out=[]
    for br in brs:
        if br.inline is not None:
            c=_ir_inline(br.inline)
            if c is None: return None
            out.append((br.head, c[0]))
        else:
            kk=min(_ir_indent(L[x]) for x in range(br.a,br.b) if L[x].strip())
            nb=_ir_block(L, br.a, br.b, kk, ret, False)
            if nb is None: return None
            out.append((br.head, nb))
    return out
def _ir_render(new, pad, else_val):
    lines=[]
    all_inline=all(isinstance(b,str) for _,b in new)
    single=[(h,b) for h,b in new]
    def one(b):  # block of exactly one code line -> inline candidate
        if isinstance(b,str): return b
        code=[x for x in b if x.strip()]
        if len(code)==1 and not code[0].lstrip().startswith("#") and not code[0].strip().startswith(("if ","raise")): return code[0].strip()
        return None
    if else_val is not None and len(new)==1 and one(new[0][1]) is not None and not one(new[0][1]).startswith("raise"):
        h=new[0][0].strip(); v=one(new[0][1])
        l1=f"{pad}{h} {v}"
        if len(l1)+len(f" else: {else_val}")<=72 and "#" not in h: return [f"{l1} else: {else_val}"]
        if len(l1)<=100: return [l1, f"{pad}else: {else_val}"]
        return [pad+h, pad+"  "+v, pad+"else:", pad+"  "+else_val]
    for h,b in new:
        if isinstance(b,str): lines.append(f"{h} {b}")
        else: lines.append(h); lines+=b
    if else_val is not None:
        if all_inline: lines.append(f"{pad}else: {else_val}")
        else: lines+= [pad+"else:", pad+"  "+else_val]
    return lines
_IR_HEADER=re.compile(r"^(\s*)proc\s.*\)\s*:\s*(.+?)\s*(\{\..*\.\})?\s*=\s*$")
def implicit_returns(text):
    """Nim's implicit return: a typed proc's trailing `return x` (through
    if/else) becomes the bare expression `x`. Returns (text, count)."""
    L=text.split("\n"); n=0; i=0
    while i<len(L):
        m=_IR_HEADER.match(L[i])
        if not m or m[2]=="auto": i+=1; continue
        k=len(m[1]); j=i+1
        while j<len(L) and (not L[j].strip() or _ir_indent(L[j])>k): j+=1
        while j>i+1 and not L[j-1].strip(): j-=1
        body=L[i+1:j]
        code="\n".join(x.split("#")[0] for x in body)
        if not body or re.search(r"\bresult\b|\byield\b|\byieldFrom\b", code): i+=1; continue
        kk=min(_ir_indent(x) for x in body if x.strip())
        new=_ir_block(L, i+1, j, kk, m[2], True)
        if new is not None and new!=body:
            L[i+1:j]=new; n+=1
        i+=1
    return "\n".join(L), n


_SIZED = re.compile(r"\bu?int(?:8|16|32|64)_t\b")


def native_ints(line: str) -> str | None:
    """`line` with `int8_t`, `int64_t`, ... spelled `int8`, `int64`, ... outside
    strings and comments, or None for an import left with nothing in it."""
    m = re.match(r"(from libc/stdint import |export )(.*)$", line)
    if m:
        names = [n.strip() for n in m.group(2).split(",")]
        names = [n for n in names if not _SIZED.fullmatch(n)]
        return m.group(1) + ", ".join(names) if names else None
    out = []
    for k, part in enumerate(re.split(r'("(?:[^"\\]|\\.)*")', line)):
        if k % 2 == 0:
            code, hash_, comment = part.partition("#")
            out.append(_SIZED.sub(lambda g: g.group(0)[:-2], code) + hash_ + comment)
            if hash_:
                out += re.split(r'("(?:[^"\\]|\\.)*")', line)[k + 1:]
                break
        else:
            out.append(part)
    return "".join(out)


def tidy(text: str) -> str:
    """Layout: a `type` section with a single definition goes on one line,
    a `releaseGil:` block or a `raise` statement is followed by a blank
    line, adjacent parameters of one type are grouped (`a, b: T`), and a typed
    proc's trailing `return x` is Nim's implicit return. `int8_t` ...
    `uint64_t` are Nim's own `int8` ... `uint64`, which need no import."""
    lines = []
    for line in text.split("\n"):
        line = group_params(line)
        if _SIZED.search(line):
            line = native_ints(line)
            if line is None:
                continue
        lines.append(line)
    out = []
    i = 0
    while i < len(lines):
        if lines[i] == "type":
            j = i + 1
            while j < len(lines) and (not lines[j].strip() or lines[j].startswith(" ")):
                j += 1
            block = lines[i + 1:j]
            while block and not block[-1].strip():
                block.pop()
            defs = [b for b in block if re.match(r"  \S", b)]
            if len(defs) == 1 and block[0] == defs[0] and not defs[0].lstrip().startswith("#"):
                out.append("type " + block[0][2:])
                out += [b[2:] if b.strip() else b for b in block[1:]]
                i += 1 + len(block)
                continue
        out.append(lines[i])
        i += 1
    lines = out
    inserts = []
    for i, line in enumerate(lines):
        if line.strip() != "releaseGil:" and line.split()[:1] != ["raise"]:
            continue
        indent = len(line) - len(line.lstrip())
        last = i
        j = i + 1
        while j < len(lines) and (not lines[j].strip()
                                  or len(lines[j]) - len(lines[j].lstrip()) > indent):
            if lines[j].strip():
                last = j
            j += 1
        if last + 1 < len(lines) and lines[last + 1].strip() \
                and lines[last + 1].split()[0].rstrip(":") not in _CONTINUES:
            inserts.append(last + 1)
    for k in sorted(set(inserts), reverse=True):
        lines.insert(k, "")
    return implicit_returns("\n".join(lines))[0]


def convert_file(path: str, root: str, outdir: str | None) -> str:
    base, ext = os.path.splitext(path)
    py = base + ".py" if os.path.exists(base + ".py") else None
    pxd_path = base + ".pxd" if os.path.exists(base + ".pxd") else None
    modname = module_name(path, root)
    pxd = PxdReader(pxd_path, modname).read() if pxd_path else None
    renames = {}
    if py:
        conv = Converter(py, pxd, modname)
        text = conv.convert()
        renames = conv.all_renames
    else:
        conv = Converter(None, pxd, modname)
        # declaration-only module
        lines = [f"include {i}" for i in pxd.includes]
        seen = []
        for c in pxd.cimports:
            if c not in seen:
                seen.append(c)
        out = lines + seen + ([""] if (lines or seen) else []) + pxd.decls
        for name, typ, vis in pxd.globals:
            out.append(f"var {nim_name(name)}*: {typ}")
        for cname in pxd.order:
            conv.cclass_type(pxd.classes[cname], None, 0)
            out += conv.out
            conv.out = []
        for fname, f in pxd.funcs.items():
            ps = "; ".join(f"{nim_name(p)}: {t}" for p, t, _ in f.params)
            ret = "" if f.ret == "void" else f": {f.ret}"
            out.append(f"proc {nim_name(fname)}*({ps}){ret}")
        text = "\n".join(out).rstrip() + "\n"
    text = tidy(text)
    dest = (os.path.join(outdir, os.path.relpath(base, root)) if outdir else base) + ".nim"
    os.makedirs(os.path.dirname(dest) or ".", exist_ok=True)
    with open(dest, "w", encoding="utf-8") as fh:
        fh.write(text)
    if renames:
        import json
        with open(dest[:-4] + ".renames.json", "w") as fh:
            json.dump({new: old for old, new in renames.items()}, fh)
    return dest


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("files", nargs="+")
    ap.add_argument("-o", "--outdir")
    ap.add_argument("--root", default=".", help="package root for module names")
    args = ap.parse_args(argv)
    status = 0
    done = set()
    for dp, _, fs in os.walk(args.root):
        for fn in fs:
            if fn.endswith(".pxd"):
                path = os.path.join(dp, fn)
                try:
                    ORACLE.add(PxdReader(path, module_name(path, args.root)).read())
                except Exception:
                    pass
    for f in args.files:
        base = os.path.splitext(f)[0]
        if base in done:
            continue
        done.add(base)
        try:
            dest = convert_file(f, args.root, args.outdir)
            print(f"cy2nim: {f} -> {dest}")
        except Unsupported as e:
            print(f"cy2nim: {f}: unsupported: {e}", file=sys.stderr)
            status = 1
        except Exception as e:
            import traceback
            tb = traceback.extract_tb(e.__traceback__)[-1]
            print(f"cy2nim: {f}: crash: {type(e).__name__}: {e} (line {tb.lineno})",
                  file=sys.stderr)
            status = 1
    return status


if __name__ == "__main__":
    sys.exit(main())
