# App layer: notes for the plan

Input for the app plan (audio, session, UI), collected from the TranslatorCore reviews. The spec stays the reference; these are the details the reviews turned up.

## Session and pipeline

- **One pipeline per Start.** Load the engines once and share them; a stopped pipeline stays stopped, and a new one starts the context afresh.
- **One consumer.** Consume `events` in one long-lived task owned by the session, never in a view's `.task`. Capture `pipeline.events`, not the pipeline: a task that captures the pipeline keeps it alive, so releasing it would never end `events`.
- **One submitter.** Submit through one `AsyncStream<[Int16]>` and a single forwarding task. (Making `submit` nonisolated would remove this rule, if the boilerplate grates.)
- **Always stop.** `await stop()` on Stop, on `.fatal`, and when the scene leaves `.active`, since iOS allows no GPU work in the background. Teardown also cancels the consumer and submitter tasks, because dropping a `Task` handle doesn't cancel it.
- **Ignore late events.** Events produced before `stop()` can arrive after it, so the session drops them once it has stopped.
- **Per-phrase model timeout.** The pipeline has none. Decide whether the session adds one or the adapter does.

## Capture

- **Exactly 1600-sample chunks.** AVAudioConverter doesn't return a fixed frame count, and the segmenter only reproduces the web UI's decisions on 100 ms chunks. Add a small re-chunker to TranslatorCore, with tests.
- **One sample-rate constant** for both `PhraseSegmenter.Configuration.sampleRate` and the pipeline's `inputSampleRate`.
- **Threshold slider:** clamp the Diagnostics loudness threshold to a small positive range.

## Half-duplex

- **Playback starts** at the first scheduled `.speech` buffer: call `flush()` on the segmenter and submit what it returns.
- **Playback ends** at the player node's completion for the last buffer, plus 250 ms. `.speechDone` only means synthesis finished.
- A pure mic-gate state machine for this belongs in TranslatorCore, where it can be tested.

## Pause

Keep consuming events and queue the buffers; the pipeline deliberately has no pause.

## Rows and status

- **Phrase ids restart at 1** for each pipeline: clear the rows on Start, or key them by session and phrase id.
- **`.unintelligible` isn't a `TranscriptEntry`,** so the app needs its own row enum.
- **"Translating"** runs from `.translating(id)` to that phrase's outcome: `.noSpeech`, `.unintelligible`, `.transcript` or `.modelError`. **"Speaking"** comes from the player.
- When `events` ends, treat every phrase in flight as finished.

## Latency accounting

- The pipeline's timings run from submit and include the wait in stage 1's queue.
- The speaker stopped about 400 ms before submit (the silence hang). Add it when checking the spec's targets of about 3 s to text and 4 s to first audio.
- Measure first audio as the first `.speech` event minus the submit time, as FixtureEval does.

## Small core additions

- A Float overload of `PCM.rms`, for the visualizer's playback level.
- `Direction`: `Codable` (to persist the pair) and `reversed` (for the swap button).
- Consider renaming `Phrase`, since "phrase" means the audio unit everywhere else.
- Settings that replace `configuration.prompts` must pass `preserveNumbers: true`; `PromptBuilder()` alone builds the svc-exact prompt.

## Engines

- **Overlap across Stop and Start.** `stop()` returns before the engines are idle, so a quick Start can briefly run two pipelines' calls on one model. Both engines cope: Kokoro's adapter synthesizes on its own serial queue, and LiteRT-LM runs a second conversation's work after the first. The Gemma plan's `droppingTheStreamStopsLiteRT` test starts a phrase right after dropping one, which covers this.

## Diagnostics (FixtureEval)

Left for the app plan from the FixtureEval review:

- **A summary type for the UI.** `summary(of:)` returns only lines of text. Diagnostics needs a public per-language summary (parsed, valid, similarity, numbers, timings) to lay out itself.
- **Namespacing.** FixtureEval's public free functions (`evaluate`, `summary`, `normalized`, `similarity`, and also `numbersRight` and `elapsedSeconds`) land in the app's global namespace. Put them under a type.
- **The production configuration.** Give `evaluate` a `configure: (inout TranslationPipeline.Configuration) -> Void` parameter, so Diagnostics runs the pipeline as the session configures it.
- **A testable `EngineEval.run`.** Inject the model, so `run` can be tested without Gemma.
