## strutils' `toUpperAscii` and `toLowerAscii`, which exist only where
## `std/strutils` is imported, as in Nim: only the ASCII letters change, as
## Nim's do of a string's UTF-8 bytes.
import std/[strutils]

proc upper(s: PyStr): PyStr {.def.} = s.toUpperAscii
proc lower(s: PyStr): PyStr {.def.} = toLowerAscii(s)
proc joinedLower(a, b: PyStr): PyStr {.def.} = (a & b).toLowerAscii()

# Of a character: a str's (each of a loop, or `s[i]`), or a C `char`
proc upperChars(s: PyStr): PyStr {.def.} =
  result = ""
  for c in s:
    result.add $c.toUpperAscii
proc lowerFirst(s: PyStr): PyStr {.def.} = $toLowerAscii(s[0])
proc upperOrd(): int {.def.} = ord(toUpperAscii('q')) + ord('Q'.toLowerAscii)
proc roundTrip(s: PyStr): PyStr {.def.} = s.toLowerAscii.toUpperAscii
