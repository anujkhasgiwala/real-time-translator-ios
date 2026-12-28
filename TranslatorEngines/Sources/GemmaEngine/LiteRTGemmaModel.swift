import Foundation
import LiteRTLM
import os
import TranslatorCore

/// Gemma 4 (E2B or E4B, a `.litertlm` file) on LiteRT-LM, as the pipeline's
/// `TranslationModel`.
///
/// One `Engine` holds the loaded weights for the life of this object. Each phrase
/// gets a fresh `Conversation`: LiteRT-LM has no way to reset one, and the svc's
/// context already travels in the user prompt.
public final class LiteRTGemmaModel: TranslationModel {
    public struct Settings: Sendable, Equatable {
        public enum Backend: String, Sendable, CaseIterable {
            case gpu, cpu
        }

        /// Activation precision. `automatic` lets LiteRT-LM choose (float16 on the GPU).
        /// `float32` works around LiteRT-LM's float16 digit corruption on Metal.
        public enum Activation: String, Sendable, CaseIterable {
            case automatic, float16, float32
        }

        public var backend = Backend.gpu
        public var activation = Activation.automatic
        /// LiteRT-LM's token budget: prompts, audio and output must fit in it. The worst
        /// case measured is about 1,650: 10 context phrases of 200 characters, 8 s of audio
        /// and 256 output tokens.
        public var maxNumTokens = 2048
        public var maxOutputTokens = 256
        public var topK = 64
        public var topP: Float = 0.95
        public var temperature: Float = 1.0
        /// nil draws a new seed for every phrase. LiteRT-LM's default is a fixed 0,
        /// which makes the same audio always produce the same text.
        public var seed: Int32?
        /// Puts the audio before the text in the user message. The svc sends the text first.
        public var audioFirst = false
        /// Loads the speculative-decoding drafter with the model, so the first phrase that
        /// uses it doesn't wait for it. Without it, that phrase loads the drafter.
        public var loadsDrafter = false
        /// Loads Gemma's vision encoder (on the GPU) with the model, so `translateImage`
        /// works. Off by default: it costs memory for as long as the model is loaded. On a
        /// Mac, E2B's footprint after a spoken phrase went from about 555 MB to 710 MB with
        /// the encoder loaded (its weights are about 150 MB), and to about 1.2 GB once an
        /// image had been read, which stays until the model is freed.
        public var loadsVision = false

        public init() {}

        var engineBackend: LiteRTLM.Backend {
            backend == .gpu ? .gpu : .cpu()
        }

        var activationDataType: ActivationDataType? {
            switch activation {
            case .automatic: nil
            case .float16: .float16
            case .float32: .float32
            }
        }

        func samplerSeed() -> Int {
            Int(seed ?? Int32.random(in: 0...Int32.max))
        }

        /// LiteRT-LM runs the vision encoder on the GPU (Metal on iOS), as its own Swift
        /// samples do; nil leaves the encoder unloaded.
        var visionBackend: LiteRTLM.Backend? {
            loadsVision ? .gpu : nil
        }

        func userContents(userPrompt: String, imageData: Data) -> [Content] {
            [.imageData(imageData), .text(userPrompt)]
        }

        func userContents(userPrompt: String, audioWAV: Data) -> [Content] {
            let text = Content.text(userPrompt)
            let audio = Content.audioData(audioWAV)
            return audioFirst ? [audio, text] : [text, audio]
        }
    }

    public let settings: Settings
    private let engine: Engine
    private let speculativeDecoding = OSAllocatedUnfairLock(initialState: false)

    /// Whether the next phrases use LiteRT-LM's speculative decoding (experimental): the
    /// model's multi-token drafter guesses a few tokens ahead and Gemma checks them in one
    /// step. The drafter loads with the model under `Settings.loadsDrafter`, or else the
    /// first time it's used. Off by default.
    public var usesSpeculativeDecoding: Bool {
        get { speculativeDecoding.withLock { $0 } }
        set { speculativeDecoding.withLock { $0 = newValue } }
    }

    private init(engine: Engine, settings: Settings) {
        self.engine = engine
        self.settings = settings
    }

    /// Loads the model. This takes seconds, and longer the first time, while LiteRT-LM
    /// fills `cacheDirectory`.
    public static func load(
        modelURL: URL,
        cacheDirectory: URL,
        settings: Settings = Settings()
    ) async throws -> LiteRTGemmaModel {
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        // Read once, when the engine is created.
        ExperimentalFlags.optIntoExperimentalAPIs()
        ExperimentalFlags.enableSpeculativeDecoding = settings.loadsDrafter ? true : nil
        let engine = Engine(engineConfig: try EngineConfig(
            modelPath: modelURL.path,
            backend: settings.engineBackend,
            visionBackend: settings.visionBackend,
            audioBackend: .cpu(),  // LiteRT-LM runs Gemma's audio encoder on the CPU only.
            maxNumTokens: settings.maxNumTokens,
            cacheDir: cacheDirectory.path,
            activationDataType: settings.activationDataType
        ))
        try await engine.initialize()
        return LiteRTGemmaModel(engine: engine, settings: settings)
    }

    public func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await generate(audioWAV: audioWAV, systemPrompt: systemPrompt, userPrompt: userPrompt) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Thrown by `translateImage` when the model was loaded without `Settings.loadsVision`.
    public struct VisionNotLoaded: Error, LocalizedError {
        public var errorDescription: String? {
            "Image translation needs the vision encoder: load Gemma with Settings.loadsVision on."
        }
    }

    /// Reads the text in a photo (JPEG or PNG bytes) and streams Gemma's answer, the same
    /// way `translate(audioWAV:...)` does. The image goes before the prompt, as Gemma's
    /// docs recommend. An image costs Gemma 4 up to 280 tokens (LiteRT-LM's default
    /// budget: at most 2,520 16-pixel patches, pooled 3x3), so with the prompt and
    /// `maxOutputTokens` it fits `Settings.maxNumTokens`. Signs and menus can run long, so
    /// `maxOutputTokens` defaults to 512, or the settings' value when that's larger.
    /// Throws `VisionNotLoaded` unless the model was loaded with `Settings.loadsVision`.
    public func translateImage(
        imageData: Data,
        systemPrompt: String,
        userPrompt: String,
        maxOutputTokens: Int? = nil
    ) -> AsyncThrowingStream<String, Error> {
        let settings = self.settings
        let maxOutputTokens = maxOutputTokens ?? max(settings.maxOutputTokens, 512)
        let loadsVision = settings.loadsVision
        return AsyncThrowingStream { continuation in
            guard loadsVision else {
                continuation.finish(throwing: VisionNotLoaded())
                return
            }
            let task = Task {
                do {
                    try await generate(
                        systemPrompt: systemPrompt,
                        maxOutputTokens: maxOutputTokens,
                        contents: { settings.userContents(userPrompt: userPrompt, imageData: imageData) }
                    ) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One spoken phrase: see `generate(systemPrompt:maxOutputTokens:contents:onText:)`.
    func generate(
        audioWAV: Data,
        systemPrompt: String,
        userPrompt: String,
        onText: @escaping @Sendable (String) -> Void
    ) async throws {
        let settings = self.settings
        try await generate(
            systemPrompt: systemPrompt,
            maxOutputTokens: settings.maxOutputTokens,
            contents: { settings.userContents(userPrompt: userPrompt, audioWAV: audioWAV) },
            onText: onText
        )
    }

    /// Runs one message, passing each piece of text to `onText`. Cancelling the calling
    /// task stops LiteRT-LM. Either way, this returns only after LiteRT-LM has finished
    /// with the message, so the engine is idle again. `contents` builds the user message's
    /// contents on the task that sends it (LiteRT-LM's `Content` isn't `Sendable`).
    func generate(
        systemPrompt: String,
        maxOutputTokens: Int,
        contents: @escaping @Sendable () -> [Content],
        onText: @escaping @Sendable (String) -> Void
    ) async throws {
        let settings = self.settings
        let lease = ConversationLease(
            try await engine.createConversation(with: ConversationConfig(
                systemMessage: Message(systemPrompt, role: .system),
                samplerConfig: try SamplerConfig(
                    topK: settings.topK,
                    topP: settings.topP,
                    temperature: settings.temperature,
                    seed: settings.samplerSeed()
                ),
                thinkingConfig: ThinkingConfig(enableThinking: false),
                // Always explicit: once the drafter has loaded, nil would keep using it.
                enableSpeculativeDecoding: usesSpeculativeDecoding
            )),
            cancel: { try? $0.cancel() }
        )
        // LiteRT-LM's stream stops yielding as soon as the task reading it is cancelled,
        // but generation goes on until `cancel()` takes effect. So it's read to its end on
        // a task that the caller's cancellation doesn't reach.
        let reader = Task.detached {
            do {
                let message = Message(contents: contents())
                let stream = try lease.start { $0.sendMessageStream(message, maxOutputTokens: maxOutputTokens) }
                for try await chunk in stream {
                    // Text after a cancel means LiteRT-LM may have lost it, so send it again.
                    if lease.resendCancelIfNeeded() { continue }
                    onText(chunk.toString)
                }
                await lease.release()
            } catch {
                await lease.release()
                throw error
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await reader.value
            } onCancel: {
                lease.cancel()
            }
        } catch {
            // A cancelled phrase ends with LiteRT-LM's own "CANCELLED" error.
            throw Task.isCancelled ? CancellationError() : error
        }
        try Task.checkCancellation()
    }
}
