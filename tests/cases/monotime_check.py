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
assert m.durText(3, 250) == "3 seconds and 250 milliseconds", m.durText(3, 250)
assert m.durText(3723, 1) == "1 hour, 2 minutes, 3 seconds, and 1 millisecond"
assert m.durText(0, 0) == "0 nanoseconds"
assert m.durText(0, -1500) == "-1 second and -500 milliseconds"
assert abs(m.unixNow() - time.time()) < 5, (m.unixNow(), time.time())
print("monotime ok")
