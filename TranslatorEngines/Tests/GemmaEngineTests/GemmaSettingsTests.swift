import Foundation
import LiteRTLM
import Testing
@testable import GemmaEngine

@Suite struct GemmaSettingsTests {
    @Test func defaultsSuitThePhone() {
        let settings = LiteRTGemmaModel.Settings()
        #expect(settings.backend == .gpu)
        #expect(settings.activation == .automatic)
        #expect(settings.seed == nil)
        #expect(!settings.audioFirst)
    }

    @Test func samplingFollowsTheSpec() {
        let settings = LiteRTGemmaModel.Settings()
        #expect(settings.maxOutputTokens == 256)
        #expect(settings.topK == 64)
        #expect(settings.topP == 0.95)
        #expect(settings.temperature == 1.0)
    }

    @Test func activationMapsToLiteRT() {
        var settings = LiteRTGemmaModel.Settings()
        #expect(settings.activationDataType == nil)
        settings.activation = .float16
        #expect(settings.activationDataType == .float16)
        settings.activation = .float32
        #expect(settings.activationDataType == .float32)
    }

    @Test func aFixedSeedIsUsedAsIs() {
        var settings = LiteRTGemmaModel.Settings()
        settings.seed = 7
        #expect(settings.samplerSeed() == 7)
    }

    @Test func withoutASeedEachPhraseGetsAFreshOneThatFitsLiteRT() {
        let seeds = (0..<20).map { _ in LiteRTGemmaModel.Settings().samplerSeed() }
        #expect(Set(seeds).count > 1)
        #expect(seeds.allSatisfy { (0...Int(Int32.max)).contains($0) })
    }

    @Test func textComesBeforeAudioUnlessAudioFirst() {
        var settings = LiteRTGemmaModel.Settings()
        let wav = Data([1, 2, 3])
        let textFirst = settings.userContents(userPrompt: "hi", audioWAV: wav)
        #expect(textFirst.count == 2)
        if case .text(let text) = textFirst[0] { #expect(text == "hi") } else { Issue.record("expected text first") }
        if case .audioData(let data) = textFirst[1] { #expect(data == wav) } else { Issue.record("expected audio second") }

        settings.audioFirst = true
        let audioFirst = settings.userContents(userPrompt: "hi", audioWAV: wav)
        #expect(audioFirst.count == 2)
        if case .audioData = audioFirst[0] {} else { Issue.record("expected audio first") }
        if case .text = audioFirst[1] {} else { Issue.record("expected text second") }
    }
}
