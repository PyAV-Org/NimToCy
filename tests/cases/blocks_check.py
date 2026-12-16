import blocks

# (as native Nim gives them)
expected = {
    0: (-1, 0, 0, 2, 5, 0),
    1: (-1, 1, 101, 2, 19, 111),
    3: (-1, 3, 203, 2, 71, 222),
    4: (2, 4, 307, 1, 109, 322),
    5: (2, 5, 412, 1, 155, 432),
    6: (2, 6, 512, 1, 209, 543),
    8: (1, 8, 726, 1, 341, 765),
    10: (1, 10, 945, 1, 505, 987),
}
for n, want in expected.items():
    assert blocks.results(n) == want, (n, blocks.results(n), want)
print("blocks ok")
