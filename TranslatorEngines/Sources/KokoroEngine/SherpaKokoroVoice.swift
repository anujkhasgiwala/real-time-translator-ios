import Foundation
import ModelStore
import SherpaOnnx
import TranslatorCore

public enum KokoroError: Error, Equatable {
    /// A model file, or the espeak-ng data, isn't where it should be.
    case missingFile(String)
    /// A model file isn't the pinned size, so it's incomplete or wrong.
    case wrongSize(String, expected: Int64, actual: Int64)
    /// sherpa-onnx couldn't create the engine.
    case engineFailed
    /// `SherpaKokoroVoice.voices` has no voice for this language.
    case noVoice(Language)
    /// Synthesis produced no audio.
    case noAudio
}

/// Sentences the Setup screen can show as they are.
extension KokoroError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .missingFile(name):
            "\(name) is missing, so the Kokoro voice can't start."
        case let .wrongSize(name, expected, actual):
            // Exact counts too, since the two can round to the same size.
            "\(name) came out at \(Self.bytes(actual)) instead of \(Self.bytes(expected)), so the Kokoro voice can't start. Try the download again."
        case .engineFailed:
            "The Kokoro voice couldn't start from its model files. They may be damaged, so try the download again."
        case let .noVoice(language):
            "There is no Kokoro voice for \(language.rawValue)."
        case .noAudio:
            "The Kokoro voice produced no audio for this text."
        }
    }

    private static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.includesActualByteCount = true
        return formatter.string(fromByteCount: count)
    }
}

/// Kokoro (kokoro-multi-lang-v1_0, fp32) through sherpa-onnx 1.13.8, as the
/// pipeline's `SpeechSynthesizer`.
///
/// - **`modelDirectory` must be a verified one.** Pass a directory that `ModelStore` has
///   verified by size and SHA-256 (`isReady`). `init` only checks that each file exists
///   at its pinned size, which catches missing and truncated files and nothing else. A
///   corrupt file of the right size gets through, and sherpa-onnx 1.13.8 ends the process
///   on some of those instead of returning an error: a `model.onnx` that ONNX Runtime
///   can't parse (an uncaught `Ort::Exception`) and espeak-ng data that fails its version
///   check. A `voices.bin` of the wrong size ends it too, but the size check stops that
///   one. A missing file is no threat to the process: `init` throws `missingFile`, and
///   sherpa-onnx itself would only return no engine, which is `engineFailed`.
/// - **One engine for all languages.** The engine is created with `lang: "en-us"`.
///   Each call picks its espeak-ng language and Kokoro speaker through `extra["lang"]`
///   and `sid`.
/// - **Long text is spoken in pieces.** sherpa-onnx ends the process on a long run of
///   words with no sentence punctuation, and on some runs of numbers or of words that
///   espeak-ng spells out, so text over `maxPieceWeight` is split and the audio joined.
///   Characters are weighed by the tokens they can cost, so a digit counts for many
///   letters, and so does a letter of "zzz" or a lone "u". A normal sentence goes
///   through whole, in one call.
/// - **Clock times are rewritten for the voice.** sherpa-onnx turns ":" into ",", so
///   "7:45" was read as a number with a comma in Spanish, Italian and French. See
///   `spokenText(_:language:)`. The transcript keeps the text it has.
/// - **Synthesis runs on its own serial queue.** It's synchronous and takes about a
///   second per sentence, so it stays off the caller's executor, one sentence at a time.
/// - **Create one voice and share it.** Every voice loads its own copy of the model, about
///   330 MB. espeak-ng starts once per process, with the first voice's `espeakData` path,
///   and the paths of later voices are ignored.
public final class SherpaKokoroVoice: SpeechSynthesizer, @unchecked Sendable {
    public struct Voice: Sendable, Equatable {
        /// espeak-ng language. "en" would mean British English, and "fr-fr" gives no audio.
        public let language: String
        public let speaker: Int
    }

    /// The web app's voices: af_heart, ef_dora, ff_siwis, hf_alpha, if_sara.
    public static let voices: [Language: Voice] = [
        .english: Voice(language: "en-us", speaker: 3),
        .spanish: Voice(language: "es", speaker: 28),
        .french: Voice(language: "fr", speaker: 30),
        .hindi: Voice(language: "hi", speaker: 31),
        .italian: Voice(language: "it", speaker: 35),
    ]

    /// The voice for `language`. A language that `voices` lacks gets `noVoice`, not
    /// `noAudio`, so a missing voice can be told from a failed synthesis. The tests pass a
    /// smaller table.
    static func voice(for language: Language, in voices: [Language: Voice] = SherpaKokoroVoice.voices) throws -> Voice {
        guard let voice = voices[language] else { throw KokoroError.noVoice(language) }
        return voice
    }

    /// Files espeak-ng can't start without.
    static let requiredEspeakFiles = ["phontab", "phonindex", "phondata", "intonations"]

    // What makes `@unchecked Sendable` safe: after `init`, `tts` is only touched on `queue`.
    private let tts: SherpaOnnxOfflineTtsWrapper
    private let queue = DispatchQueue(label: "SherpaKokoroVoice", qos: .userInitiated)

    /// - Parameters:
    ///   - modelDirectory: holds `ModelCatalog.kokoro`'s files (model.onnx, voices.bin,
    ///     tokens.txt), verified by `ModelStore`.
    ///   - espeakData: the espeak-ng-data folder, bundled with the app. Only the four
    ///     files espeak-ng can't start without are looked for, by name. Only the first
    ///     voice's path counts: espeak-ng starts once per process.
    public init(modelDirectory: URL, espeakData: URL, threads: Int = 2) throws {
        // The engine loads the paths that passed the check, found by the catalog's file
        // names, so what it loads is what was checked.
        let paths = try Self.checkedPaths(of: ModelCatalog.kokoro.files, in: modelDirectory)
        func path(_ name: String) throws -> String {
            guard let path = paths[name] else { throw KokoroError.missingFile(name) }
            return path
        }
        let modelPath = try path("model.onnx")
        let voicesPath = try path("voices.bin")
        let tokensPath = try path("tokens.txt")
        for name in Self.requiredEspeakFiles
        where !FileManager.default.fileExists(atPath: espeakData.appendingPathComponent(name).path) {
            throw KokoroError.missingFile("espeak-ng-data/\(name)")
        }

        // sherpa's config holds C string pointers that live only until the
        // autorelease pool drains, so the engine is created inside the same pool.
        let tts = autoreleasepool {
            let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                model: modelPath,
                voices: voicesPath,
                tokens: tokensPath,
                dataDir: espeakData.path,
                lang: "en-us"
            )
            var config = sherpaOnnxOfflineTtsConfig(
                model: sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: threads, debug: 0, provider: "cpu")
            )
            return SherpaOnnxOfflineTtsWrapper(config: &config)
        }
        guard tts.tts != nil else { throw KokoroError.engineFailed }
        self.tts = tts
    }

    /// Checks that each file exists at its pinned size and returns where each one is, by
    /// name.
    ///
    /// Links are followed, as sherpa-onnx follows them: `attributesOfItem` would measure
    /// the link itself, a few dozen bytes. A link to nowhere counts as a missing file.
    private static func checkedPaths(of files: [ModelFile], in directory: URL) throws -> [String: String] {
        var paths: [String: String] = [:]
        for file in files {
            let url = directory.appendingPathComponent(file.name).resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: url.path),
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            else { throw KokoroError.missingFile(file.name) }
            guard size.int64Value == file.size else {
                throw KokoroError.wrongSize(file.name, expected: file.size, actual: size.int64Value)
            }
            paths[file.name] = url.path
        }
        return paths
    }

    public func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        try await synthesize(text, voice: Self.voice(for: language))
    }

    /// `synthesize(_:language:)` with the voice chosen by the caller. The tests use it to
    /// speak one text with two espeak-ng languages.
    func synthesize(_ text: String, voice: Voice) async throws -> SynthesizedAudio {
        // Times are rewritten first, because that changes the length that gets weighed.
        let pieces = Self.pieces(of: Self.spokenText(text, language: voice.language))
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try speak(pieces, voice: voice) })
            }
        }
    }

    /// Speaks the pieces in order and joins their samples. Runs on `queue`.
    private func speak(_ pieces: [String], voice: Voice) throws -> SynthesizedAudio {
        var samples: [Float] = []
        var sampleRate = 0
        for piece in pieces {
            let generated = autoreleasepool {
                tts.generateWithConfig(
                    text: piece,
                    config: SherpaOnnxGenerationConfigSwift(speed: 1.0, sid: voice.speaker, extra: ["lang": voice.language]),
                    callback: nil,
                    arg: nil
                )
            }
            guard generated.audio != nil, generated.n > 0 else { throw KokoroError.noAudio }
            sampleRate = Int(generated.sampleRate)
            samples += generated.samples
        }
        guard !samples.isEmpty else { throw KokoroError.noAudio }
        return SynthesizedAudio(samples: samples, sampleRate: sampleRate)
    }

    /// What the voice is asked to say for `text`, in the espeak-ng language `language`. The
    /// transcript keeps its own text: only the speech changes.
    ///
    /// sherpa-onnx 1.13.8 turns every ":" into "," before it phonemizes, so a time such as
    /// "7:45" is read as a number with a comma: "siete coma cuarenta y cinco", "sette
    /// virgola quarantacinque", "sept virgule quarante-cinq". English and Hindi read it well
    /// either way. Two other ways of writing a time are read wrongly too: a French "7 h 45"
    /// or "7h45", with the letter, "ash", and an Italian "7.45", which is how Italian writes
    /// a time, as a decimal, "sette punto quarantacinque". So:
    /// - **Every language:** a ":" between digits becomes a space. "7 45" is read as two
    ///   numbers one after the other, which is how a time is said.
    /// - **French:** an "h" after the digits of an hour, with a space before it or not,
    ///   becomes "heures", or "heure" for 0 and 1. "7h45" and "7 h 45" are "7 heures 45".
    /// - **Italian:** an hour from 0 to 23, a ".", and two-digit minutes from 00 to 59
    ///   become "7 45". A decimal with one digit after the point ("7.5"), a longer number
    ///   ("1.234", "7.455"), a date ("25.12.2025") and a time with seconds ("7.45.30") are
    ///   left as they are.
    ///
    /// Other dots are left alone, those of Spanish and French too.
    static func spokenText(_ text: String, language: String) -> String {
        let characters = Array(text)
        var spoken = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if isDigit(character), let time = clockTime(in: characters, at: index, language: language) {
                spoken += time.spoken
                index = time.end
                continue
            }
            let isClockColon = character == ":"
                && index > 0 && isDigit(characters[index - 1])
                && index + 1 < characters.count && isDigit(characters[index + 1])
            spoken.append(isClockColon ? " " : character)
            index += 1
        }
        return spoken
    }

    /// The French "7h45" or Italian "7.45" that starts at `start`, as the voice should be
    /// given it, and the index where the text goes on after it. Nil when none starts there.
    private static func clockTime(
        in characters: [Character], at start: Int, language: String
    ) -> (spoken: String, end: Int)? {
        // The hour is a number of its own: not the end of a longer number, of a time or of
        // a word ("1,5 h", "7:45 h", "A7").
        if start > 0 {
            let before = characters[start - 1]
            if before.isLetter || isDigit(before) { return nil }
            if ".,:".contains(before), start > 1, isDigit(characters[start - 2]) { return nil }
        }
        var end = start + 1
        while end < characters.count, isDigit(characters[end]) { end += 1 }
        let hour = String(characters[start..<end])

        switch language {
        case "fr":
            // The "h" is a word of its own, not the start of one ("5 hommes").
            var mark = end
            if mark < characters.count, characters[mark].isWhitespace { mark += 1 }
            guard mark < characters.count, characters[mark] == "h" || characters[mark] == "H" else { return nil }
            let after = mark + 1
            if after < characters.count, characters[after].isLetter { return nil }
            let unit = (Int(hour) ?? 2) <= 1 ? "heure" : "heures"
            let separator = after < characters.count && isDigit(characters[after]) ? " " : ""
            return ("\(hour) \(unit)\(separator)", after)
        case "it":
            guard end - start <= 2, end + 2 < characters.count, characters[end] == ".",
                  isDigit(characters[end + 1]), isDigit(characters[end + 2])
            else { return nil }
            let minutes = String(characters[(end + 1)...(end + 2)])
            guard let hourValue = Int(hour), hourValue <= 23, let minuteValue = Int(minutes), minuteValue <= 59
            else { return nil }
            // Not the start of a longer number or date: "7.455", "7.45.30", "7.45,5".
            let after = end + 3
            if after < characters.count {
                if isDigit(characters[after]) { return nil }
                if ".,".contains(characters[after]), after + 1 < characters.count, isDigit(characters[after + 1]) {
                    return nil
                }
            }
            return ("\(hour) \(minutes)", after)
        default:
            return nil
        }
    }

    /// The most weight sent to sherpa-onnx in one call. Longer text is spoken in pieces.
    ///
    /// **What has to hold is at most 509 tokens in one call.** sherpa-onnx 1.13.8 turns the
    /// text of a call into phoneme tokens and cuts them into chunks of 509, and the model
    /// takes fewer than 510 at a time (`style_dim=510,1,256`): `OfflineTtsKokoroModel::Run`
    /// ends the process on a run of 510 or more, `if (len >= dim0) SHERPA_ONNX_EXIT(-1)`,
    /// after it logs "Bad things happened! 510 vs 510".
    ///
    /// Over 509 tokens a call can get there in two ways. A "." adds two tokens, so a chunk
    /// can come to 510. And a run of fewer than 5 ids, which is one or two tokens, is merged
    /// into the run before it with no check of the size, so a last chunk of one or two
    /// tokens turns 509 into 510 or 511. Up to 509 tokens a call is safe: it isn't chunked,
    /// and a merge only joins runs of the same call, so it can't make a run bigger than the
    /// call.
    ///
    /// The pipeline already splits at sentence ends, so what gets here is run-on text with no
    /// `.!?` for hundreds of characters, numbers, or words that espeak-ng spells out. In
    /// English "1234567890 1234567890 1234567890 1234567890 12345678 dolla" is 510 tokens,
    /// and 102 lone "u"s followed by a period, a sentence of only 204 characters, is 511.
    ///
    /// Tokens can't be counted before the call, so each character is weighed by the most
    /// tokens it can cost (`weights(of:)`), and a piece may weigh 250. In the kinds of text
    /// measured a unit of weight cost at most about 1.8 tokens, and 509 tokens for 250 is
    /// 2.04 a unit, so a piece within the limit should stay within 509 tokens. That is a
    /// margin measured on those kinds of text, not a bound: the gaps named at
    /// `weights(of:)`, and text of a kind that wasn't measured, can pass it. Ordinary text
    /// of up to 250 characters goes through whole, apart from the weight of its one-letter
    /// words.
    static let maxPieceWeight = 250

    static let latinWeight = 1
    static let spelledLetterWeight = 10
    static let devanagariWeight = 3
    static let digitWeight = 14
    static let otherWeight = 40
    static let emojiWeight = 80

    /// What each of `characters` weighs against `maxPieceWeight`: about the most phoneme
    /// tokens it can cost in the kinds of text measured, so that a piece within the limit
    /// stays within the 509 tokens of a call. That's `baseWeight(of:)`, except in a Latin
    /// word that espeak-ng spells out letter by letter, where each letter weighs
    /// `spelledLetterWeight`.
    ///
    /// A Latin word is a run of Latin letters, digits and apostrophes. It's spelled out when
    /// it is a single letter, has no vowel (`y` counts as one), is all capitals with at
    /// least two letters, or has a digit in it. A single letter is spelled out in every
    /// language, with no list of the one-letter words that are real ("a", "y", "e", "o",
    /// "à", "I"), so each counts for 10 though most cost little. Accented vowels are
    /// vowels, so ordinary Spanish, French and Italian text weighs what it did, apart from
    /// its one-letter words.
    ///
    /// In the five voices a spelled-out letter costs up to 9.5 tokens, which is "w" (7.6 to
    /// 9.5, and about 11 for a "w " in Hindi). "x" and "z" cost 4 to 6, "hmm", "shhh" and
    /// "brrr" 2.7 to 4.3, "www.wwf.org" up to 7.2 a character, and initialisms 2 to 4. A
    /// lone letter with its space costs 0 to 4 for "a", "e", "i" and "o", 2 to 9 for "u"
    /// and "y", and up to 20 for an accented one ("ê" in French), which is 11 weight. One
    /// long word is safe, because espeak-ng stops at about 190 tokens. Many short ones are
    /// not: "zzz" 32 times is 127 characters and, in Spanish, 511 tokens, which ended the
    /// process, and so did 102 lone "u"s with a period in English.
    ///
    /// What the weights don't cover:
    /// - **Lowercase Roman numerals with an "i":** "iii", "vii", "xiv" and "xxi" cost 3 to 21
    ///   tokens with their space, 13 to 21 in English and Hindi, against a weight of 3 to 6.
    ///   A piece that is mostly such numerals can pass 509 tokens. A numeral with no vowel
    ///   ("xv", "xx", "xl", "mcm") or in capitals ("XIV") is already spelled out. A rule for
    ///   the rest would also spell out "il", "di", "mi", "ci", "li" and "vi" (Italian and
    ///   Spanish words) and "did", "mix", "dix" and "civil", which cost 3 to 8 tokens, so
    ///   the gap is left open.
    /// - The chain of emoji that `baseWeight(of:)` describes.
    static func weights(of characters: [Character]) -> [Int] {
        var result = characters.map(baseWeight(of:))
        var start = 0
        while start < characters.count {
            guard isWordCharacter(characters[start]) else {
                start += 1
                continue
            }
            var end = start + 1
            while end < characters.count, isWordCharacter(characters[end]) { end += 1 }
            if isSpelledOut(characters[start..<end]) {
                for index in start..<end where isLatinLetter(characters[index]) {
                    result[index] = spelledLetterWeight
                }
            }
            start = end
        }
        return result
    }

    /// The weight of `text`, which `pieces(of:limit:)` keeps under the limit.
    static func weightedLength(of text: String) -> Int {
        weights(of: Array(text)).reduce(0, +)
    }

    /// What a character weighs on its own. Measured with the token log of sherpa-onnx
    /// 1.13.8, in the five voices:
    /// - **Latin letters, spaces and sentence punctuation: 1.** Ordinary words cost 0.9 to
    ///   1.5 tokens a character, the most for accented names, German words and Latin
    ///   words in the Hindi voice.
    /// - **Devanagari: 3.** It costs 2.1 to 2.5 a character in a sentence and up to 3 in a
    ///   single word, in every voice.
    /// - **Digits: 14.** A number is spoken as words, up to 12.4 tokens a digit: in English
    ///   "7777777777" is 124 tokens.
    /// - **Other symbols, and letters of other scripts: 40.** The voice spells them out: up
    ///   to 20 tokens for a symbol, and for a letter 24 in Thai, 27.5 in Tifinagh and 36 in
    ///   Ethiopic.
    /// - **Emoji: 80.** An emoji is read as its name, up to 62 tokens: "😍" in Hindi.
    ///
    /// A `Character` is weighed by its first scalar and is never split. So a chain of emoji
    /// joined by zero-width joiners weighs 80, however long it is. Real ones cost up to 62
    /// tokens, a family of four 49 in Hindi, but 20 people in a chain cost 120, so a chain
    /// long enough to pass 509 tokens isn't covered.
    static func baseWeight(of character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return latinWeight }
        switch scalar.properties.generalCategory {
        case .decimalNumber:
            return digitWeight
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            if isLatin(scalar) { return latinWeight }
            return isDevanagari(scalar) ? devanagariWeight : otherWeight
        case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format,
             .nonspacingMark, .spacingMark, .enclosingMark:
            return latinWeight
        case .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation,
             .connectorPunctuation, .otherPunctuation:
            return pauseMarks.contains(character) ? latinWeight : otherWeight
        default:
            return scalar.properties.isEmojiPresentation ? emojiWeight : otherWeight
        }
    }

    /// Whether a word, a run of word characters, is one that espeak-ng spells out.
    private static func isSpelledOut(_ word: ArraySlice<Character>) -> Bool {
        let letters = word.filter(isLatinLetter)
        guard !letters.isEmpty else { return false }
        // A single letter is read by its name, whatever it is. That leaves the test for
        // capitals to words of two letters or more.
        return letters.count == 1
            || word.contains(where: isDigit)
            || !letters.contains(where: isVowel)
            || letters.allSatisfy(\.isUppercase)
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        isLatinLetter(character) || isDigit(character) || apostrophes.contains(character)
    }

    private static func isLatinLetter(_ character: Character) -> Bool {
        character.isLetter && character.unicodeScalars.first.map(isLatin) == true
    }

    private static func isDigit(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.generalCategory == .decimalNumber
    }

    private static func isVowel(_ letter: Character) -> Bool {
        let lowered = String(letter).lowercased()
        if let first = lowered.first, vowels.contains(first) { return true }
        // An accented vowel is a vowel, so look at the letter without its diacritics.
        return lowered.folding(options: .diacriticInsensitive, locale: nil).first.map(vowels.contains) ?? false
    }

    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y", "æ", "œ", "ø", "ı"]
    private static let apostrophes: Set<Character> = ["'", "’"]

    /// Letters of the Latin script: Basic Latin, the ordinal indicators ª and º, Latin-1, Latin
    /// Extended-A and -B, and Latin Extended Additional.
    private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xAA, 0xBA, 0xC0...0x24F, 0x1E00...0x1EFF: true
        default: false
        }
    }

    /// The script of Hindi: Devanagari and Devanagari Extended.
    private static func isDevanagari(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x900...0x97F, 0xA8E0...0xA8FF: true
        default: false
        }
    }

    /// Punctuation that's a pause or nothing, never a word: the marks of a sentence.
    private static let pauseMarks: Set<Character> = [
        ".", ",", ";", ":", "!", "?", "¿", "¡", "'", "\"", "‘", "’", "“", "”", "«", "»",
        "(", ")", "[", "]", "{", "}", "-", "–", "—", "…", "।",
    ]

    /// Splits `text` into pieces of at most `limit` weight, to be spoken in order.
    ///
    /// Text within the limit, the normal case, comes back unchanged as one piece. Longer
    /// text breaks after the last `,`, `;` or `:` that fits, which keeps the mark, and so
    /// the pause, with the piece before it. Failing that, it breaks at the last space that
    /// fits, and failing that, inside a word that's heavier than `limit`. Pieces are
    /// trimmed, so none is empty. A mark counts only before whitespace, so "10:30" and
    /// "1,000" stay whole. A single character heavier than `limit` is a piece of its own.
    static func pieces(of text: String, limit: Int = maxPieceWeight) -> [String] {
        precondition(limit > 0, "a piece needs room for at least one character")
        let characters = Array(text)
        // prefix[i] is the weight of the first i characters.
        var prefix = [0]
        for weight in Self.weights(of: characters) { prefix.append(prefix[prefix.count - 1] + weight) }
        guard prefix[characters.count] > limit else { return [text] }

        var pieces: [String] = []
        var start = 0
        while true {
            while start < characters.count, characters[start].isWhitespace { start += 1 }
            guard start < characters.count else { return pieces }
            let end = prefix[characters.count] - prefix[start] <= limit
                ? characters.count
                : breakPoint(in: characters, prefix: prefix, from: start, limit: limit)
            var last = end
            while characters[last - 1].isWhitespace { last -= 1 }
            pieces.append(String(characters[start..<last]))
            start = end
        }
    }

    /// Where the piece that begins at `start` ends, when more than `limit` weight remains.
    private static func breakPoint(in characters: [Character], prefix: [Int], from start: Int, limit: Int) -> Int {
        // The farthest end that fits. A character that's heavier than `limit` still gets
        // a piece to itself.
        var fit = start + 1
        while fit < characters.count, prefix[fit + 1] - prefix[start] <= limit { fit += 1 }
        guard fit < characters.count else { return characters.count }
        // A piece that fills the limit is fine, so the whitespace it breaks at can be the
        // one right after it.
        let candidates = (start + 1)...fit
        let clause = candidates.last { characters[$0].isWhitespace && clauseMarks.contains(characters[$0 - 1]) }
        return clause ?? candidates.last { characters[$0].isWhitespace } ?? fit
    }

    private static let clauseMarks: Set<Character> = [",", ";", ":"]
}
