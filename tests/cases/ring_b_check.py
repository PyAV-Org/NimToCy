import ring_a
import ring_b

assert ring_b.chain(2, 5) == 2 + 5 + 1
assert ring_b.tagB() == 2
assert ring_a.lazyA == 10 and ring_b.lazyB == 20
assert ring_a.which() == "a" and ring_b.which() == "b"
assert "__getattr__" in vars(ring_a) and "__getattr__" in vars(ring_b)
for mod, name in ((ring_a, "lazyB"), (ring_b, "lazyA")):
    try:
        getattr(mod, name)
    except AttributeError as e:
        assert str(e) == f"module '{mod.__name__}' has no attribute '{name}'", e
    else:
        raise AssertionError(name)
assert isinstance(ring_a.Node.made(3), ring_a.Node) and isinstance(ring_b.Link.made(4), ring_b.Link)
assert not [k for c in (ring_a.Node, ring_b.Link) for k in vars(c) if "In" in k and k[-1].isdigit()]
print("ring_b: all checks passed")
