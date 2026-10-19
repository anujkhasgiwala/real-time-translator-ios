# Phase 0 raw outputs

The raw outputs behind [`docs/phase0-mac-results.md`](../phase0-mac-results.md), kept so its numbers can be re-derived. Every run used an M2 Max, the CPU backend and the pinned model files.

## `python/`: the harness in `tools/mac-eval`

Score a file with `tools/mac-eval/score.py <file> --details`; see `tools/mac-eval/README.md` for its setup.

| File | Run | Backs |
|---|---|---|
| `smoke.json` | E2B, 2 fixtures | the first smoke test |
| `cpu-text-first.json` | E2B, svc prompt, 50 fixtures, text before audio | the E2B table and its two time errors |
| `cpu-audio-first.json` | the same, audio before text | the two-line format holding in both orders |
| `e2b-numbers-1.json` to `e2b-numbers-5.json` | E2B, svc prompt, the 10 number phrases, 5 repeats | the same answer on 5 of 5 repeats |
| `e2b-numbers-directive.json` | E2B, numbers directive, 50 fixtures | all 10 number phrases right with the directive |
| `e4b-cpu-text-first.json` | E4B, svc prompt, 50 fixtures | the E4B section |
| `kokoro-roundtrip.json` | E2B transcribing Kokoro's audio, 50 fixtures | the round trip's similarity |
| `kokoro-synth.log` | Kokoro speaking all 50 fixtures | Kokoro's speed and the `fr-fr` trap |

## `swift/`: the `engine-eval` prototype

These runs used the verified prototype of `docs/superpowers/plans/2026-10-19-gemma-engine-mac.md`, which puts the Swift `TranslationPipeline` and LiteRT-LM adapter in front of Gemma. Every phrase got a fresh seed.

| File | Run | Backs |
|---|---|---|
| `e2b-cpu-numbers.json` | E2B, numbers directive, 50 fixtures | E2B on all 50 fixtures |
| `e2b-svc-x10.json` | E2B, svc prompt, the 10 number phrases, 10 runs each | the number table |
| `e2b-numbers-x10.json` | E2B, numbers directive, the same | the number table |
| `e4b-svc-x10.json` | E4B, svc prompt, the same | the number table |
| `e4b-numbers-x10.json` | E4B, numbers directive, the same | the number table |
| `e2b-kokoro-6.json` | E2B plus Kokoro, 6 fixtures | first-audio timing in the Kokoro plan |

The number table is tallied against each fixture's accepted renderings in `Fixtures/fixtures.json`:

```bash
/usr/bin/python3 -I tools/mac-eval/tally_numbers.py Fixtures/fixtures.json docs/phase0-data/swift/*-x10.json
```

Out of 100, E2B gets 92 right with the svc prompt and 97 with the directive; E4B gets 99 and 100.

The `numbersRight` fields stored in the swift files are stale. They come from the prototype's earlier, shorter list of renderings, which rejected the correct "sette e quaranta cinque" and "sette e quaranta e cinque", so they sum to 91 and 94 for the svc rows. The table comes from the tally above.
