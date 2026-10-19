"""Synthesizes each fixture's text with the app's Kokoro settings (sherpa-onnx 1.13.8).

usage: kokoro_synth.py KOKORO_DIR FIXTURES OUT_DIR
"""
import json, pathlib, sys, time
import sherpa_onnx

kokoro_dir, fixtures_path, out_dir = map(pathlib.Path, sys.argv[1:4])
out_dir.mkdir(parents=True, exist_ok=True)
VOICES = {"English": ("en-us", 3), "Spanish": ("es", 28), "French": ("fr", 30), "Hindi": ("hi", 31), "Italian": ("it", 35)}

config = sherpa_onnx.OfflineTtsConfig(model=sherpa_onnx.OfflineTtsModelConfig(
    kokoro=sherpa_onnx.OfflineTtsKokoroModelConfig(
        model=str(kokoro_dir / "model.onnx"), voices=str(kokoro_dir / "voices.bin"),
        tokens=str(kokoro_dir / "tokens.txt"), data_dir=str(kokoro_dir / "espeak-ng-data"),
        lang="en-us"),
    num_threads=2, debug=False, provider="cpu"))
assert config.validate()
t0 = time.perf_counter()
tts = sherpa_onnx.OfflineTts(config)
print(f"load {time.perf_counter() - t0:.2f}s sample_rate={tts.sample_rate} speakers={tts.num_speakers}")

def synth(text, lang, sid):
    g = sherpa_onnx.GenerationConfig()
    g.sid = sid
    g.speed = 1.0
    g.extra = {"lang": lang}
    t = time.perf_counter()
    audio = tts.generate(text, config=g)
    return audio, time.perf_counter() - t

for f in json.load(open(fixtures_path)):
    lang, sid = VOICES[f["language"]]
    audio, dt = synth(f["text"], lang, sid)
    if not audio.samples:
        print(f["id"], "FAILED (no audio)")
        continue
    sherpa_onnx.write_wave(str(out_dir / f"{f['id']}.wav"), audio.samples, audio.sample_rate)
    dur = len(audio.samples) / audio.sample_rate
    print(f"{f['id']} {dur:5.2f}s audio in {dt:5.2f}s (RTF {dt / dur:.2f})")

audio, _ = synth("Bonjour, je cherche la gare.", "fr-fr", 30)
print("trap fr-fr:", "no audio (as predicted)" if not audio.samples else f"{len(audio.samples)} samples")
