import os
import threading
import raising as r

assert r.checked(3) == 6
try:
    r.checked(-2)
except ValueError as e:
    assert str(e) == "negative: -2"
else:
    raise AssertionError("no ValueError")
# a raise leaves no cycle (its traceback's frame) for the GC to find
import gc
gc.collect()
gc.disable()
try:
    for _ in range(100):
        try:
            r.checked(-2)
        except ValueError:
            pass
    assert gc.collect() == 0, "a raise left a cycle"
finally:
    gc.enable()
assert r.reason({"a": 1}, "a") == "found"
try:
    r.defective()
except Exception as e:
    assert type(e) is Exception and str(e) == "no such field"
else:
    raise AssertionError("no Exception")
assert r.reason({}, "b") == "missing 'b'"
log = []
assert r.steps(log, False) == "ok" and log == ["start", "done", "cleanup"]
log = []
try:
    r.steps(log, True)
except RuntimeError as e:
    assert str(e) == "stop" and log == ["start", "cleanup"]
else:
    raise AssertionError("no RuntimeError")
assert r.wrapped("a") == 1
try:
    r.wrapped("z")
except LookupError as e:
    assert type(e) is LookupError and e.args == ("z",)
    assert e.__cause__ is None and e.__suppress_context__
    assert isinstance(e.__context__, KeyError)
else:
    raise AssertionError("no LookupError")
assert r.label("x", 7) == "x=   7!"
assert r.joined(["a", "b"]) == "a-b"
assert r.pathOf(["a", "b"]) == os.path.join("a", "b")   # (a\b on Windows)
assert r.pair(1, "b") == (1, "b")
assert r.listed("q") == ["q", "q", 3]
assert r.counted("abc") == {"name": "abc", "len": 3}
assert r.sorts([1, 3, 2]) == [3, 2, 1]
assert r.has([1, 2], 2) is True and r.has([], 2) is False
lock = threading.Lock()
log = []
r.held(lock, log)
assert log == ["inside"] and not lock.locked()
assert r.heldQuiet(lock, 4) == 9 and not lock.locked()
class Loud:
    def __init__(self): self.seen = []
    def __enter__(self): self.seen.append("enter")
    def __exit__(self, *exc): self.seen.append(exc[0]); return False
loud = Loud()
try:
    r.held(loud, None)
except AttributeError:
    pass
else:
    raise AssertionError("no AttributeError")
assert loud.seen == ["enter", AttributeError]
class Quiet:
    def __enter__(self): return self
    def __exit__(self, *exc): return True
r.held(Quiet(), None)   # (the AttributeError swallowed)
log = []
assert r.early(log, 5) == 5
assert log == [0, 0, -1, 2, -2, -3, "end"], log
log = []
assert r.layered(log, {}) is None and log == ["no k", "inner", "bad"], log
log = []
assert r.layered(log, {"k": 1}) == 1 and log == ["inner"], log
lock = threading.Lock()
assert r.firstHeld(lock, [4, 5]) == 4 and not lock.locked()
assert r.firstHeld(lock, []) is None and not lock.locked()
assert r.heldValue(lock, 3) == 3 and not lock.locked()
try:
    r.heldValue(lock, None)
except ValueError:
    assert not lock.locked()
else:
    raise AssertionError("no ValueError")
cls, exc, tb = r.excInfo("back")
assert cls is RuntimeError and type(exc) is RuntimeError and tb is None
assert exc.args == ("clock: ", "back")
import decimal
def fail(e):
    def f(): raise e
    return f
assert r.whichError(lambda: 1) == "none"
assert r.whichError(fail(KeyError("k"))) == "kv 'k'"
assert r.whichError(fail(ValueError("v"))) == "kv v"
assert r.whichError(lambda: decimal.Decimal("x")) == "decimal"
assert r.whichError(fail(IndexError())) == "lookup"
assert r.whichError(fail(TypeError())) == "lookup"
assert r.whichError(fail(RuntimeError())) == "other"
print("raising: all checks passed")
