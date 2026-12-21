"""Times guard.nim as nimext built it.

    python guard_run.py C_DIR

Each case runs several rounds, and the best time of each is printed.
Never fails: it is a report, not a check.
"""
import importlib.machinery, importlib.util, os, sys, time

c_dir = sys.argv[1]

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

case_fns = cases(load(c_dir))

def best(names, rounds):
    t = {}
    for r in range(rounds):
        for name in names:
            f = case_fns[name]
            t0 = time.perf_counter(); f(); dt = time.perf_counter() - t0
            t[name] = min(t.get(name, 9e9), dt)
    return t

names = list(case_fns)
t = best(names, 8)
print("        %-13s %9s" % ("case", "ms"))
for n in names:
    print("        %-13s %9.3f" % (n, t[n] * 1000))
