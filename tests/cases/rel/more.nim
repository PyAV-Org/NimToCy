## Its imports are relative to this folder, not to the run's modules'.
import ./consts
from ../rel/extra import seven
export consts

const five* = three + 2

template times5*(x: int): int = x * five
template times7*(x: int): int = x * seven
