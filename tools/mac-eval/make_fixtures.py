"""Renders each fixture's text with its macOS voice as 16 kHz mono 16-bit WAV."""
import json, pathlib, subprocess, sys
manifest, out_dir = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
out_dir.mkdir(parents=True, exist_ok=True)
for f in json.loads(manifest.read_text()):
    target = out_dir / f"{f['id']}.wav"
    subprocess.run(["say", "-v", f["voice"], "-o", str(target), "--file-format=WAVE",
                    "--data-format=LEI16@16000", f["text"]], check=True)
    print(f["id"], target.stat().st_size)
