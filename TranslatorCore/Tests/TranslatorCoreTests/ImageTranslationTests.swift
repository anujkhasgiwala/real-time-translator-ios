import Testing
import TranslatorCore

@Suite struct ImageTranslationTests {
    private let esToEn = Direction(source: .spanish, target: .english)

    @Test func splitsTheOriginalFromTheTranslation() {
        let raw = "Original:\nSALIDA DE EMERGENCIA\nNo fumar\nEnglish:\nEMERGENCY EXIT\nNo smoking\n"
        #expect(ImageTranslation.parse(raw, direction: esToEn)
            == .translated(original: "SALIDA DE EMERGENCIA\nNo fumar", translation: "EMERGENCY EXIT\nNo smoking"))
    }

    @Test func toleratesMarkdownHeadingsAndAMissingOriginalHeading() {
        let raw = "SALIDA\n**English:**\nEXIT"
        #expect(ImageTranslation.parse(raw, direction: esToEn) == .translated(original: "SALIDA", translation: "EXIT"))
    }

    @Test func noTextAndUnformattedAnswers() {
        #expect(ImageTranslation.parse("NO TEXT", direction: esToEn) == .noText)
        #expect(ImageTranslation.parse("  ", direction: esToEn) == .noText)
        #expect(ImageTranslation.parse("It says exit.", direction: esToEn) == .unformatted("It says exit."))
    }

    @Test func thePromptNamesTheTargetHeading() {
        let prompts = ImageTranslation.prompts(direction: esToEn)
        #expect(prompts.system.contains("\nEnglish:\n"))
        #expect(prompts.user.contains("probably Spanish"))
    }
}
