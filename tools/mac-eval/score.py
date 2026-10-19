"""Scores Gemma fixture runs with the svc's own parser and validator.

usage: score.py RESULTS.json [--details]
"""
import difflib, json, re, statistics, sys, unicodedata
from translator_svc.errors import LLMOutputParseError
from translator_svc.prompts import TranslationParser, TranslationValidator

def norm(s):
    s = unicodedata.normalize("NFC", s).lower()
    s = re.sub(r"[^\w\s:]", " ", s)          # drop punctuation except ':' (times)
    return " ".join(s.split())

results = json.load(open(sys.argv[1]))
details = "--details" in sys.argv
parser, validator = TranslationParser(), TranslationValidator()
by_lang = {}
for r in results["runs"]:
    row = by_lang.setdefault(r["language"], {"n": 0, "parsed": 0, "valid": 0, "sim": [], "total": [], "first": [], "digits": []})
    row["n"] += 1
    row["total"].append(r["total_s"])
    if r["first_token_s"] is not None:
        row["first"].append(r["first_token_s"])
    status, source, target = "ERROR " + (r["error"] or ""), "", ""
    if not r["error"]:
        if not r["raw"].strip():
            status = "NO-SPEECH"
        else:
            try:
                source, target = parser.parse(r["raw"])
                row["parsed"] += 1
                valid = validator.is_valid(source, target)
                row["valid"] += valid
                sim = difflib.SequenceMatcher(None, norm(source), norm(r["text"])).ratio()
                row["sim"].append(sim)
                status = f"ok sim={sim:.2f}" + ("" if valid else " INVALID")
                # Heard right: every number in the fixture text is in the transcript.
                if any(ch.isdigit() for ch in r["text"]):
                    want = re.findall(r"\d+", r["text"])
                    row["digits"].append(all(d in source for d in want))
            except LLMOutputParseError:
                status = "PARSE-FAIL"
    if details:
        print(f"{r['id']} [{status}] {r['total_s']:.2f}s\n    heard: {source!r}\n    said : {r['text']!r}\n    -> {r['target']}: {target!r}")
print(f"backend={results['backend']} order={results['order']} activation={results['activation']} init={results.get('engine_init_s', 0):.1f}s")
print(f"{'lang':8} {'parsed':>7} {'valid':>6} {'sim':>5} {'digits':>7} {'first_s':>8} {'total_s':>8}")
for lang, row in by_lang.items():
    sim = statistics.mean(row["sim"]) if row["sim"] else 0
    digits = f"{sum(row['digits'])}/{len(row['digits'])}" if row["digits"] else "-"
    first = statistics.median(row["first"]) if row["first"] else float("nan")
    print(f"{lang:8} {row['parsed']:>4}/{row['n']:<2} {row['valid']:>3}/{row['n']:<2} {sim:5.2f} {digits:>7} {first:8.2f} {statistics.median(row['total']):8.2f}")
