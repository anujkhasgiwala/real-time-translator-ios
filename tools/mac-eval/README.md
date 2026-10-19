# Mac eval harness

These scripts produced the Phase 0 results in [`docs/phase0-mac-results.md`](../../docs/phase0-mac-results.md). They run the app's exact model files through the official Python bindings on a Mac, so a prompt or model change can be checked without a phone. The fixtures they read are in [`Fixtures/`](../../Fixtures).

## Setup

- **Engine venv:** Python 3.12 with `litert-lm-api==0.18.0` and `sherpa-onnx==1.13.8`. Used by `run_gemma.py` and `kokoro_synth.py`.
- **svc venv:** the `real-time-translator-svc` checkout's own `.venv`, with `PYTHONPATH` set to that checkout. `svc_prompts.py` and `score.py` import the svc's prompt builder, parser and validator, so the prompts and scores follow the svc's rules exactly.
- **Gemma:** `gemma-4-E2B-it.litertlm` (and optionally E4B) from `litert-community` on Hugging Face, at the revision and SHA-256 pinned in the design spec.
- **Kokoro:** `./fetch-kokoro.sh <dir>` downloads and verifies the pinned files.

## Run

```bash
FX=../../Fixtures

# Re-render the fixture WAVs (only when fixtures.json changes; uses macOS `say`)
/usr/bin/python3 make_fixtures.py $FX/fixtures.json $FX/wav

# Prompts: svc-exact, and with the app's preserveNumbers directive
PYTHONPATH=$SVC $SVC/.venv/bin/python svc_prompts.py $FX/fixtures.json prompts.json
PYTHONPATH=$SVC $SVC/.venv/bin/python svc_prompts.py $FX/fixtures.json prompts-numbers.json --numbers

# Gemma: transcript + translation for every fixture, then score
$ENGINE_VENV/bin/python run_gemma.py gemma-4-E2B-it.litertlm $FX/fixtures.json prompts.json $FX/wav out.json
PYTHONPATH=$SVC $SVC/.venv/bin/python score.py out.json --details

# Kokoro: speak every fixture's text with the app's voice settings
$ENGINE_VENV/bin/python kokoro_synth.py <kokoro-dir> $FX/fixtures.json kokoro-out/
```

`run_gemma.py` also takes `--backend gpu`, `--order audio-first`, `--only en-01,it-07` and `--activation f16|f32`.

For a round trip, pass `kokoro-out/` as the WAV directory to `run_gemma.py`. Gemma then transcribes Kokoro's audio, and `score.py` reports how close that transcript is to the fixture text.
