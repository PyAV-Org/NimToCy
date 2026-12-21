import anystr as m


class S(str):
    def startswith(self, x):
        return "sub"

    def removesuffix(self, x):
        return "subsuf"


cases = [
    (m.starts("abc", "ab"), True), (m.starts("abc", ("x", "a")), True),
    (m.starts(b"abc", b"ab"), True), (m.starts(S("abc"), "a"), "sub"),
    (m.ends("frame.yuv"), True), (m.ends("x"), False),
    (m.rfound("abcb"), 3), (m.counted("abcb"), 2), (m.counted([1, "b", "b"]), 2),
    (m.noPre("abcd"), "cd"), (m.noPre("xabcd"), "xabcd"),
    (m.noSuf("table"), "tab"), (m.noSuf("tab"), "tab"), (m.noSuf(S("table")), "subsuf"),
    (m.replaced("banana"), "bxnxnx"), (m.joined("-", ["a", "b"]), "a-b"),
    (m.joined(b"-", [b"a", b"b"]), b"a-b"), (m.splitted(" a b "), ["a", "b"]),
    (m.splitBy("a,b", ","), ["a", "b"]), (m.splitBy("a b", None), ["a", "b"]),
    (m.typedSuf("table"), "tab"),
    (m.decoded(b"ab\xffc"), "ab\udcffc"), (m.made(), "h\xe9llo"), (m.sized(), "abc"),
]
for i, (got, want) in enumerate(cases):
    assert got == want and type(got) is type(want), (i, got, want)
for bad in [lambda: m.starts(None, "a"), lambda: m.rfound(5),
            lambda: m.starts("abc", 5), lambda: m.noPre(3)]:
    try:
        bad()
    except (AttributeError, TypeError):
        pass
    else:
        raise AssertionError("no error")
try:
    m.strict()
except UnicodeDecodeError:
    pass
else:
    raise AssertionError("no error")
print("anystr: all checks passed")
