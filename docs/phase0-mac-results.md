# Phase 0 on the Mac: model and voice checks (2026-10-18)

Before Xcode was installed, these checks ran the **same model files and engine versions the app uses** on an M2 Max (CPU backend), through the official Python bindings:
- `litert-lm-api` 0.18.0 with `gemma-4-E2B-it.litertlm` / `gemma-4-E4B-it.litertlm`, verified against the pinned SHA-256s;
- `sherpa-onnx` 1.13.8 with `kokoro-multi-lang-v1_0` (fp32).

**Inputs:**
- **Fixtures:** 50 phrases, 10 per language, rendered with macOS voices (Samantha, Paulina, Lekha, Thomas, Alice) at 16 kHz mono. Two phrases per language contain a time (7:45) and a price (25).
- **Prompts:** the svc's exact prompts.
- **Settings:** thinking off, sampler top-k 64 / top-p 0.95 / temperature 1.0, 256 max output tokens.
- **Scoring:** the svc's own `TranslationParser` and `TranslationValidator`.

## Gemma 4 E2B (default model)

| Language | Parsed | Valid | Transcript similarity | First token | Total |
|---|---|---|---|---|---|
| English | 10/10 | 10/10 | 0.97 | 0.72 s | 1.28 s |
| Spanish | 10/10 | 10/10 | 0.94 | 0.70 s | 1.23 s |
| Hindi | 10/10 | 10/10 | 0.96 | 0.70 s | 1.26 s |
| French | 10/10 | 10/10 | 0.93 | 0.70 s | 1.18 s |
| Italian | 10/10 | 10/10 | 0.98 | 0.70 s | 1.21 s |

- **Two-line format holds:** 50/50, in both content orders (text then audio, which is the svc order, and audio then text).
- **Similarity is mostly formatting:** lower scores come from numbers written as words ("siete y cuarenta y cinco") or "$25", not from mishearing.
- **Times:** E2B **systematically mistranslated 2 of 10 phrases with numbers**, both times:
  - "The train leaves at 7:45" became "sette e quindici" (7:15) in Italian;
  - Hindi "सात बजकर पैंतालीस" became "seven thirty".

  The same answer came back on 5 of 5 repeats: with the default seed, sampling is deterministic. All prices were right.

## Prompt option: `preserveNumbers`

This adds one directive to the svc system prompt:

> 4. NUMBERS: Keep every number, time, price, and date exactly as spoken. Never change a number while translating.

With it, E2B translated **all 10 number phrases correctly** in this fixed-seed run, with no regressions: still 50/50 parsed and valid, at similar latency. Repeated runs with fresh seeds (below) show it helps but doesn't fully fix E2B. The app enables it by default. The svc-exact prompt stays available (and golden-tested) with the option off.

## Gemma 4 E4B (optional model)

- **Format:** 50/50 parsed and valid.
- **Numbers:** all 10 number translations correct even without the directive, in this fixed-seed run.
- **Cost:** about 2× slower on the Mac CPU (first token 1.6 s, total 2.4 s). On the phone it needs about 3.4 GB of memory, which means the increased-memory entitlement.

## Kokoro (sherpa-onnx 1.13.8, the app's settings)

- **Settings:** one engine created with `lang: "en-us"`; per-call `extra["lang"]` set to `en-us`/`es`/`fr`/`hi`/`it`, plus speaker IDs 3/28/30/31/35; 2 threads; CPU.
- **Coverage:** audio was produced for all 50 phrases in all five languages.
- **Speed:** 0.36–0.66× real time on 2 threads (Spanish fastest).
- **Language code:** `fr-fr` produces no audio, as the research predicted; use `fr`.
- **Round trip:** Kokoro's audio fed back into Gemma E2B was transcribed with 0.93–0.99 similarity in every language. The voices are intelligible, at least to a speech model. A human listening pass on the phone is still part of Phase 0.

## Still needs the phone

- Memory: E2B, then E4B, with Kokoro loaded, and whether a free Apple ID gets the increased-memory entitlement.
- GPU latency on the A18 Pro, the first-load cache build, and whether FP16 Metal activations corrupt digits (a known LiteRT-LM issue).
- Kokoro speed on the phone, and a listening check by ear.

## Through the app's own code (2026-10-19)

These runs send the same fixtures through the Swift `TranslationPipeline` and the LiteRT-LM adapter, the code the phone runs. The tool is `engine-eval`, from `docs/superpowers/plans/2026-10-19-gemma-engine-mac.md`; these numbers come from its verified prototype, which is the same code. As in the app, every phrase gets a fresh sampler seed.

- **E2B on all 50 fixtures** (CPU, numbers directive):
  - 50/50 parsed and valid.
  - Transcript similarity 0.94.
  - Median first token 0.73 s, median total 1.25 s.

  These match the Python results.
- **Numbers, over 10 runs of the 10 number phrases (100 answers per row):**

| Model | Prompt | Valid | Number right | Per phrase |
|---|---|---|---|---|
| E2B | svc | 100/100 | 92/100 | ~1.2 s |
| E2B | + numbers directive | 100/100 | 97/100 | ~1.3 s |
| E4B | svc | 100/100 | 99/100 | ~2.4 s |
| E4B | + numbers directive | 100/100 | 100/100 | ~2.4–3 s |

- **E2B's remaining misses are all one case:** English→Italian "7:45" becomes "sette e quindici" (7:15).
  - With the directive this happens 3 times in 10; without it, 5 times in 10.
  - Without the directive, E2B also turned Hindi "7:45" into "seven thirty" 3 times in 10.
- **E4B's only miss**, without the directive, was a garbled "sette e quarantaquindici".
- **Number words count as right.** Each number phrase lists the renderings accepted in `Fixtures/fixtures.json`, e.g. "twenty-five" or "quarter to eight". `tools/mac-eval/tally_numbers.py` re-tallies the table from the raw outputs.
- **Latencies are approximate**, because some runs shared the CPU with builds.

**Takeaway:**
- Keep E2B as the default, with the directive on.
- E4B is more reliable on numbers, at about twice the latency and memory. Whether that's affordable is a question for the phone: GPU latency, and the increased-memory entitlement.

**LiteRT-LM findings from the same work** (0.18.0, Swift):
- **A 10-minute stall.** If a conversation's last reference is released on LiteRT-LM's callback thread, its destructor waits for that same thread and the whole engine stalls for 10 minutes.
- **Cancel doesn't stop generation by itself.** Cancelling the task that reads the stream doesn't stop generation; only `Conversation.cancel()` does.

The adapter's `ConversationLease` handles both. With it, a cancel stops generation in about 30 ms, and 20 phrases in a row run with no stall.

The fixtures are in `Fixtures/` and the Python scripts, with instructions for re-running them, are in `tools/mac-eval/`. The raw outputs behind every number here are in [`docs/phase0-data/`](phase0-data/README.md).
