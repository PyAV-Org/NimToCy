#!/usr/bin/env python3
"""cycompare: check a NimToCy port against the Cython it replaced.

    python3 tools/cycompare.py [--renames=DIR] [--strict] ORIG_DIR GEN_DIR [module.py ...]

(`DIR/x.renames.json`, written by cy2nim, maps renamed names back.
`--strict` also reports typed locals that the original left untyped.)

Parses each original `.py` and the generated one, normalizes away the
differences that do not change what Cython compiles (docstring indentation,
`cython.declare` vs annotations, spellings of the same C type, decorator
order, imports, ...), and prints a diff of each top-level function or class
that still differs. Exit status 1 when anything differs.
"""

from __future__ import annotations

import ast
import difflib
import inspect
import json
import os
import re
import sys

# `cython.p_int` -> `cython.pointer[cython.int]` (and p_const_ / pp_)
_PTR = re.compile(r"\bcython\.(pp_|p_)(const_)?(\w+)")


_ALIAS = {"char": "cython.char", "cuint": "cython.uint", "cint": "cython.int",
          "NULL": "cython.NULL"}


def norm_type(s: str) -> str:
    def sub(m):
        inner = f"cython.{m.group(3)}"
        if m.group(3) == "void":
            inner = "cython.void"
        if m.group(2):
            inner = f"cython.const[{inner}]"
        out = f"cython.pointer[{inner}]"
        if m.group(1) == "pp_":
            out = f"cython.pointer[{out}]"
        return out
    s = _PTR.sub(sub, s)
    s = re.sub(r"(?<![\w.])(char|cuint|cint|NULL)\b",
               lambda m: _ALIAS[m.group(1)], s)
    s = re.sub(r"\bcython\.str\b", "str", s)
    try:
        tree = ast.parse(s, mode="eval")
    except SyntaxError:
        return s

    class Ptr(ast.NodeTransformer):
        def visit_Call(self, n):   # cython.pointer(T) -> cython.pointer[T]
            self.generic_visit(n)
            if ast.unparse(n.func) == "cython.pointer" and len(n.args) == 1:
                return ast.Subscript(value=n.func, slice=n.args[0], ctx=ast.Load())
            return n
    return ast.unparse(Ptr().visit(tree))


def is_declare(n) -> bool:
    return isinstance(n, ast.Call) and ast.unparse(n.func) == "cython.declare"


class Normalize(ast.NodeTransformer):
    """Rewrites a module into a canonical form; typed declarations of each
    function go to a `__decls__` comment-like assignment at its top."""

    def __init__(self, renames=None, ref=None):
        self.renames = renames or {}
        # declarations of each function: with `ref` (the original's), a
        # typed local the original leaves to Cython's inference is dropped
        self.decls: dict[str, dict] = {}
        self.ref = ref
        self.cls = ""
        self.depth = 0   # function nesting

    def visit_Module(self, m):
        # module level: `x: T = v` is `x = cython.declare(T, v)`
        m.body = [self._declare_form(st) for st in m.body]
        self.generic_visit(m)
        return m

    def _declare_form(self, st):
        if isinstance(st, ast.AnnAssign) and isinstance(st.target, ast.Name):
            args = [st.annotation] + ([st.value] if st.value is not None else [])
            return ast.Assign(targets=[st.target], lineno=st.lineno, value=ast.Call(
                func=ast.parse("cython.declare", mode="eval").body, args=args, keywords=[]))
        return st

    def visit_Assign(self, n):
        self.generic_visit(n)
        if len(n.targets) > 1:
            # `a = b = v` -> `b = v; a = b` (how the port spells it)
            out = [ast.Assign(targets=[n.targets[-1]], value=n.value, lineno=n.lineno)]
            for t, src in zip(reversed(n.targets[:-1]), reversed(n.targets[1:])):
                out.append(ast.Assign(targets=[t], value=src, lineno=n.lineno))
            return out
        return n

    def visit_AnnAssign(self, n):
        self.generic_visit(n)
        if not isinstance(n.target, ast.Name) and n.value is not None:
            return ast.Assign(targets=[n.target], value=n.value, lineno=n.lineno)
        return n

    def visit_Name(self, n):
        if n.id in self.renames:
            n.id = self.renames[n.id]
        if n.id in ("NULL", "sizeof", "Ellipsis"):
            return ast.parse({"NULL": "cython.NULL", "sizeof": "cython.sizeof",
                              "Ellipsis": "..."}[n.id], mode="eval").body
        return n

    def visit_arg(self, n):
        self.generic_visit(n)
        n.arg = self.renames.get(n.arg, n.arg)
        return n

    def visit_Attribute(self, n):
        self.generic_visit(n)
        if isinstance(n.value, ast.Name) and n.value.id == "cython" and _PTR.fullmatch(ast.unparse(n)):
            return ast.parse(norm_type(ast.unparse(n)), mode="eval").body
        return n

    def visit_Slice(self, n):
        self.generic_visit(n)
        if isinstance(n.lower, ast.Constant) and n.lower.value == 0 and \
                type(n.lower.value) is int:
            n.lower = None
        return n

    def visit_Subscript(self, n):
        self.generic_visit(n)
        def as_slice(x):
            if isinstance(x, ast.Call) and ast.unparse(x.func) == "slice" and not x.keywords:
                a = [None if isinstance(v, ast.Constant) and v.value is None else v
                     for v in x.args]
                if len(a) == 1:
                    return self.visit_Slice(ast.Slice(None, a[0], None))
                if len(a) in (2, 3):
                    return self.visit_Slice(ast.Slice(*(a + [None] * (3 - len(a)))))
            return x
        if isinstance(n.slice, ast.Tuple):
            n.slice.elts = [as_slice(e) for e in n.slice.elts]
        else:
            n.slice = as_slice(n.slice)
        return n

    def visit_Import(self, n):
        return None

    def visit_ImportFrom(self, n):
        return None

    def visit_Expr(self, n):
        self.generic_visit(n)
        # stray docstrings are kept but normalized
        if isinstance(n.value, ast.Constant) and isinstance(n.value.value, str):
            n.value.value = inspect.cleandoc(n.value.value)
        return n

    def _decls(self, body, decls):
        out = []
        for st in body:
            if isinstance(st, ast.AnnAssign) and isinstance(st.target, ast.Name):
                decls[self.renames.get(st.target.id, st.target.id)] = \
                    norm_type(ast.unparse(st.annotation))
                if st.value is not None:
                    out.append(ast.Assign(targets=[st.target], value=st.value,
                                          lineno=st.lineno))
                continue
            if isinstance(st, ast.Assign) and is_declare(st.value) and len(st.targets) == 1:
                t = st.targets[0]
                typ = norm_type(ast.unparse(st.value.args[0]))
                names = [x.id for x in t.elts] if isinstance(t, ast.Tuple) else [t.id]
                for name in names:
                    decls[self.renames.get(name, name)] = typ
                if len(st.value.args) > 1:
                    out.append(ast.Assign(targets=[t], value=st.value.args[1],
                                          lineno=st.lineno))
                continue
            for field in ("body", "orelse", "finalbody"):
                if hasattr(st, field) and isinstance(getattr(st, field), list) \
                        and not isinstance(st, (ast.FunctionDef, ast.ClassDef)):
                    setattr(st, field, self._decls(getattr(st, field), decls))
            if isinstance(st, ast.Try):
                for h in st.handlers:
                    h.body = self._decls(h.body, decls)
            out.append(st)
        return out

    def visit_FunctionDef(self, f):
        decls = {}
        for a in f.args.posonlyargs + f.args.args + f.args.kwonlyargs:
            if a.annotation is not None:
                a.annotation = ast.parse(norm_type(ast.unparse(a.annotation)), mode="eval").body
                if ast.unparse(a.annotation) == "object":
                    a.annotation = None
        if f.returns is not None:
            r = norm_type(ast.unparse(f.returns))
            f.returns = None if r == "None" else ast.parse(r, mode="eval").body
        f.decorator_list = sorted(f.decorator_list, key=ast.unparse)
        f.decorator_list = [ast.parse(norm_dec(ast.unparse(d)), mode="eval").body
                            for d in f.decorator_list]
        body = f.body
        if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
                and isinstance(body[0].value.value, str):
            body[0].value.value = inspect.cleandoc(body[0].value.value)
        f.body = self._decls(body, decls)
        key = f"{self.cls}.{f.name}"
        while key in self.decls:
            key += "'"
        self.decls[key] = dict(decls)
        if self.ref is not None and key in self.ref:
            decls = {k: v for k, v in decls.items() if k in self.ref[key]}
        self.generic_visit(f)
        f.body = [st for st in f.body if not isinstance(st, ast.Pass)] or [ast.Pass()]
        if decls:
            at = 1 if f.body and isinstance(f.body[0], ast.Expr) and \
                isinstance(f.body[0].value, ast.Constant) else 0
            f.body.insert(at, ast.Expr(ast.Constant(
                "DECLS " + ", ".join(f"{k}: {v}" for k, v in sorted(decls.items())))))
        return f

    def visit_ClassDef(self, c):
        c.decorator_list = sorted(c.decorator_list, key=ast.unparse)
        for i, st in enumerate(c.body):
            # `x = cython.declare(T[, visibility='private'])` is `x: T`
            if isinstance(st, ast.Assign) and is_declare(st.value) and \
                    len(st.value.args) == 1 and len(st.targets) == 1 and \
                    all(ast.unparse(k) == "visibility='private'" for k in st.value.keywords):
                c.body[i] = ast.AnnAssign(target=st.targets[0], annotation=st.value.args[0],
                                          value=None, simple=1)
        body = c.body
        if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
                and isinstance(body[0].value.value, str):
            body[0].value.value = inspect.cleandoc(body[0].value.value)
        saved, self.cls = self.cls, c.name
        self.generic_visit(c)
        self.cls = saved
        c.body = [st for st in c.body if not isinstance(st, ast.Pass)] or [ast.Pass()]
        return c

    def visit_Call(self, n):
        self.generic_visit(n)
        # range(0, n) == range(n)
        if ast.unparse(n.func) == "range" and len(n.args) == 2 and \
                isinstance(n.args[0], ast.Constant) and n.args[0].value == 0:
            n.args = n.args[1:]
        if ast.unparse(n.func) in ("cython.cast", "cython.declare", "cython.sizeof") and n.args:
            n.args[0] = ast.parse(norm_type(ast.unparse(n.args[0])), mode="eval").body
        return n

    def _truth(self, n):
        """`x != 0` and `x == 0` tested for truth are `x` and `not x`."""
        if isinstance(n, ast.Compare) and len(n.ops) == 1 and \
                isinstance(n.comparators[0], ast.Constant) and n.comparators[0].value == 0 \
                and type(n.comparators[0].value) is int:
            if isinstance(n.ops[0], ast.NotEq):
                return n.left
            if isinstance(n.ops[0], ast.Eq):
                return ast.UnaryOp(op=ast.Not(), operand=n.left)
        if isinstance(n, ast.BoolOp):
            n.values = [self._truth(v) for v in n.values]
        if isinstance(n, ast.UnaryOp) and isinstance(n.op, ast.Not):
            n.operand = self._truth(n.operand)
        return n

    def visit_If(self, n):
        self.generic_visit(n)
        n.test = self._truth(n.test)
        return n

    visit_While = visit_If
    visit_IfExp = visit_If
    visit_Assert = visit_If

    def visit_comprehension(self, n):
        self.generic_visit(n)
        n.ifs = [self._truth(c) for c in n.ifs]
        return n

    def visit_Compare(self, n):
        self.generic_visit(n)
        # `x == 0` is how the port spells `not x` on a C integer
        if len(n.ops) == 1 and isinstance(n.ops[0], ast.Eq) and \
                isinstance(n.comparators[0], ast.Constant) and type(n.comparators[0].value) is int \
                and n.comparators[0].value == 0:
            return ast.UnaryOp(op=ast.Not(), operand=n.left)
        # `x == cython.NULL` / `x is cython.NULL` are the same test
        n.ops = [ast.Eq() if isinstance(o, ast.Is) and _is_null(c) else
                 ast.NotEq() if isinstance(o, ast.IsNot) and _is_null(c) else o
                 for o, c in zip(n.ops, n.comparators)]
        return n


def _is_null(n) -> bool:
    return ast.unparse(n) == "cython.NULL"


def norm_dec(s: str) -> str:
    m = re.fullmatch(r"cython\.exceptval\((.+?)(, check=False)?\)", s)
    if m and not m.group(1).startswith("check="):
        return f"cython.exceptval({m.group(1)})"
    return s


def top_items(tree):
    """name -> unparsed normalized source, for each top-level statement."""
    items = {}
    loose = []
    for st in tree.body:
        if isinstance(st, (ast.FunctionDef, ast.ClassDef, ast.AsyncFunctionDef)):
            if isinstance(st, ast.ClassDef):
                # compare methods one by one, in name order
                methods = sorted((x for x in st.body if isinstance(x, ast.FunctionDef)),
                                 key=lambda x: (x.name, [ast.unparse(d) for d in x.decorator_list]))
                other = [x for x in st.body if not isinstance(x, ast.FunctionDef)]
                head = ast.ClassDef(name=st.name, bases=st.bases, keywords=st.keywords,
                                    body=other or [ast.Pass()], decorator_list=st.decorator_list,
                                    type_params=[])
                items[f"class {st.name}"] = ast.unparse(head)
                for m in methods:
                    key = f"{st.name}.{m.name}"
                    while key in items:
                        key += "'"
                    items[key] = ast.unparse(m)
            else:
                items[st.name] = ast.unparse(st)
        else:
            loose.append(ast.unparse(st))
    items["<module statements>"] = "\n".join(loose)
    return items


def compare(orig_path: str, gen_path: str, renames=None, strict=False) -> list[str]:
    no = Normalize()
    orig = no.visit(ast.parse(open(orig_path, encoding="utf-8").read()))
    gen = Normalize(renames, ref=None if strict else no.decls).visit(
        ast.parse(open(gen_path, encoding="utf-8").read()))
    a, b = top_items(orig), top_items(gen)
    out = []
    for key in sorted(set(a) | set(b)):
        if key not in b:
            out.append(f"  missing in generated: {key}")
        elif key not in a:
            out.append(f"  extra in generated: {key}")
        elif a[key] != b[key]:
            diff = difflib.unified_diff(a[key].splitlines(), b[key].splitlines(),
                                        "original", "generated", lineterm="", n=1)
            out.append(f"  differs: {key}")
            out += ["    " + line for line in list(diff)[2:]]
    return out


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) < 2:
        print(__doc__)
        return 2
    rename_dir = None
    strict = False
    while argv and argv[0].startswith("--"):
        opt = argv.pop(0)
        if opt.startswith("--renames="):
            rename_dir = opt.split("=", 1)[1]
        elif opt == "--strict":
            strict = True
    orig_dir, gen_dir, *mods = argv
    if not mods:
        mods = sorted(os.path.relpath(os.path.join(dp, f), gen_dir)
                      for dp, _, fs in os.walk(gen_dir) for f in fs if f.endswith(".py"))
    status = 0
    for m in mods:
        o, g = os.path.join(orig_dir, m), os.path.join(gen_dir, m)
        if not os.path.exists(o):
            continue
        # the converter renames Python locals called `result` (Nim's)
        rn = os.path.join(rename_dir or gen_dir, m[:-3] + ".renames.json")
        renames = json.load(open(rn)) if os.path.exists(rn) else {}
        diffs = compare(o, g, renames=renames, strict=strict)
        if diffs:
            status = 1
            print(f"{m}:")
            print("\n".join(diffs))
    return status


if __name__ == "__main__":
    sys.exit(main())
