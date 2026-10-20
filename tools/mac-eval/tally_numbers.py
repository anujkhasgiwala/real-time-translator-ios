"""Tallies number accuracy in engine-eval JSON, the way FixtureEval's numbersRight does.

Usage: tally_numbers.py <fixtures.json> <engine-eval.json>...

A translation counts as right when it contains one of the fixture's accepted
renderings ("numbers") as whole words, after the same normalizing as FixtureEval's
`normalized`:
- lowercase;
- punctuation and symbols, except ":", turned into spaces;
- a space between a digit and a letter, either way round, so "7:45am" reads
  "7:45 am". A combining mark goes with the character before it.

"25" doesn't match "250", but "25,000" does contain "25": punctuation splits a
number, which keeps "25,00 €" matching "25". A row without a translation (no
speech, a model error) counts as not right, as in engine-eval's report.

Known differences, all in text the model doesn't produce:
- a combining mark right after a space is dropped by the Swift version, which
  splits on whole characters, and kept here;
- a final capital sigma lowercases to "ς" here but to "σ" in Swift, which maps
  each character on its own;
- U+001C to U+001F separate words here, since str.split() counts them as
  whitespace, but not in Swift.
"""
import json
import sys
import unicodedata


def kind(c):
    """How normalized treats a character, by its Unicode general category."""
    category = unicodedata.category(c)
    if category == "Nd":
        return "digit"
    if category[0] == "L":
        return "letter"
    if category[0] == "M":
        return "mark"
    if category[0] in "PS" and c != ":":
        return "separator"
    return "other"


def normalized(text):
    out, previous = [], "other"
    for c in text.lower():
        k = kind(c)
        if k == "mark":
            k = previous
        elif (previous, k) in (("digit", "letter"), ("letter", "digit")):
            out.append(" ")
        out.append(" " if k == "separator" else c)
        previous = k
    return " ".join("".join(out).split())


def numbers_right(translation, accepted):
    haystack = f" {normalized(translation)} "
    return any(f" {normalized(a)} " in haystack for a in accepted)


fixtures = {f["id"]: f for f in json.load(open(sys.argv[1]))}
for path in sys.argv[2:]:
    data = json.load(open(path))
    rows = [r for r in data["results"] if fixtures[r["id"]].get("numbers")]
    right = sum(numbers_right(r.get("translation") or "", fixtures[r["id"]]["numbers"]) for r in rows)
    print(f"{path}: {data['model']} prompt={data['prompt']} numbers right {right}/{len(rows)}")
