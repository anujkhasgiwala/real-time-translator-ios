"""Writes the svc's exact (system, user) prompts for every fixture direction (no context).

usage: svc_prompts.py FIXTURES OUT_JSON [--numbers]
  --numbers  adds the app's preserveNumbers directive as rule 4
"""
import json, sys
from translator_svc.prompts import PromptBuilder

NUMBERS = ("4. NUMBERS: Keep every number, time, price, and date exactly as spoken. "
           "Never change a number while translating.")

fixtures = json.load(open(sys.argv[1]))
numbers = "--numbers" in sys.argv[3:]
builder = PromptBuilder(prompt_truncate_chars=200)
out = {}
for f in fixtures:
    key = f"{f['language']}->{f['target']}"
    if key not in out:
        system, user = builder.build([], f["language"], f["target"])
        if numbers:
            lines = system.split("\n")
            rule3 = next(i for i, line in enumerate(lines) if line.startswith("3. NO METADATA"))
            lines.insert(rule3 + 1, NUMBERS)
            system = "\n".join(lines)
        out[key] = {"system": system, "user": user}
json.dump(out, open(sys.argv[2], "w"), ensure_ascii=False, indent=1)
print(sorted(out))
