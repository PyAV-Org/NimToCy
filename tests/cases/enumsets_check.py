import contextlib, io, sys
import enumsets as m

out = io.StringIO()
with contextlib.redirect_stdout(out):
    got = m.perms()
assert got == [True, "{Read, Write, Exec}", "{Read, Exec}", "{Exec}", "{Read, Exec}"], got
assert out.getvalue() == "{Read, Write, Exec}\n", out.getvalue()
assert m.compared() == [True, True, False, 2, 2, "{}", 5], m.compared()
assert m.raw() == 5
assert m.byIndex(2) == (True, "{Read}") and m.byIndex(0) == (True, "{}")
assert m.shifts(3, -8) == (8, 32, -4, -4)
assert m.names(0) == ("Read", "D", 0, 4), m.names(0)
assert m.names(2) == ("Exec", "L", 2, 4), m.names(2)
assert m.echoed() == "Exec/mid", m.echoed()
assert m.sizes() == (1, 4, 2), m.sizes()
assert m.dtype(1) == (True, "cB", 1, 3, "wB"), m.dtype(1)
assert m.dtype(7) == (False, "cC", 7, 3, "wB"), m.dtype(7)
assert m.looped(4) == ["Read", "Exec", 1, 2], m.looped(4)
assert m.loopedLive() == (97 + 100, 97 + 98 + 100, 1 + 2 + 5, 10), m.loopedLive()
assert m.ranged() == (2, 1, True, "{Read, Exec}"), m.ranged()
assert m.flagged() == 3 and m.flagged(4) == 5, (m.flagged(), m.flagged(4))
for bad, err in ((-1, OverflowError), (256, OverflowError), ("x", TypeError)):
    try: m.flagged(bad)
    except err: pass
    else: raise AssertionError(bad)
print("enumsets ok")
