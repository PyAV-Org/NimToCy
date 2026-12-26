import forwards as m

assert m.first(5) == "Counter(7)", m.first(5)
assert m.viaCdecl(3, 10) == 7 and m.viaCdecl(10, 3) == 7
assert m.viaQuiet(4) == 8 and m.viaHanded(4) == 5
# across an `include`
assert m.beforePart(3) == 27 and m.weighed(4) == 26
assert m.partShown(1) == "part 22"
# a variable named as a proc is
assert m.hiddenBy(4) == "t556truetruelitbox4", m.hiddenBy(4)
assert m.hiddenIn(4) == "p64", m.hiddenIn(4)
assert m.calledObject(lambda a, b: (a, b), 1) == (1, 1)
print("ok")
