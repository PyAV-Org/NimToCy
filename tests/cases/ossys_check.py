# tests/cases/ossys.nim's procs, in a folder of their own: what Python's
# `os` sees of what they do, and what they give of what it does.
import os, sys, tempfile, stat, shutil
import ossys as m

win = sys.platform == "win32"
real = os.path.realpath
base = real(tempfile.mkdtemp(prefix="nimext_os_"))
old = os.getcwd()
try:
    # the current directory
    m.chdir(base)
    assert real(os.getcwd()) == base
    assert real(m.cwd()) == base, m.cwd()

    # what exists
    with open("a.txt", "w") as f: f.write("hello")
    os.mkdir("d")
    assert m.exists("a.txt") == (True, False, False)
    assert m.exists("d") == (False, True, False)
    assert m.exists("nope") == (False, False, False)
    assert m.exists(os.path.join(base, "a.txt")) == (True, False, False)
    assert m.size("a.txt") == 5

    # the environment
    assert m.env("NIMEXT_NOPE") == ("", "none", False)
    m.setEnv("NIMEXT_VAR", "v\u00e9")
    assert m.env("NIMEXT_VAR") == ("v\u00e9", "v\u00e9", True)
    assert "NIMEXT_VAR" in m.envNames()
    m.unsetEnv("NIMEXT_VAR")
    assert m.env("NIMEXT_VAR") == ("", "none", False)
    assert "NIMEXT_VAR" not in m.envNames()
    assert "PATH" in [k.upper() for k in m.envNames()]

    # the directories of the user
    home, tmp, conf = m.dirs()
    assert home == os.path.expanduser("~") + os.sep, home
    assert tmp.endswith(os.sep) and os.path.isdir(tmp), tmp
    assert conf.endswith(os.sep), conf

    # paths of the current directory
    a, b, t = m.absolute("x" + os.sep + "y")
    assert real(os.path.dirname(os.path.dirname(a))) == base, a
    assert b == os.sep + os.path.join("base", "x", "y"), b
    assert m.absolute("~" + os.sep + "q")[2] == os.path.join(os.path.expanduser("~"), "q")
    assert m.relative(os.path.join(base, "d", "e"), base) == (os.path.join("d", "e"), True)
    assert m.relative(os.path.join(base, "d"), os.path.join(base, "z")) == (os.path.join("..", "d"), False)
    assert m.relative("d" + os.sep + "e", "d") == ("e", True)
    assert real(m.expanded("a.txt")) == os.path.join(base, "a.txt")

    # directories made and removed
    m.mkdir(os.path.join("p", "q", "r"))
    assert os.path.isdir(os.path.join("p", "q", "r"))
    m.mkdir("p")   # (one that is there: nothing)
    assert m.mkdirOnce("p") is True and m.mkdirOnce("once") is False
    assert os.path.isdir("once")
    m.rmdir("once")
    assert not os.path.exists("once")
    m.rmdir("once")   # (one that is not there: nothing)

    # files copied, moved and removed
    m.cp("a.txt", "b.txt")
    assert open("b.txt").read() == "hello"
    m.cpPerm("a.txt", "c.txt")
    assert open("c.txt").read() == "hello"
    m.cpTo("a.txt", "d")
    assert open(os.path.join("d", "a.txt")).read() == "hello"
    m.mv("b.txt", "moved.txt")
    assert not os.path.exists("b.txt") and open("moved.txt").read() == "hello"
    m.rm("moved.txt")
    assert not os.path.exists("moved.txt")
    m.rm("moved.txt")   # (one that is not there: nothing, as Nim's)
    assert m.tryRm("c.txt") is True and not os.path.exists("c.txt")
    assert m.tryRm("c.txt") is True
    assert m.tryRm("d") is False
    assert m.same("a.txt", os.path.join(base, "a.txt")) is True
    assert m.same("a.txt", os.path.join("d", "a.txt")) is False
    m.hardlink("a.txt", "hard.txt")
    assert os.stat("a.txt").st_nlink == 2 and m.same("a.txt", "hard.txt")
    assert m.info("a.txt")[:3] == (0, 5, 2), m.info("a.txt")
    assert m.info("d")[0] == 2
    m.rm("hard.txt")

    # a tree
    with open(os.path.join("p", "q", "f.nim"), "w") as f: f.write("x")
    with open(os.path.join("p", "g.nim"), "w") as f: f.write("yy")
    with open(os.path.join("p", "h.txt"), "w") as f: f.write("zzz")
    assert sorted(m.listing("p")) == sorted([(0, os.path.join("p", "g.nim")),
        (0, os.path.join("p", "h.txt")), (2, os.path.join("p", "q"))]), m.listing("p")
    assert sorted(m.listingRel("p")) == [(0, "g.nim"), (0, "h.txt"), (2, "q")]
    assert m.listing("nope") == []
    assert sorted(m.glob(os.path.join("p", "*.nim"))) == [os.path.join("p", "g.nim")]
    assert m.globDirs(os.path.join("p", "*")) == [os.path.join("p", "q")]
    assert sorted(m.globAll(os.path.join("p", "*"))) == sorted(
        os.path.join("p", x) for x in ("g.nim", "h.txt", "q"))
    assert sorted(m.tree("p")) == sorted([os.path.join("p", "g.nim"),
        os.path.join("p", "h.txt"), os.path.join("p", "q", "f.nim")]), m.tree("p")
    assert sorted(m.treeDirs("p")) == ["q", os.path.join("q", "r")]
    assert m.firstOf("p") in [os.path.join("p", x) for x in ("g.nim", "h.txt", "q")]
    assert m.firstOf("nope") == ""
    m.cpDir("p", "p2")
    assert sorted(m.tree("p2")) == sorted(x.replace("p" + os.sep, "p2" + os.sep, 1) for x in m.tree("p"))
    assert os.path.isdir(os.path.join("p2", "q", "r"))
    m.mvDir("p2", "p3")
    assert not os.path.exists("p2") and os.path.isfile(os.path.join("p3", "q", "f.nim"))
    m.rmdir("p3")
    assert not os.path.exists("p3")

    # permissions
    m.readOnly("a.txt")
    assert not os.access("a.txt", os.W_OK) or os.geteuid() == 0
    assert m.perms("a.txt") & 2 == 0   # (no fpUserWrite)
    m.writable("a.txt")
    assert m.perms("a.txt") & 6 == 6
    assert os.access("a.txt", os.W_OK)

    # symbolic links
    try:
        os.symlink("a.txt", "probe.lnk")
        os.remove("probe.lnk")
        links = True
    except OSError:
        links = False
    if links:
        m.link(os.path.join(base, "a.txt"), "l.txt")
        assert os.path.islink("l.txt") and open("l.txt").read() == "hello"
        assert m.exists("l.txt") == (True, False, True)
        assert real(m.readlink("l.txt")) == os.path.join(base, "a.txt")
        assert m.info("l.txt")[0] == 0   # (followed)
        m.rm("l.txt")
        assert os.path.exists("a.txt")

    # others
    assert m.pid() == os.getpid()
    m.nap(1)
    assert m.hidden(".x") is (not win)
    assert m.hidden("x") is False
    assert m.newer("a.txt", "a.txt") is False
    if win:
        assert m.quoted("a b") == '"a b"'
        assert m.shell("exit 3") == 3
        assert m.exe("cmd").lower().endswith("cmd.exe")
    else:
        assert m.quoted("a b") == "'a b'"
        assert m.quoted("ab") == "ab"
        assert m.shell("exit 3") == 3
        assert m.exe("sh") == shutil.which("sh"), m.exe("sh")
    assert m.exe("nimext-no-such-program") == ""

    # errors: Python's OSError, of the system's code, and its subclass
    try: m.size("nope")
    except FileNotFoundError as e:
        if win: assert e.winerror == 2 and e.errno == 2, (e.winerror, e.errno)
        else: assert e.errno == 2
        assert "Additional info: nope" in e.strerror, e.strerror
    else: assert False
    assert m.caught("nope") == 1 and m.caught("a.txt") == 0
    try: m.chdir(os.path.join(base, "nope"))
    except FileNotFoundError: pass
    else: assert False
    try: m.fails(13 if not win else 5, "")
    except PermissionError as e: assert "Additional info" not in e.strerror
    else: assert False
    try: m.fails(0, "why")
    except OSError as e: assert e.strerror == "Additional info: why", e.strerror
    else: assert False
    try: m.fails(0, "")
    except OSError as e: assert e.strerror == "unknown OS error", e.strerror
    else: assert False
    try: m.cp("nope", "x")
    except OSError: pass
    else: assert False
    try: m.rmdir(os.path.join("d", "a.txt"))
    except OSError: pass
    else: assert False
finally:
    os.chdir(old)
    shutil.rmtree(base, ignore_errors=True)
print("ok")

# the program's file, its command line, names, times
import ossys as m
import os, sys, tempfile
win = sys.platform == "win32"
assert os.path.samefile(os.path.dirname(m.appFile()), m.appDir())
assert os.path.isfile(m.appFile())
if win:
    # (the process's own command line, as Nim parses it)
    assert m.paramTotal() >= 0 and m.paramList() == [m.paramAt(i + 1) for i in range(m.paramTotal())]
    assert m.paramAt(0)
else:
    # (Nim's of a dynamic library on Posix: none)
    for f in (m.paramTotal, lambda: m.paramAt(0), m.paramList):
        try: f()
        except OSError as e: assert "not implemented" in str(e)
        else: assert False
assert m.parsedCmd("a b") == ["a", "b"]
assert [m.validName(x) for x in ["a.txt", "CON", "com1.txt", "x ", "", "a*b", "ok name", "x" * 300]] == \
    [True, False, False, False, False, False, True, False]
assert m.quotedArg("plain")[:2] == ["plain", "plain"]
assert m.quotedArg("a b'c")[:2] == ["'a b'\"'\"'c'", "\"a b'c\""]
assert m.quotedArg("a b")[2] == ('"a b" x' if win else "'a b' x")

with tempfile.TemporaryDirectory() as d:
    p = os.path.join(d, "f.txt")
    q = os.path.join(d, "g.txt")
    with open(p, "w") as f: f.write("hello")
    with open(q, "w") as f: f.write("hello")
    st = os.stat(p)
    got = m.stamps(p)
    assert abs(got[0] - st.st_mtime) < 0.01 and abs(got[1] - st.st_atime) < 0.01, (got, st)
    m.stamp(p, 1_000_000_000.5)
    assert abs(os.stat(p).st_mtime - 1_000_000_000.5) < 0.01
    assert abs(m.stamps(p)[0] - 1_000_000_000.5) < 0.01
    assert m.sameContent(p, q)
    with open(q, "w") as f: f.write("hellp")
    assert not m.sameContent(p, q)
    if not win:
        assert m.execBit(p, True) and os.access(p, os.X_OK)
        assert not m.execBit(p, False)
    i = m.fileInfo(p)
    assert i[0] == "pcFile" and i[1] == "5" and i[2] == "true" and i[3] == "true", i
    assert i[4] == "1000000000" and i[5] == "true", i
    assert m.fileInfo(d)[0] == "pcDir"
    os.mkdir(os.path.join(d, "t")); os.mkdir(os.path.join(d, "t", "s"))
    with open(os.path.join(d, "t", "s", "x"), "w") as f: f.write("1")
    m.copiedTree(os.path.join(d, "t"), os.path.join(d, "u"))
    assert open(os.path.join(d, "u", "s", "x")).read() == "1"
    try: m.stamps(os.path.join(d, "nope"))
    except FileNotFoundError: pass
    else: assert False

assert isinstance(m.admin(), bool)
dirs = m.appDirs()
assert all(os.path.isabs(x) for x in dirs) and dirs[2].startswith(dirs[0]) and "app" in dirs[2], dirs
assert m.lastError()
