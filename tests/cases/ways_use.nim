## A class's methods are there for a module that has an instance, whether
## it imports them or not.
from ways import Item

proc summary(item: Item): PyStr {.def.} =
  return &"{item.label} ({item.size}) {item.describe()}"
