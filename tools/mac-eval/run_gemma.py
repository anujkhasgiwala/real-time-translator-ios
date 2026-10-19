"""Runs fixtures through Gemma 4 (LiteRT-LM) with the svc prompts; writes raw outputs and timings.

usage: run_gemma.py MODEL FIXTURES PROMPTS WAV_DIR OUT_JSON [--backend cpu|gpu]
       [--order text-first|audio-first] [--only id,id] [--activation f16|f32]
"""
import argparse, json, pathlib, time
import litert_lm

p = argparse.ArgumentParser()
for name in ["model", "fixtures", "prompts", "wav_dir", "out"]:
    p.add_argument(name)
p.add_argument("--backend", default="cpu")
p.add_argument("--order", default="text-first")
p.add_argument("--only", default="")
p.add_argument("--activation", default="")
a = p.parse_args()

fixtures = json.load(open(a.fixtures))
if a.only:
    wanted = set(a.only.split(","))
    fixtures = [f for f in fixtures if f["id"] in wanted]
prompts = json.load(open(a.prompts))
cache = pathlib.Path(a.out).parent / f"litert-cache-{a.backend}"
cache.mkdir(parents=True, exist_ok=True)

engine_kwargs = dict(
    backend=litert_lm.Backend.GPU() if a.backend == "gpu" else litert_lm.Backend.CPU(),
    audio_backend=litert_lm.Backend.CPU(),
    max_num_tokens=4096,
    cache_dir=str(cache),
)
if a.activation:
    engine_kwargs["activation_data_type"] = (
        litert_lm.ActivationDataType.FLOAT32 if a.activation == "f32" else litert_lm.ActivationDataType.FLOAT16)

results = {"backend": a.backend, "order": a.order, "activation": a.activation or "default", "runs": []}
start = time.perf_counter()
with litert_lm.Engine(a.model, **engine_kwargs) as engine:
    results["engine_init_s"] = time.perf_counter() - start
    for f in fixtures:
        pr = prompts[f"{f['language']}->{f['target']}"]
        wav = str((pathlib.Path(a.wav_dir) / f"{f['id']}.wav").resolve())
        text_part = {"type": "text", "text": pr["user"]}
        audio_part = {"type": "audio", "path": wav}
        content = [text_part, audio_part] if a.order == "text-first" else [audio_part, text_part]
        conv = engine.create_conversation(
            system_message=pr["system"],
            sampler_config=litert_lm.SamplerConfig(top_k=64, top_p=0.95, temperature=1.0),
            thinking_config=litert_lm.ThinkingConfig(enable_thinking=False),
            max_output_tokens=256,
        )
        t0 = time.perf_counter()
        first = None
        raw = ""
        try:
            for chunk in conv.send_message_async({"role": "user", "content": content}):
                items = chunk.get("content", []) if hasattr(chunk, "get") else getattr(chunk, "content", [])
                for item in items:
                    text = item.get("text") if hasattr(item, "get") else getattr(item, "text", None)
                    if text:
                        if first is None:
                            first = time.perf_counter() - t0
                        raw += text
            error = None
        except Exception as e:  # keep going; record the failure
            error = repr(e)
        finally:
            conv.close()
        total = time.perf_counter() - t0
        results["runs"].append({**f, "raw": raw, "first_token_s": first, "total_s": total, "error": error})
        print(f"{f['id']} {total:5.2f}s first={first if first is None else round(first, 2)} {raw!r} {error or ''}", flush=True)
json.dump(results, open(a.out, "w"), ensure_ascii=False, indent=1)
print("engine init %.1fs" % results["engine_init_s"])
