import forwards as m

assert m.first(5) == "Counter(7)", m.first(5)
assert m.viaCdecl(3, 10) == 7 and m.viaCdecl(10, 3) == 7
assert m.viaQuiet(4) == 8 and m.viaHanded(4) == 5
print("ok")
