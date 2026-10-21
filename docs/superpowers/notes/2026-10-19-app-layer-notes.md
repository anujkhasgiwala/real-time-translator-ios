# App layer: notes for the plan

Input for the app plan (audio, session, UI), collected from the TranslatorCore and engine reviews. The spec stays the reference; these are the details the reviews turned up.

## Session and pipeline

- **One pipeline per Start.** Load the engines once and share them; a stopped pipeline stays stopped, and a new one starts the context afresh.
- **One consumer.** Consume `events` in one long-lived task owned by the session, never in a view's `.task`. Capture `pipeline.events`, not the pipeline: a task that captures the pipeline keeps it alive, so releasing it would never end `events`.
- **One submitter.** Submit through one `AsyncStream<[Int16]>` and a single forwarding task. (Making `submit` nonisolated would remove this rule, if the boilerplate grates.)
- **Always stop.** `await stop()` on Stop, on `.fatal`, and when the scene leaves `.active`, since iOS allows no GPU work in the background. Teardown also cancels the consumer and submitter tasks, because dropping a `Task` handle doesn't cancel it.
- **Ignore late events.** Events produced before `stop()` can arrive after it, so the session drops them once it has stopped.
- **Per-phrase model timeout.** The pipeline stops a phrase after `Configuration.modelTimeout` (30 s) and reports it as `.modelError`.

## Capture

- **Feed `PhraseCapture` everything the converter returns.** It cuts the audio into the 100 ms chunks the segmenter needs, holds chunks back while the phone speaks, and returns the phrases to submit. Make one per session.
- **One sample-rate constant** for both `PhraseSegmenter.Configuration.sampleRate` and the pipeline's `inputSampleRate`.
- **Threshold slider:** clamp the Diagnostics loudness threshold to a small positive range.

## Half-duplex

`PhraseCapture` and its `MicGate` hold the rules; the session reports the player's buffers.
- **Each scheduled `.speech` buffer:** call `speechBufferScheduled()` and submit the phrase it returns. That's the phrase that was being captured when the phone started speaking.
- **Each buffer's completion:** call `speechBufferFinished(at:)`. Schedule with the `.dataPlayedBack` callback type, so it fires once the audio has been heard, not when the node has consumed it. The mic opens 250 ms after the last buffer. `.speechDone` only means synthesis finished.
- **One actor:** `PhraseCapture` has no locking, so the tap's blocks and the completions hop to the session's actor.

## Pause

Keep consuming events and queue the buffers; the pipeline deliberately has no pause.

## Rows and status

`TranscriptBoard` folds the events. Apply each event, and call `end()` on Stop and when `events` ends.
- **Rows:** `.translated(entry)` or `.unintelligible` ("Couldn't make that out"), oldest first. Make one board per session, since phrase ids restart at 1.
- **Status line:** "Speaking" while `PhraseCapture.isSpeaking`, else "Translating" while `translating` isn't empty, else "Listening".
- **Banner:** "Translation failed" while `showsFailure`. `fatalMessage` is what the session stops with.

## Latency accounting

- The pipeline's timings run from submit and include the wait in stage 1's queue.
- The speaker stopped about 400 ms before submit (the silence hang). Add it when checking the spec's targets of about 3 s to text and 4 s to first audio.
- Measure first audio as the first `.speech` event minus the submit time, as FixtureEval does.

## Small core additions

- `PCM.rms` takes Float samples too, for the visualizer's playback level. `Direction` is `Codable` and has `reversed`.
- Consider renaming `Phrase`, since "phrase" means the audio unit everywhere else.
- Settings that replace `configuration.prompts` must pass `preserveNumbers: true`; `PromptBuilder()` alone builds the svc-exact prompt.

## Engines

- **Overlap across Stop and Start.** `stop()` returns before the engines are idle, so a quick Start can briefly run two pipelines' calls on one model. Both engines cope: Kokoro's adapter synthesizes on its own serial queue, and LiteRT-LM runs a second conversation's work after the first. The Gemma plan's `droppingTheStreamStopsLiteRT` test starts a phrase right after dropping one, which covers this.
- **One Kokoro voice, shared.** espeak-ng starts once per process with the first voice's `espeakData` and ignores later paths, and each voice loads its own model of about 330 MB. Create one `SherpaKokoroVoice` and share it.
- **Create the voice only from a ready pack.** sherpa-onnx ends the process on some bad files, such as a corrupt model of the right size, instead of throwing. Check `store.isReady(ModelCatalog.kokoro)` first, pass `store.folder(for: ModelCatalog.kokoro)`, and never create the voice while that pack is downloading or being deleted. An unchecked voice would crash every launch, before Setup could repair the files.
- **Clock times are rewritten for speech.** sherpa-onnx turns ":" into ",", so "7:45" was spoken as a decimal in Spanish, Italian and French ("siete coma cuarenta y cinco"), a French "7h45" said the letter "h" ("ash"), and an Italian "7.45" said "punto". `SherpaKokoroVoice.spokenText(_:language:)` fixes the text it speaks, inside `synthesize`: a ":" between digits becomes a space, a French "h" after an hour becomes "heures", and an Italian "7.45" (hour 0 to 23, minutes 00 to 59) reads like "7:45". The caller and the transcript see the original text. Left as they are, for the ear check: minutes "00" are read "zero zero", French says "un heure" for 1, a Spanish "19:30 h" ends with "hache", a French "3,5 h" says the letter, and an Italian price written "3.50" reads as two numbers.
- **Static frameworks.** `SherpaOnnxC.framework` (21 MB) and `onnxruntime.framework` (45 MB) are static. SwiftPM copies their bundles into the build products, so check that the app doesn't embed them under `Frameworks/`: they'd be dead weight there, and the App Store rejects them.
- **A slow first resolve.** The first package resolve fetches about 900 MB of xcframeworks. About 650 MB is sherpa-onnx and onnxruntime-libs, which ship every variant, including the shared and visionOS builds. The other 250 MB is LiteRT-LM.

## Setup (ModelStore)

The spec's section 7 has the layout and the one-store rule. For the screen:

- **Progress arrives off the main thread.** `download(_:progress:)` calls back on a background thread, one call at a time, and the download waits for each call. Hop to the main actor and return quickly. Show `.verifying(file:)` as its own step, since hashing 2.6 GB takes a while.
- **Restarts are safe.** Callers that need the same file share one transfer. A cancelled caller stops waiting at once, but the transfer goes on while anyone waits, so a restarted `.task` or a Retry button rejoins it or resumes from the partial file.
- **A stop is `CancellationError`,** never `URLError.cancelled`, and it's also what a download gets when its pack is deleted. Show it as stopped, not failed.
- **Errors read as sentences.** `ModelStoreError` is a `LocalizedError`, so show `localizedDescription`. `URLError` and file system errors can come through too.
- **`delete` is `async throws`.** It stops the pack's transfers and waits for them before removing anything.

## Diagnostics (FixtureEval)

For the Diagnostics screen, mostly from the FixtureEval review:

- **Bundle `Fixtures/` as a folder reference.** FixtureEval reads `<dir>/fixtures.json` and `<dir>/wav/<id>.wav` (`Fixture.all(in:)` and `audio(in:)`), so the app ships the repo's `Fixtures/` as a folder reference, as it does `espeak-ng-data/`, and passes that folder's URL. A group would flatten `wav/` into the bundle's root.
- **A summary type for the UI.** `summary(of:)` returns only lines of text. Diagnostics needs a public per-language summary (parsed, valid, similarity, numbers, timings) to lay out itself.
- **Namespacing.** FixtureEval's public free functions (`evaluate`, `summary`, `normalized`, `similarity`, and also `numbersRight` and `elapsedSeconds`) land in the app's global namespace. Put them under a type.
- **The production configuration.** Give `evaluate` a `configure: (inout TranslationPipeline.Configuration) -> Void` parameter, so Diagnostics runs the pipeline as the session configures it.
- **A testable `EngineEval.run`.** Inject the model, so `run` can be tested without Gemma.
- **Number slips to watch.** E2B's known slips are times. English "7:45" becomes "sette e quindici" (7:15) in Italian, and without the numbers directive Hindi "7:45" became "seven thirty" (`docs/phase0-mac-results.md`). The report's "Number phrases" section checks them on the phone, as input to the choice between E2B and E4B.
