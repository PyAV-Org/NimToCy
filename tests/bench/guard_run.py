"""Times guard.nim as nimc and Cython built it, in one process.

    python guard_run.py LIMIT C_DIR CYTHON_DIR

Each case runs in turn on both builds, round after round, first on one
and then on the other, and the best time of each counts. A case nimc's
build is more than LIMIT times slower at is timed again, for longer; if
it still is, the run fails.
"""
import importlib.machinery, importlib.util, os, sys, time

limit = float(sys.argv[1])
dirs = {"c": sys.argv[2], "cython": sys.argv[3]}

def load(d):
    path = next(os.path.join(d, f) for f in os.listdir(d)
                if f.startswith("guard.") and f.endswith((".so", ".pyd")))
    loader = importlib.machinery.ExtensionFileLoader("guard", path)
    spec = importlib.util.spec_from_file_location("guard", path, loader=loader)
    m = importlib.util.module_from_spec(spec)
    loader.exec_module(m)
    return m

N = 20000
d = {i: i for i in range(100)}

def cases(g):
    p = g.makePoint(1.0, 2.0)
    h = g.makeHolder(p)
    V = g.VFrm

    def getter():
        for _ in range(N): p.norm2p
    def method():
        for _ in range(N): p.pyNorm2()
    def methodArg():
        for _ in range(N): p.scaled(2.0)
    def construct():
        for _ in range(N): V(64, 48, "yuv420p")
    def ratio():
        for _ in range(N): g.makeRatio(1, 25)
    q = g.makeRatio(90000, 30000)
    def seconds():
        for _ in range(N): q.seconds
    def raisedOut():
        for _ in range(N // 10):
            try:
                g.failingOut(1)
            except ValueError:
                pass
    return {
        "getter": getter, "method": method, "methodArg": methodArg,
        "construct": construct, "ratio": ratio, "seconds": seconds,
        "rawRatios": lambda: g.rawRatios(N),
        "fieldOfField": lambda: g.fieldOfField(h, 10 * N),
        "intLoop": lambda: g.intLoop(10 * N),
        "listBuild": lambda: g.listBuild(5 * N),
        "dictContains": lambda: g.dictContains(d, 5 * N),
        "cpdefCalls": lambda: g.cpdefCalls(p, 10 * N),
        "defCalls": lambda: g.defCalls(p, 10 * N),
        "propReads": lambda: g.propReads(p, 10 * N),
        "objArith": lambda: g.objArith(5 * N),
        "newPoints": lambda: g.newPoints(N),
        "constTuples": lambda: g.constTuples(5 * N),
        "excLoop": lambda: g.excLoop(N),
        "raisedOut": raisedOut,
        "strFormat": lambda: g.strFormat(N),
        "cstrOr": lambda: g.cstrOr(5 * N),
    }

builds = {k: cases(load(v)) for k, v in dirs.items()}

def best(names, rounds):
    # (the builds' order alternates from round to round: whichever runs a
    # case first can be the slower for it, as on Windows)
    t = {}
    order = list(builds)
    for r in range(rounds):
        for name in names:
            for b in (order if r % 2 == 0 else order[::-1]):
                f = builds[b][name]
                t0 = time.perf_counter(); f(); dt = time.perf_counter() - t0
                t[b, name] = min(t.get((b, name), 9e9), dt)
    return t

names = list(builds["c"])
t = best(names, 8)
slow = [n for n in names if t["c", n] > limit * t["cython", n]]
if slow:
    t.update(best(slow, 26))
failed = False
print("        %-13s %9s %9s %6s" % ("case", "c ms", "cython ms", "c/cy"))
for n in names:
    r = t["c", n] / t["cython", n]
    bad = r > limit
    failed |= bad
    print("        %-13s %9.3f %9.3f %6.2f%s" % (n, t["c", n] * 1000,
          t["cython", n] * 1000, r, "  over " + str(limit) if bad else ""))
sys.exit(1 if failed else 0)
