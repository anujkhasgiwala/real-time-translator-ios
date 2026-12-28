import Testing
@testable import TranslatorCore

@Suite struct NameHarvesterTests {
    @Test func aNameKeptInBothLinesIsFound() {
        #expect(NameHarvester.names(source: "Mateo vino con Rosa ayer.", target: "Mateo came with Rosa yesterday.") == ["Mateo", "Rosa"])
    }

    @Test func aPlaceNameKeepsItsWordsButNotItsArticle() {
        #expect(NameHarvester.names(
            source: "Vamos a la Taquería El Farolito esta noche.",
            target: "We're going to the Taquería El Farolito tonight."
        ) == ["Taquería El Farolito"])
    }

    @Test func aRunPartlyKeptGivesItsLongestKeptWord() {
        #expect(NameHarvester.names(source: "Doña Paloma llega mañana.", target: "Mrs. Paloma arrives tomorrow.") == ["Paloma"])
    }

    @Test func translatedWordsAndSentenceStartsAreNotNames() {
        #expect(NameHarvester.names(source: "Hola, ¿cómo estás?", target: "Hello, how are you?").isEmpty)
        #expect(NameHarvester.names(source: "No, gracias.", target: "No, thanks.").isEmpty)
        #expect(NameHarvester.names(source: "¡OK, VAMOS!", target: "OK, LET'S GO!").isEmpty)
    }

    @Test func lowercaseOrUnlatinAnswersFindNothing() {
        #expect(NameHarvester.names(source: "mateo vino", target: "mateo came").isEmpty)
        #expect(NameHarvester.names(source: "Mateo came.", target: "マテオが来た。").isEmpty)
    }

    @Test func heardNamesKeepTheNewestUpToTheLimit() {
        var heard = HeardNames(limit: 2)
        let first = heard.add(["Mateo"])
        let again = heard.add(["Mateo"])
        #expect(first)
        #expect(!again)
        heard.add(["Rosa", "Lucía"])
        #expect(heard.names == ["Rosa", "Lucía"])
        heard.add(["Rosa"])
        #expect(heard.names == ["Lucía", "Rosa"])
    }
}
