## With ring_y.nim, an import cycle: the checker reads the two as one
## file, which is not in this folder, and finds what they import by paths
## relative to it all the same.
import ./ring_y, ./consts
from ../rel/extra import seven

const xval* = three + seven

template xy*(a: int): int = a + xval + yval
