# Real-time translator for iPhone

An on-device translator. Gemma 4 E2B (on LiteRT-LM) hears and translates each phrase, and Supertonic 3 (on ONNX Runtime) speaks the translation, all on the phone. The design is in `docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md`.

## Languages

English, Spanish, Hindi, French, Italian, Japanese and Malay, in either direction.

The voice is Supertonic 3, which replaced Kokoro. Sherpa-onnx's Kokoro skips every kanji and has no Malay voice. Supertonic reads characters directly, kanji included. Malay, which it lacks, is read as Indonesian, its close relative.

Gemma on the Mac heard each voice's audio back. Similarity to the original text, from 0 to 1, over 10 sentences per language (7 Japanese and 5 Malay):

| Voice | English | Spanish | French | Hindi | Italian | Japanese | Malay |
|---|---|---|---|---|---|---|---|
| Kokoro | 0.94 | 0.93 | 0.99 | 0.97 | 0.99 | 0.83 | 0.88 |
| Supertonic 3 | 0.94 | 0.94 | 0.94 | 0.97 | 0.98 | 0.99 | 1.00 |

On the Mac CPU, with 2 threads, Supertonic took 0.26 s to speak each second of audio, where Kokoro took 0.46 s.

Most of the dips are numbers that Gemma wrote as words. Supertonic misread some digits on its own: a "25" read in English in Italian, "24" for a Hindi "25", and a garbled Spanish and Hindi "7:45". So the app writes numbers out in the target language before speaking ("veinticinco", "पच्चीस"), except in Japanese and French, whose digits it reads well.

## Run on the iPhone

You need:
- Xcode with the iOS platform, selected with `sudo xcode-select -s /Applications/Xcode.app`, and XcodeGen (`brew install xcodegen`);
- your Apple ID in Xcode → Settings → Accounts (a free one works);
- Developer Mode on the iPhone: Settings → Privacy & Security → Developer Mode. The switch appears once the phone has been connected to Xcode.

Then, with the iPhone connected by cable and unlocked:

1. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your team id and a bundle id prefix of your own. The file says where to find the team id.
2. Generate, build and install:
   ```sh
   scripts/app.sh generate
   scripts/app.sh build      # the first build fetches about 900 MB of Swift packages
   scripts/app.sh install    # installs, then launches
   ```
   With more than one iPhone connected, add `--device <id>`; `scripts/app.sh devices` lists them.
3. The first launch fails until you trust the developer on the iPhone: Settings → General → VPN & Device Management → your Apple ID → Trust. Then run `scripts/app.sh install` again, or open the app.
4. With a free Apple ID, the app stops opening after 7 days. `scripts/renew.sh` renews it; see "Keeping it signed".

On its first launch the app downloads about 3 GB of models (use Wi-Fi), then prepares Gemma for the GPU, which takes about 2 minutes the first time.

The app frees the models whenever it goes to the background, so they don't slow the rest of the phone, and loads them again when it's back on screen. After the first time that takes seconds, while the Start button says "Loading model…".

Settings → "Use earlier phrases as context" is on by default: Gemma hears each phrase with the session's last 3. The svc sends 10, and fewer keep the prompt short. The svc's prompt puts them in the answer's own "English: …" form, and E2B repeated them in 22 of 29 later answers on the Mac. So the app lists them as quoted pairs marked as reference only, which E2B repeated in none of 30.

Settings → "Translation first" is on by default: Gemma writes the translation line before the transcript, so the voice can start on it sooner. On the Mac, over 50 recordings run 3 times each, every answer parsed with either order. Translation first kept 28 of 30 numbers, where transcript first kept 30, and some Hindi transcripts came back in Latin letters (similarity 0.83 against 0.93).

Settings → "Speculative decoding" is on by default: LiteRT-LM's draft model guesses a few tokens ahead for Gemma to check in one step. The draft model loads with Gemma.

## Keeping it signed

A free Apple ID's signature lasts 7 days, and rebuilding doesn't renew it: Xcode reuses its cached profile until that runs out. `scripts/renew.sh` sets that profile aside so Apple issues a new one, then builds and installs over the app, which keeps its models.

```sh
scripts/renew.sh enable    # with the iPhone connected: the job that renews it, hourly, after the Mac wakes and at login
scripts/renew.sh status    # when the signature runs out, whether the job is on, the log's end
scripts/renew.sh now       # renew right away
scripts/renew.sh disable   # remove the job
```

- **When it renews:** once fewer than 2 days are left, whenever the iPhone is on a cable or the same Wi-Fi as the Mac.
- **When it can't:**
  - in the last day, a failed renewal shows a Mac notification, at most every 6 hours;
  - the app's Start screen shows a warning;
  - Settings shows when the signature runs out.
- **Log:** `build/renew/renew.log`.
- **It builds the working tree,** so a change that doesn't build stops renewals until it's fixed.
- **Why there's a record:** `scripts/app.sh install` records each device's profile in `build/installed/`, because `devicectl` can't read it back.

## Getting to speech sooner

From the moment the speaker stops:
- **200 ms of silence:** the phrase goes to Gemma early.
- **400 ms:** the silence that ends a phrase. If the speaker goes on before then, the early phrase is withdrawn and Gemma is cancelled. Nothing of it is shown, spoken or remembered until it's committed at 400 ms.
- **Gemma** writes the translation line first.
- **The voice** starts on the translation line as soon as it ends, while Gemma writes the transcript. It speaks the first sentence on its own, unless it's a fragment under 8 characters.
- **Supertonic** uses 5 denoising steps instead of 8, on 4 threads. `-voiceSteps <n>` and `-voiceThreads <n>` at launch override them.

Two smaller changes:
- **No 100 ms wait for each mic block.** A block a few samples short of 100 ms goes to the phrase detector at once, instead of waiting for the next block to fill it out.
- **Warm-up after each load.** One bundled recording goes through Gemma and one sentence through the voice, so a session's first phrase isn't slowed by their first run.

### Performance log

The app prints `[perf]` lines:
- model loads, frees and the warm-up, with the app's memory;
- each phrase's timings, including first audio after the speaker stopped, phrases sent early and phrases withdrawn;
- the thermal state;
- main-thread stalls of 250 ms or more.

To watch them, launch it from the Mac with its console attached:

```sh
xcrun devicectl device process launch --console --terminate-existing --device <id> <prefix>.translator
```

### Diagnostics from the Mac

`scripts/app.sh install -- -runDiagnostics` launches the app so that it runs Diagnostics as soon as the models have loaded; keep the phone unlocked. The results go to the app's Documents folder, which the Files app shows under On My iPhone → Translator. To fetch them:

```sh
xcrun devicectl device copy from --device <id> \
  --domain-type appDataContainer --domain-identifier <prefix>.translator \
  --source Documents/diagnostics-latest.txt --destination diagnostics-latest.txt
```

`diagnostics-latest.json` holds the full record, in the same format as `scripts/eval-gemma.sh --out`.

## License

MIT, see `LICENSE`.
