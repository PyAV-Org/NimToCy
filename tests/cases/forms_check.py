"""Behaviour checks for tests/cases/forms.nim, run against the compiled module."""
import forms

assert forms.join("+", "a", "b") == "a+b"
assert forms.dashed("a", "b", last="z") == "a-b-z"
assert list(forms.evens(5)) == [0, 2, 4] and list(forms.evens(0)) == []
assert forms.speed("fast") == 10 and forms.speed("slow", scale=3) == 3
assert forms.swapped({"a": 1, "b": 2}) == {1: "a", 2: "b"}
assert forms.quiet(None) == "nothing" and forms.quiet(1) == "something"
assert issubclass(forms.QuietError, ValueError)
print("forms ok")
