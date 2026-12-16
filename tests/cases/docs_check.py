import inspect
import docs as m

def d(x):
    return inspect.cleandoc(x.__doc__)

assert d(m) == "Docstrings: of the module, a class, its fields, methods and properties,\nand functions.", repr(m.__doc__)
assert d(m.Doc) == "A documented class.\n\nOver two paragraphs.", repr(m.Doc.__doc__)
assert d(m.Doc.n) == "Its number.", repr(m.Doc.n.__doc__)
assert d(m.Doc.twice) == "Twice its number."
assert d(m.Doc.size) == "Its size.\n\n:type: int", repr(m.Doc.size.__doc__)
assert d(m.Doc.__format__) == "Formatted."
assert d(m.Doc.shout) == "Loudly."
assert d(m.made) == "A new one,\nof `n`."
assert d(m.Note) == "A Python class."
assert d(m.Note.read) == "Its text."
print("docs: all checks passed")
