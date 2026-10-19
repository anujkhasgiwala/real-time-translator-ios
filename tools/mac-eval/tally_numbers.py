"""Tallies number accuracy in engine-eval JSON, the way FixtureEval's numbersRight does.

Usage: tally_numbers.py <fixtures.json> <engine-eval.json>...

A translation counts as right when it contains one of the fixture's accepted
renderings ("numbers") as whole words, after lowercasing and turning punctuation
and symbols, except ":", into spaces.
"""
import json
import sys
import unicodedata


def normalized(text):
    chars = (" " if unicodedata.category(c)[0] in "PS" and c != ":" else c for c in text.lower())
    return " ".join("".join(chars).split())


def numbers_right(translation, accepted):
    haystack = f" {normalized(translation)} "
    return any(f" {normalized(a)} " in haystack for a in accepted)


fixtures = {f["id"]: f for f in json.load(open(sys.argv[1]))}
for path in sys.argv[2:]:
    data = json.load(open(path))
    rows = [r for r in data["results"] if fixtures[r["id"]].get("numbers")]
    right = sum(numbers_right(r.get("translation") or "", fixtures[r["id"]]["numbers"]) for r in rows)
    print(f"{path}: {data['model']} prompt={data['prompt']} numbers right {right}/{len(rows)}")
