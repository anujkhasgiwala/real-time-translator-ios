# Real-time translator for iPhone

An on-device translator. Gemma 4 E2B (on LiteRT-LM) hears and translates each phrase, and Kokoro (on sherpa-onnx) speaks the translation, or the iPhone's own voices for Japanese and Malay, all on the phone. The design is in `docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md`.

## Languages

English, Spanish, Hindi, French, Italian, Japanese and Malay, in either direction.

Kokoro speaks the first five. Japanese and Malay use the iPhone's own voices (AVSpeechSynthesizer, also on the device), for two reasons:
- **Japanese:** sherpa-onnx's Kokoro skips every kanji. Even with the kanji turned into kana first, Gemma on the Mac heard back only 3 of 7 test sentences correctly, and misheard the numbers.
- **Malay:** Kokoro has no Malay voice. Through espeak-ng's Malay, about half the test sentences came through.

The iPhone's Kyoko and Amira came through in 12 of 12. The app picks the best voice installed for each language, so an Enhanced or Premium voice downloaded in the iPhone's Settings, under Accessibility, replaces the compact one.

## Run on the iPhone

You need:
- Xcode with the iOS platform, selected with `sudo xcode-select -s /Applications/Xcode.app`, and XcodeGen (`brew install xcodegen`);
- your Apple ID in Xcode → Settings → Accounts (a free one works);
- Developer Mode on the iPhone: Settings → Privacy & Security → Developer Mode. The switch appears once the phone has been connected to Xcode.

Then, with the iPhone connected by cable and unlocked:

1. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your team id and a bundle id prefix of your own. The file says where to find the team id.
2. Generate, build and install:
   ```sh
   scripts/app.sh generate   # the first time, it also fetches espeak-ng-data into Vendor/
   scripts/app.sh build      # the first build fetches about 900 MB of Swift packages
   scripts/app.sh install    # installs, then launches
   ```
   With more than one iPhone connected, add `--device <id>`; `scripts/app.sh devices` lists them.
3. The first launch fails until you trust the developer on the iPhone: Settings → General → VPN & Device Management → your Apple ID → Trust. Then run `scripts/app.sh install` again, or open the app.
4. With a free Apple ID, the app stops opening after 7 days. Run `scripts/app.sh build` and `install` again to renew it. The downloaded models stay.

On its first launch the app downloads about 2.9 GB of models (use Wi-Fi), then prepares Gemma for the GPU, which takes about 2 minutes the first time.

The app frees the models whenever it goes to the background, so they don't slow the rest of the phone, and loads them again when it's back on screen. After the first time that takes seconds, while the Start button says "Loading model…".

Settings → "Use earlier phrases as context" is on by default: Gemma hears each phrase with the session's last 10. The svc's prompt puts them in the answer's own "English: …" form, and E2B repeated them in 22 of 29 later answers on the Mac, so the app lists them as quoted pairs marked as reference only, which it repeated in none of 30.

Settings → "Speculative decoding" is experimental and off by default: LiteRT-LM's draft model guesses a few tokens ahead for Gemma to check in one step.

### Performance log

The app prints `[perf]` lines: model loads and frees with the app's memory, each phrase's timings, the thermal state, and main-thread stalls of 250 ms or more. To watch them, launch it from the Mac with its console attached:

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
