import sys
import systems as m

want = {"win32": "windows", "darwin": "macos"}.get(sys.platform, "other")
assert m.systemName() == want, m.systemName()
assert m.ticking()
assert m.posixish() == (sys.platform != "win32")
print("systems ok")
