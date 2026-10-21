# On-Device Real-Time Translator for iPhone: Design

- **Date:** 2026-10-18
- **Status:** approved in brainstorming (Parts 1–3)
- **Repo:** a personal git repo.

## 1. Goal

Build a native iPhone app that does what the web UI, svc and llama-server do today, entirely on the phone. For each phrase it:

- listens to the speaker;
- transcribes and translates the phrase with Gemma 4, using its native audio input;
- shows the transcript and the translation;
- speaks the translation with Kokoro.

There's no server and no Mac at runtime. After the one-time model download, the app works offline.

The long-term direction is a Google Translate alternative. v1 keeps the svc's five languages, prompts and rules, so the two can be compared directly.

## 2. Constraints

| | |
|---|---|
| Device | iPhone 16 Pro Max (A18 Pro, 8 GB RAM), iOS 26 |
| Signing | Free Apple ID (Personal Team). Builds expire after 7 days, and Extended Virtual Addressing isn't available. |
| Memory | About 3.3 GB per app by default. About 6 GB with `com.apple.developer.kernel.increased-memory-limit`, which is reportedly granted to Personal Team builds (verified in Phase 0). |
| Languages | English, Spanish, Hindi, French, Italian. Any ordered pair with source ≠ target. |
| Licensing | Kokoro's phonemizer (espeak-ng) is GPL. That's fine for sideloading, but it must be replaced before any App Store build. |
| Repo | `real-time-translator-ios/` is a personal git repo, with only public dependencies. |

## 3. Architecture

```
real-time-translator-ios/
  project.yml                 XcodeGen spec → Translator.xcodeproj (generated, not committed)
  App/
    TranslatorApp.swift       entry point and routing (Setup → Start → Translator)
    Screens/                  SetupView, StartView, TranslatorView, SettingsView, DiagnosticsView
    Visualizer/               SoundscapeView (SwiftUI Canvas), Palettes
    Audio/                    AudioEngine (capture and playback on one AVAudioEngine), AudioSessionController
    Setup/                    first-launch downloads, driving TranslatorEngines' ModelStore
    Session/                  TranslatorSession (@Observable glue: audio ↔ core ↔ UI)
  TranslatorCore/             Swift package with no UIKit or AVFoundation; tested on the Mac
    Sources/TranslatorCore/   Language, Text, PCM, PromptBuilder, TranslationParser,
                              TranslationValidator, ConversationContext, PhraseSegmenter,
                              SentenceSplitter, WAVEncoder, WAVDecoder, TranslationPipeline, Protocols,
                              PCMRechunker, MicGate, PhraseCapture, TranscriptBoard
    Tests/
  TranslatorEngines/          Swift package for iOS and macOS, so the Gemma adapter is tested on the Mac
    Sources/GemmaEngine/      LiteRTGemmaModel (TranslationModel), ConversationLease
    Sources/KokoroEngine/     SherpaKokoroVoice (SpeechSynthesizer)
    Sources/ModelStore/       pinned, resumable, verified model downloads
    Sources/FixtureEval/      one fixture through the pipeline, scored (engine-eval and Diagnostics)
    Sources/EngineEval/       engine-eval: the fixtures through the real pipeline and Gemma (macOS)
    Tests/
  Vendor/espeak-ng-data/      Kokoro's phonemizer data (fetched by script, git-ignored, bundled as a folder reference)
  scripts/                    swift-test.sh, test-core.sh, test-engines.sh, eval-gemma.sh, fetch-kokoro.sh
  Fixtures/                   fixtures.json and 50 test phrases (WAV) for engine-eval and Diagnostics
  tools/mac-eval/             the Python harness behind the Phase 0 Mac checks
```

sherpa-onnx and LiteRT-LM come in as Swift packages pinned to exact versions, so there are no vendored binaries. Both are dependencies of TranslatorEngines, and both ship macOS slices, so each engine is tested on the Mac before the phone.

The two engine boundaries are in `Protocols.swift`:

```swift
public protocol TranslationModel: Sendable {
    /// Streams the model's raw text for one phrase.
    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String)
        -> AsyncThrowingStream<String, Error>
}

public protocol SpeechSynthesizer: Sendable {
    /// Mono Float32 PCM; Kokoro produces 24 kHz.
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio
}
```

Everything the svc did lives in TranslatorCore and is tested with fakes: prompting, parsing, validation, context and sentence-ordered speech. The app target holds only platform code: audio, engines, downloads and UI.

## 4. Per-phrase flow

1. **Capture.** The AVAudioEngine input runs with voice processing on (echo cancellation, noise suppression and automatic gain). This is the native equivalent of the web's getUserMedia constraints. A converter turns the input into 16 kHz mono Int16 in 100 ms chunks.
2. **Segment.** `PhraseSegmenter` applies the web UI's rules exactly:
   - a chunk is speech if its RMS ≥ 0.01;
   - leading silence is ignored and trailing silence is kept;
   - 400 ms of silence ends a phrase, and 8 s caps it;
   - a finished phrase whose overall RMS < 0.01 is dropped.

   The threshold can be adjusted in Diagnostics, because voice processing changes the iPhone's mic levels.
3. **Half-duplex.** While a translation is playing, and for 250 ms after, mic chunks are discarded so the phone never translates its own voice. If a phrase is in progress when playback starts, it ends there and is sent.
4. **Stage 1: Gemma** (one phrase at a time, GPU).
   - **Prompt and run.** Build the prompts from `ConversationContext` and encode the phrase as a 16 kHz WAV.
     - **Prompt text:** the svc's, plus one directive the app adds (`preserveNumbers`, on by default): "4. NUMBERS: Keep every number, time, price, and date exactly as spoken. Never change a number while translating." On the Mac, it raised E2B's number accuracy from 92 to 97 out of 100 answers (`docs/phase0-mac-results.md`).
     - **Sampling:** thinking off, at most 256 tokens, temperature 1.0, top-k 64 and top-p 0.95. Each phrase gets a fresh seed, because LiteRT-LM's default seed is a fixed 0.
     - **Not used:** LiteRT-LM 0.18.0 has no min-p, and the repeat penalty stays off because two-line answers didn't repeat in Phase 0.
     - Stream the answer and accumulate the text.
   - **Empty output** means no speech: nothing is shown and nothing is remembered.
   - **Parse** with the svc's rule: the last labeled line is the translation and the text before it is the transcript. If parsing fails, the transcript row reads "Couldn't make that out".
   - **Show** the row (transcript plus translation) immediately.
   - **Validate** with a length ratio of 0.3–4.0 and the refusal patterns.
     - A valid result is added to context right away, before it's spoken, so the next phrase can use it.
     - An invalid result is still shown and spoken but isn't remembered.
5. **Stage 2: Kokoro** (in order, CPU).
   - Split the translation into sentences with `(?<=[.!?।])\s+`, which is the svc's rule plus the Hindi danda.
   - Synthesize one sentence at a time and queue each for playback as soon as it's ready.
   - A failed sentence is skipped and the rest keep their order.
   - Stage 1 can work on the next phrase while stage 2 is speaking.
6. **Playback** uses an AVAudioPlayerNode on the same engine, so echo cancellation hears it. It goes to the loudspeaker by default, or to headphones when they're connected.

**Context** is kept per direction (source → target): the last 10 phrases, with each side truncated to 200 characters in the prompt. It's cleared on Stop, so each Start is a new session, as with the web's per-mount session id.

**Controls** match the web:
- **Mic** stops or starts listening and discards a half-captured phrase.
- **Pause** pauses the audio engine, both listening and speaking. Translations already in progress finish and play on resume.
- **Stop** cancels everything, clears context and returns to Start.

## 5. Audio session and lifecycle

- **Audio session:** `AVAudioSession` category `.playAndRecord` with `.defaultToSpeaker` and `.allowBluetoothA2DP`. Voice processing is enabled on the engine's input node.
- **Screen:** stays awake during a session.
- **Interruptions:** a call, Siri or a route change pauses the session and shows "Paused, tap to resume".
- **Backgrounding** ends the session; v1 has no background audio.
- **Heat:** when the thermal state reaches serious or higher, a banner says "Phone is hot, translations may slow down".

## 6. Errors

| Situation | Behavior |
|---|---|
| Model returns nothing | Treated as no speech; nothing shown |
| Output can't be parsed | Row reads "Couldn't make that out" |
| Model throws, or takes over 30 s on a phrase | Banner "Translation failed". After 3 in a row, the session stops with a message. |
| One sentence fails in Kokoro | Skipped; the rest still play |
| Mic permission denied | Start screen explains how to enable it in Settings |
| Model files missing or corrupt | App goes to Setup |
| Model fails to load | Setup shows the error with Retry; Diagnostics shows details |
| Thermal state serious or higher | Banner, see above |

## 7. Models on the phone

All downloads come from Hugging Face at a pinned commit, so the files can't change under the app.

| File | Source | Size (bytes) |
|---|---|---|
| `gemma-4-E2B-it.litertlm` | `litert-community/gemma-4-E2B-it-litert-lm` (public, Apache-2.0) | 2,588,147,712 |
| `gemma-4-E4B-it.litertlm` (optional) | `litert-community/gemma-4-E4B-it-litert-lm` | 3,659,530,240 |
| Kokoro `model.onnx` (fp32), `voices.bin`, `tokens.txt` | `csukuangfj/kokoro-multi-lang-v1_0` (Apache-2.0) | 325,560,556 + 28,200,960 + 687 |

- **Bundled data:** Kokoro's phonemizer data (`espeak-ng-data/`, 18 MB, 355 files) ships inside the app as a folder reference. It's fetched by `scripts/fetch-kokoro.sh Vendor --espeak-only` from the same pinned Kokoro repo.
- **Download:** the Setup screen downloads the files on first launch into `Application Support/Models/<pack id>/`, one folder per pack (`gemma-4-E2B/`, `kokoro-multi-lang-v1_0/`), so packs can share file names and deleting a pack removes its folder. LiteRT-LM's cache belongs inside the Gemma pack's folder too (for example `Models/gemma-4-E2B/litert-cache/`), so it goes when the model does. The app keeps one `ModelStore` for that directory.
- **Storage:** that folder is excluded from backup. The files survive reinstalls from Xcode and are removed when the app is deleted.
- **Download safety:** a free-space check runs first, downloads resume after interruptions, and each file's size and SHA-256 are checked against values pinned in the app. sherpa-onnx aborts the whole process on a bad model file instead of throwing, so nothing is loaded until it has passed the check.
- **First Gemma load:** LiteRT-LM builds its GPU cache (about 2 minutes, once). The cache sits next to the model, and Setup shows "Preparing model…" meanwhile.
- **Settings:** choose E2B (the default) or E4B. E4B downloads on demand, and either model can be deleted.
- **Memory budget:** E2B (~1.5 GB) plus Kokoro (~0.5–0.8 GB) plus the app comes to about 2.5 GB, inside the 3.3 GB default. E4B (~3.4 GB) needs the increased-memory entitlement, which is included from day one.

**Voices** (same as the web):

| Language | Voice | Speaker ID |
|---|---|---|
| English | af_heart | 3 |
| Spanish | ef_dora | 28 |
| French | ff_siwis | 30 |
| Hindi | hf_alpha | 31 |
| Italian | if_sara | 35 |

## 8. Screens

1. **Setup** appears when any required file is missing. It lists the files and their sizes, shows progress and a Wi-Fi hint, then "Preparing model…".
2. **Start** has source and target pickers (the 5 languages, and the same language can't be picked for both), the mic permission state, a Start button and a gear button for Settings.
3. **Translator**, from top to bottom:
   - a header with a live dot and "English → Spanish";
   - the visualizer;
   - the transcript list: each phrase with its translation underneath, newest at the bottom, auto-scrolling;
   - a status line: Listening, Translating or Speaking;
   - controls: Mic, Pause, Theme (4 palettes) and Stop.
4. **Settings** has the model choice, storage used, model deletion and a link to Diagnostics.
5. **Diagnostics** runs the bundled test recordings through the real engines. They're the repo's `Fixtures/`, which the app bundles as a folder reference, as it does `espeak-ng-data/`: FixtureEval reads `<dir>/fixtures.json` and `<dir>/wav/<id>.wav`. It shows:
   - transcript and translation;
   - timings: Gemma first token, Gemma total, Kokoro per sentence, first audio;
   - peak and available memory;
   - a slider for the phrase-detection threshold;
   - log export.

**Visualizer:** a SwiftUI `Canvas` and `TimelineView` port of `SoundscapeCanvas`, with the metaballs, the 5 ribbons, and the constants and 4 palettes from `palettes.ts`.
- It follows the mic level while listening and Kokoro's output level while speaking, and animates on its own when idle.
- Tapping it toggles Pause.
- The web version's motion-blur trail is approximated.

## 9. Testing

**On the Mac:**
- **Tests:** `scripts/test-core.sh` and `scripts/test-engines.sh` run with just the Command Line Tools and use Swift Testing.
  - The engines tests that load Gemma run when `GEMMA_MODEL` points at a `.litertlm` file.
  - They cover translation, cancellation and reuse after a cancel.
  - The Kokoro tests run when `KOKORO_DIR` points at the Kokoro files.
  - With both set, one test runs the whole flow in one process: audio in, Gemma, Kokoro, audio out.
- **Eval:** `scripts/eval-gemma.sh` runs the 50 fixtures through the real `TranslationPipeline` and Gemma. It reports format, transcript similarity, number accuracy and latency per language. With `--kokoro`, it also speaks each translation and times the first audio.

Ported from the svc tests:
- prompt contents;
- dialect hint without a label change;
- context appearing in the prompt;
- prompt ↔ parser round-trip;
- parser cases: labeled or bare source, qualified labels, empty or unlabeled output;
- validator rules;
- remembering rules: silence and invalid results are not remembered, valid ones are;
- separate context per direction;
- audio in sentence order, with a failed sentence skipped and the others still in order.

New:
- phrase detection on synthetic audio: 400 ms end, 8 s cap, quiet-phrase drop, leading silence ignored;
- WAV header bytes;
- the next phrase translating while the previous one is being spoken;
- Stop cancelling both stages;
- 3 model errors in a row stopping the session.

**On the phone (Diagnostics):**
- Test recordings in all 5 languages, made with macOS `say` voices, as was done for the svc.
- A launch argument runs Diagnostics automatically and writes the results to the app's Documents folder. `xcrun devicectl` can then install, launch and fetch the results while the phone is connected, so the phone loop can be repeated without hands-on steps.

**Acceptance on the iPhone 16 Pro Max:**
- English ↔ each other language, in both directions, through the live mic.
- Latency on E2B, with targets confirmed in Phase 0: translated text within about 3 s and first audio within about 4 s of the speaker stopping.
- A 15-minute session with no crash, no memory growth and no lasting slowdown.

## 10. Tooling

- **Xcode** from the App Store with the iOS 26 platform. The free Apple ID is added in Xcode, and Developer Mode is turned on on the phone.
- **XcodeGen** (`brew install xcodegen`) generates the Xcode project from `project.yml`.
- **Dependencies (Swift packages, pinned to exact versions):**
  - LiteRT-LM (`LiteRTLM`);
  - sherpa-onnx **1.13.8** (product `sherpa-onnx`, static, which brings onnxruntime 1.28.2).

  sherpa-onnx 2.0 drops espeak-ng (GPL), so its Kokoro would lose Spanish, French, Hindi and Italian without a replacement phonemizer. Stay on 1.13.x until that's solved.
- **Kokoro language selection:** one engine is created with `lang: "en-us"`, and each call passes `extra["lang"]` (`en-us`, `es`, `fr`, `hi`, `it`) plus the speaker ID. Use 2 threads and the CPU provider.
- **Signing:** the team id lives in an untracked `Config/Local.xcconfig`.

## 11. Build order

0. **Phase 0, test app on the phone (go/no-go).** A minimal app made of ModelStore, both engines and Diagnostics. It checks that:
   - Gemma E2B through LiteRT-LM returns the two-line format for at least 9 of 10 test recordings per language, using the svc prompts;
   - Kokoro speaks all five voices intelligibly.

   It also measures Gemma latency, Kokoro speed and peak memory with both loaded. Finally, it checks the increased-memory entitlement on a Personal Team build and tries loading E4B.

   The outcome:
   - **Go** if the format holds and memory fits.
   - **Rethink** before building more if the time to translated text is far off (over about 6 s).
   - **Fallback:** if LiteRT-LM can't take audio input on the phone, redo Phase 0 with llama.cpp (mtmd) behind the same `TranslationModel`.
1. **TranslatorCore and its tests**, on the Mac, in parallel with Phase 0. Then **TranslatorEngines**: the Gemma adapter and engine-eval, so model quality is settled on the Mac before the phone.
2. **Engine adapters**, hardened from the Phase 0 code.
3. **Audio:** capture, phrase detection, half-duplex, playback and interruptions.
4. **UI:** Setup, Start, Translator and Settings.
5. **Hardening and acceptance** on the phone.

## 12. Out of scope for v1

- Apple voices, or languages beyond the five.
- Two-way conversation with automatic language detection.
- An App Store build, which needs a paid account and replacing espeak-ng.
- Background use and interrupting playback mid-sentence.
- Saved transcripts.
- llama.cpp or MLX, unless Phase 0 forces a switch.

## 13. Risks Phase 0 must retire

- **LiteRT-LM Swift is an early preview.** Checked on the Mac with 0.18.0:
  - **What works:** audio input as encoded WAV bytes (`.audioData`), streaming, and thinking off unless enabled. There is no min-p.
  - **Two traps, now handled:** a conversation freed on LiteRT-LM's callback thread stalls the engine for 10 minutes, and cancelling the reading task doesn't stop generation. `ConversationLease` deals with both, and real-model tests cover them.
  - **Still for the phone:** the GPU backend, memory, and float16 digit corruption on Metal (worked around with float32 activations if it shows up).
- **Memory on a free Apple ID:** the increased-memory entitlement on a Personal Team build, and mapping a 2.6 GB file into memory without Extended Virtual Addressing.
- **Kokoro pronunciation:** sherpa-onnx 1.13.8 phonemizes Spanish, French, Hindi and Italian with espeak-ng, but maps the phonemes to Kokoro tokens more simply than Kokoro's reference pipeline. Check by ear that every voice sounds right. A Mac check with the same engine through Python comes first.
  - **Clock times, found by review and fixed:** sherpa-onnx turns ":" into "," before it phonemizes, so "7:45" was read as a decimal in Spanish ("siete coma cuarenta y cinco"), Italian ("sette virgola quarantacinque") and French ("sept virgule quarante-cinq"). English and Hindi read it well. Two other ways of writing a time were wrong too: a French "7h45" or "7 h 45" had its "h" read as the letter ("sept ash quarante-cinq"), and an Italian "7.45", which is how Italian writes a time, was "sette punto quarantacinque".
  - **The fix:** `SherpaKokoroVoice` rewrites the text it speaks and leaves the transcript as it is. A ":" between digits becomes a space in every language, a French "h" after an hour becomes "heures" ("heure" for 0 and 1), and an Italian hour of 0 to 23 and minutes of 00 to 59 joined by "." are read as two numbers, like "7:45". The phonemes were checked through the real voice on the Mac. Fixture en-08 still accepts "7.45" as a rendering.
  - **Still for the ear:** minutes "00" are read as "zero zero" ("siete cero cero"), French says "un heure" for 1, a Spanish "19:30 h" ends with the letter ("hache"), a French decimal duration such as "3,5 h" says the letter, and an Italian price written with a point and two digits ("3.50") now reads as two numbers, where Italian writes a comma.
- **Playback volume:** voice-processing audio lowers playback volume, which may need ducking settings or a different audio mode.
