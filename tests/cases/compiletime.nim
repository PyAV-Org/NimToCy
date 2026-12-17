## What Nim computes when compiling, which the translator writes as its
## value: a const that calls Nim's procs (std/algorithm's `sorted`, with no
## `{.compileTime.}`), `static(e)`, and a `static:` block, run as a check.
import std/[algorithm, strutils]

const limit = 3
const primes = sorted([7, 2, 5, 3])
const down = sorted([1, 3, 2], Descending)
const words = "pear apple fig".split(' ').sorted
const letters = sorted(['c', 'a', 'b'])
const shout = "ab".toUpperAscii & "!"
const half = 7 / 2

static:
  doAssert limit > 2, "limit is too small"
  doAssert primes[0] == 2

proc primeAt(i: int): int {.def.} = primes[i]
proc lastPrime(): int {.def.} = primes[^1] + primes.high * 100 + len(primes) * 1000
proc primeSum(): int {.def.} =
  for p in primes: result += p
  for k in 0 ..< len(down): result += k * down[k] * 10
proc doubled(): int {.def.} =
  static: doAssert limit * 2 == 6
  let x = static(limit * 2)
  x
proc localSorted(): int {.def.} =
  const local = sorted([30, 10, 20])
  local[0] + local[1]
proc word(i: int): PyStr {.def.} = words[i]
proc wordsLen(): int {.def.} =
  for w in words: result += len(w)
proc letterAt(i: int): int {.def.} = int(letters[i])
proc shouted(): PyStr {.def.} = shout
proc halved(): float {.def.} = half
