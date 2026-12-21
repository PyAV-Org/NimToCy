import platform
import struct
import sys

import cpus as m

machine = platform.machine().lower()
bits = struct.calcsize("P") * 8
if machine in ("x86_64", "amd64"):
    want = "amd64" if bits == 64 else "i386"
elif machine in ("arm64", "aarch64"):
    want = "arm64" if bits == 64 else "arm"
elif machine in ("i386", "i686", "x86"):
    want = "i386"
elif machine.startswith("armv"):   # (armv7l, armv8l: Nim's arm)
    want = "arm"
elif machine == "riscv64":
    want = "riscv64"
else:
    want = None   # (amd64's C, the others')

if want is not None:
    assert m.arch() == want, (m.arch(), machine)
    assert m.cpuName() == want, (m.cpuName(), machine)
assert m.wordBits() == bits, (m.wordBits(), bits)
assert m.pointerBytes() == bits // 8
assert m.maxInt() == sys.maxsize
assert m.osName() == {"win32": "windows", "darwin": "macosx"}.get(sys.platform, "linux"), m.osName()
print("cpus: all checks passed", m.arch(), m.wordBits())
