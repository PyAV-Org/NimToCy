#!/opt/homebrew/bin/python3.15
"""Prints a canonical dump of a `.py` file's `ast.parse` tree, in exactly the
format `pyparse.nim`'s `dump` prints its own tree, so `tparse.nim` can diff
the two. See `pyparse.nim`'s `showExpr`/`showStmt` for the format this
mirrors line for line.

Positions inside an f-string are omitted from both dumps (matched by the
`inFStr` flag here, same as `inFStr` there).
"""
import ast
import sys
import tokenize

BINOP = {
    ast.Add: "+", ast.Sub: "-", ast.Mult: "*", ast.Div: "/",
    ast.FloorDiv: "//", ast.Mod: "%", ast.Pow: "**", ast.LShift: "<<",
    ast.RShift: ">>", ast.BitAnd: "&", ast.BitOr: "|", ast.BitXor: "^",
    ast.MatMult: "@",
}
UNARYOP = {ast.UAdd: "+", ast.USub: "-", ast.Invert: "~", ast.Not: "not"}
BOOLOP = {ast.And: "and", ast.Or: "or"}
CMPOP = {
    ast.Lt: "<", ast.Gt: ">", ast.Eq: "==", ast.NotEq: "!=", ast.LtE: "<=",
    ast.GtE: ">=", ast.Is: "is", ast.IsNot: "is not", ast.In: "in",
    ast.NotIn: "not in",
}


def esc_dump(s) -> str:
    """Byte-exact, pure-ASCII: matches `escDump` in pyparse.nim exactly."""
    if isinstance(s, str):
        data = s.encode("utf-8")
    else:
        data = s
    out = ['"']
    for b in data:
        c = chr(b)
        if c == '"':
            out.append('\\"')
        elif c == "\\":
            out.append("\\\\")
        elif c == "\n":
            out.append("\\n")
        elif c == "\r":
            out.append("\\r")
        elif c == "\t":
            out.append("\\t")
        elif 0x20 <= b <= 0x7E:
            out.append(c)
        else:
            out.append("\\x%02x" % b)
    out.append('"')
    return "".join(out)


_float_texts = {}


def load_float_texts(path: str) -> None:
    ## maps (line, col) -> raw source text, for every NUMBER token, so a
    ## float Constant can report its literal text (underscores aside)
    ## instead of `repr(value)`, which can disagree (`1.50` vs `1.5`).
    with tokenize.open(path) as f:
        for tok in tokenize.generate_tokens(f.readline):
            if tok.type == tokenize.NUMBER:
                _float_texts[(tok.start[0], tok.start[1])] = tok.string


def floatLiteral(node) -> str:
    key = (node.lineno, node.col_offset)
    if key in _float_texts:
        return _float_texts[key].replace("_", "")
    return repr(node.value)


def pos(node, inFStr: bool) -> str:
    if inFStr:
        return ""
    return "@%d:%d " % (node.lineno, node.col_offset)


def showArg(a, inFStr: bool) -> str:
    if a is None:
        return "nil"
    name, ann, default = a
    s = "(Arg " + name
    if ann is not None:
        s += " ann=" + showExpr(ann, inFStr)
    if default is not None:
        s += " default=" + showExpr(default, inFStr)
    return s + ")"


def buildArgs(a: ast.arguments):
    ## (posonly, args, kwonly, vararg, kwarg), each a (name, annotation,
    ## default) tuple (or None for vararg/kwarg when absent).
    def mk(arg, default=None):
        return (arg.arg, arg.annotation, default)

    combined = list(a.posonlyargs) + list(a.args)
    defaults = list(a.defaults)
    pad = len(combined) - len(defaults)
    combined_d = [None] * pad + defaults
    posonly = [mk(arg, d) for arg, d in
               zip(a.posonlyargs, combined_d[:len(a.posonlyargs)])]
    args = [mk(arg, d) for arg, d in
            zip(a.args, combined_d[len(a.posonlyargs):])]
    kwonly = [mk(arg, d) for arg, d in zip(a.kwonlyargs, a.kw_defaults)]
    vararg = mk(a.vararg) if a.vararg is not None else None
    kwarg = mk(a.kwarg) if a.kwarg is not None else None
    return posonly, args, kwonly, vararg, kwarg


def showArguments(a: ast.arguments, inFStr: bool) -> str:
    if a is None:
        return "(Args)"
    posonly, args, kwonly, vararg, kwarg = buildArgs(a)
    return ("(Args posonly=(" + " ".join(showArg(x, inFStr) for x in posonly) +
            ") args=(" + " ".join(showArg(x, inFStr) for x in args) +
            ") kwonly=(" + " ".join(showArg(x, inFStr) for x in kwonly) +
            ") vararg=" + showArg(vararg, inFStr) +
            " kwarg=" + showArg(kwarg, inFStr) + ")")


def showComprehension(c: ast.comprehension, inFStr: bool) -> str:
    return ("(For " + showExpr(c.target, inFStr) + " in " +
            showExpr(c.iter, inFStr) + " ifs=(" +
            " ".join(showExpr(x, inFStr) for x in c.ifs) + "))")


def constantKind(node):
    v = node.value
    if isinstance(v, bool):
        return "Const", "True" if v else "False"
    if v is None:
        return "Const", "None"
    if v is Ellipsis:
        return "Const", "..."
    if isinstance(v, int):
        return "Int", str(v)
    if isinstance(v, float):
        return "Float", floatLiteral(node)
    if isinstance(v, complex):
        raise ValueError("imaginary literals are not supported")
    if isinstance(v, bytes):
        return "Bytes", esc_dump(v)
    if isinstance(v, str):
        return "Str", esc_dump(v)
    raise ValueError("unhandled constant: %r" % (v,))


def showExpr(e, inFStr: bool) -> str:
    if e is None:
        return "nil"
    p = pos(e, inFStr)
    if isinstance(e, ast.Name):
        return "(Name " + p + e.id + ")"
    if isinstance(e, ast.Constant):
        kind, text = constantKind(e)
        return "(" + kind + " " + p + text + ")"
    if isinstance(e, ast.JoinedStr):
        return ("(FStr " + p +
                " ".join(showExpr(v, True) for v in e.values) + ")")
    if isinstance(e, ast.FormattedValue):
        conv = "" if e.conversion == -1 else chr(e.conversion)
        return ("(Formatted " + showExpr(e.value, True) + " conv=" + conv +
                " spec=" + showExpr(e.format_spec, True) + ")")
    if isinstance(e, ast.Tuple):
        return "(Tuple " + p + " ".join(showExpr(x, inFStr) for x in e.elts) + ")"
    if isinstance(e, ast.List):
        return "(List " + p + " ".join(showExpr(x, inFStr) for x in e.elts) + ")"
    if isinstance(e, ast.Set):
        return "(Set " + p + " ".join(showExpr(x, inFStr) for x in e.elts) + ")"
    if isinstance(e, ast.Dict):
        parts = []
        for k, v in zip(e.keys, e.values):
            parts.append("(" + showExpr(k, inFStr) + " " + showExpr(v, inFStr) + ")")
        return "(Dict " + p + " ".join(parts) + ")"
    if isinstance(e, ast.Attribute):
        return "(Attr " + p + showExpr(e.value, inFStr) + " " + e.attr + ")"
    if isinstance(e, ast.Subscript):
        return ("(Subscript " + p + showExpr(e.value, inFStr) + " " +
                showExpr(e.slice, inFStr) + ")")
    if isinstance(e, ast.Slice):
        return ("(Slice " + p + showExpr(e.lower, inFStr) + " " +
                showExpr(e.upper, inFStr) + " " + showExpr(e.step, inFStr) + ")")
    if isinstance(e, ast.Call):
        kw = []
        for k in e.keywords:
            name = "" if k.arg is None else k.arg
            kw.append((name + "=" if name else "**=") + showExpr(k.value, inFStr))
        return ("(Call " + p + showExpr(e.func, inFStr) + " args=(" +
                " ".join(showExpr(x, inFStr) for x in e.args) + ") kw=(" +
                " ".join(kw) + "))")
    if isinstance(e, ast.UnaryOp):
        return "(Unary " + p + UNARYOP[type(e.op)] + " " + showExpr(e.operand, inFStr) + ")"
    if isinstance(e, ast.BinOp):
        return ("(Bin " + p + BINOP[type(e.op)] + " " + showExpr(e.left, inFStr) +
                " " + showExpr(e.right, inFStr) + ")")
    if isinstance(e, ast.BoolOp):
        return ("(BoolOp " + p + BOOLOP[type(e.op)] + " " +
                " ".join(showExpr(x, inFStr) for x in e.values) + ")")
    if isinstance(e, ast.Compare):
        parts = [showExpr(e.left, inFStr)]
        for op, cmp in zip(e.ops, e.comparators):
            parts.append(CMPOP[type(op)])
            parts.append(showExpr(cmp, inFStr))
        return "(Compare " + p + " ".join(parts) + ")"
    if isinstance(e, ast.IfExp):
        return ("(IfExp " + p + showExpr(e.test, inFStr) + " " +
                showExpr(e.body, inFStr) + " " + showExpr(e.orelse, inFStr) + ")")
    if isinstance(e, ast.Lambda):
        return ("(Lambda " + p + showArguments(e.args, inFStr) + " " +
                showExpr(e.body, inFStr) + ")")
    if isinstance(e, ast.ListComp):
        return ("(ListComp " + p + showExpr(e.elt, inFStr) + " (" +
                " ".join(showComprehension(g, inFStr) for g in e.generators) + "))")
    if isinstance(e, ast.SetComp):
        return ("(SetComp " + p + showExpr(e.elt, inFStr) + " (" +
                " ".join(showComprehension(g, inFStr) for g in e.generators) + "))")
    if isinstance(e, ast.GeneratorExp):
        return ("(GenExp " + p + showExpr(e.elt, inFStr) + " (" +
                " ".join(showComprehension(g, inFStr) for g in e.generators) + "))")
    if isinstance(e, ast.DictComp):
        return ("(DictComp " + p + showExpr(e.key, inFStr) + " " +
                showExpr(e.value, inFStr) + " (" +
                " ".join(showComprehension(g, inFStr) for g in e.generators) + "))")
    if isinstance(e, ast.Starred):
        return "(Starred " + p + showExpr(e.value, inFStr) + ")"
    if isinstance(e, ast.NamedExpr):
        return ("(NamedExpr " + p + showExpr(e.target, inFStr) + " " +
                showExpr(e.value, inFStr) + ")")
    if isinstance(e, ast.Yield):
        return "(Yield " + p + showExpr(e.value, inFStr) + ")"
    if isinstance(e, ast.YieldFrom):
        return "(YieldFrom " + p + showExpr(e.value, inFStr) + ")"
    raise ValueError("unhandled expr: %r" % (e,))


def indent(n: int) -> str:
    return "  " * n


def showBlock(label, stmts, level) -> list:
    lines = [indent(level) + label + ":"]
    for st in stmts:
        lines.extend(showStmt(st, level + 1))
    return lines


def aliasText(a: ast.alias) -> str:
    return a.name + ((" as " + a.asname) if a.asname else "")


def showStmt(s, level: int) -> list:
    p = "@%d:%d..%d " % (s.lineno, s.col_offset, s.end_lineno)
    head = indent(level)
    out = []
    if isinstance(s, ast.Expr):
        out.append(head + "(Expr " + p + showExpr(s.value, False) + ")")
    elif isinstance(s, ast.Assign):
        out.append(head + "(Assign " + p + "targets=(" +
                    " ".join(showExpr(t, False) for t in s.targets) +
                    ") value=" + showExpr(s.value, False) + ")")
    elif isinstance(s, ast.AugAssign):
        out.append(head + "(AugAssign " + p + BINOP[type(s.op)] +
                    " target=" + showExpr(s.target, False) +
                    " value=" + showExpr(s.value, False) + ")")
    elif isinstance(s, ast.AnnAssign):
        out.append(head + "(AnnAssign " + p + "target=" +
                    showExpr(s.target, False) + " ann=" +
                    showExpr(s.annotation, False) + " value=" +
                    showExpr(s.value, False) + ")")
    elif isinstance(s, ast.Return):
        out.append(head + "(Return " + p + showExpr(s.value, False) + ")")
    elif isinstance(s, ast.Delete):
        out.append(head + "(Delete " + p +
                    " ".join(showExpr(t, False) for t in s.targets) + ")")
    elif isinstance(s, ast.Pass):
        out.append(head + "(Pass " + p + ")")
    elif isinstance(s, ast.Break):
        out.append(head + "(Break " + p + ")")
    elif isinstance(s, ast.Continue):
        out.append(head + "(Continue " + p + ")")
    elif isinstance(s, ast.If):
        out.append(head + "(If " + p + "test=" + showExpr(s.test, False) + ")")
        out.extend(showBlock("body", s.body, level + 1))
        if s.orelse:
            out.extend(showBlock("orelse", s.orelse, level + 1))
    elif isinstance(s, ast.While):
        out.append(head + "(While " + p + "test=" + showExpr(s.test, False) + ")")
        out.extend(showBlock("body", s.body, level + 1))
        if s.orelse:
            out.extend(showBlock("orelse", s.orelse, level + 1))
    elif isinstance(s, ast.For):
        out.append(head + "(For " + p + "target=" + showExpr(s.target, False) +
                    " iter=" + showExpr(s.iter, False) + ")")
        out.extend(showBlock("body", s.body, level + 1))
        if s.orelse:
            out.extend(showBlock("orelse", s.orelse, level + 1))
    elif isinstance(s, ast.Try):
        out.append(head + "(Try " + p + ")")
        out.extend(showBlock("body", s.body, level + 1))
        for h in s.handlers:
            hdr = indent(level + 1) + "except @%d:" % h.lineno
            if h.type is not None:
                hdr += " typ=" + showExpr(h.type, False)
            if h.name:
                hdr += " as " + h.name
            out.append(hdr)
            for st in h.body:
                out.extend(showStmt(st, level + 2))
        if s.orelse:
            out.extend(showBlock("orelse", s.orelse, level + 1))
        if s.finalbody:
            out.extend(showBlock("finally", s.finalbody, level + 1))
    elif isinstance(s, ast.With):
        out.append(head + "(With " + p + ")")
        for it in s.items:
            hdr = indent(level + 1) + "item ctx=" + showExpr(it.context_expr, False)
            if it.optional_vars is not None:
                hdr += " as " + showExpr(it.optional_vars, False)
            out.append(hdr)
        out.extend(showBlock("body", s.body, level + 1))
    elif isinstance(s, ast.Raise):
        out.append(head + "(Raise " + p + "value=" + showExpr(s.exc, False) +
                    " cause=" + showExpr(s.cause, False) + ")")
    elif isinstance(s, ast.Assert):
        out.append(head + "(Assert " + p + "test=" + showExpr(s.test, False) +
                    " msg=" + showExpr(s.msg, False) + ")")
    elif isinstance(s, ast.Import):
        out.append(head + "(Import " + p +
                    ", ".join(aliasText(a) for a in s.names) + ")")
    elif isinstance(s, ast.ImportFrom):
        out.append(head + "(ImportFrom " + p + "module=" + (s.module or "") +
                    " level=" + str(s.level) + " " +
                    ", ".join(aliasText(a) for a in s.names) + ")")
    elif isinstance(s, ast.Global):
        out.append(head + "(Global " + p + ", ".join(s.names) + ")")
    elif isinstance(s, ast.Nonlocal):
        out.append(head + "(Nonlocal " + p + ", ".join(s.names) + ")")
    elif isinstance(s, ast.FunctionDef):
        hdr = (head + "(FuncDef " + p + s.name + " args=" +
               showArguments(s.args, False))
        if s.returns is not None:
            hdr += " returns=" + showExpr(s.returns, False)
        if s.decorator_list:
            hdr += (" decorators=(" +
                    " ".join(showExpr(d, False) for d in s.decorator_list) + ")")
        hdr += ")"
        out.append(hdr)
        for st in s.body:
            out.extend(showStmt(st, level + 1))
    elif isinstance(s, ast.ClassDef):
        kw = []
        for k in s.keywords:
            name = "" if k.arg is None else k.arg
            kw.append((name + "=" if name else "**=") + showExpr(k.value, False))
        hdr = (head + "(ClassDef " + p + s.name + " bases=(" +
               " ".join(showExpr(b, False) for b in s.bases) + ") kw=(" +
               " ".join(kw) + ")")
        if s.decorator_list:
            hdr += (" decorators=(" +
                    " ".join(showExpr(d, False) for d in s.decorator_list) + ")")
        hdr += ")"
        out.append(hdr)
        for st in s.body:
            out.extend(showStmt(st, level + 1))
    else:
        raise ValueError("unhandled stmt: %r" % (s,))
    return out


def main() -> None:
    path = sys.argv[1]
    load_float_texts(path)
    with tokenize.open(path) as f:
        src = f.read()
    tree = ast.parse(src, filename=path)
    lines = []
    for s in tree.body:
        lines.extend(showStmt(s, 0))
    sys.stdout.write("\n".join(lines))


if __name__ == "__main__":
    main()
