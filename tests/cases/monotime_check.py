import time
import monotime as m

a = m.ticksNow()
time.sleep(0.02)
b = m.ticksNow()
assert 10_000_000 < b - a < 2_000_000_000, b - a
assert m.ordered()
assert int(m.shown()) > 0
assert m.kept()
m.start()
time.sleep(0.03)
assert 20 <= m.sinceStart() < 2000, m.sinceStart()
assert m.shifted()
print("monotime ok")
