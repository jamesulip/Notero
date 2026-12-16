import XCTest
import TranscriberCore
@testable import TranscriberEngine

final class BilingualTests: XCTestCase {
    func testOptInPreservesExistingChoices() {
        XCTAssertEqual(LanguageCatalogue.defaultLanguage, "tl")
        XCTAssertEqual(LanguageCatalogue.tagalogEnglish, "tl-en")
        XCTAssertEqual(LanguageCatalogue.option("tl-en")?.isAutoDetect, false)
        XCTAssertEqual(LanguageCatalogue.option("auto")?.isAutoDetect, true)
        let ids = LanguageCatalogue.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        for tier in ModelTier.allCases {
            XCTAssertEqual(ModelCatalogue.option(tier.defaultModelId)?.multilingual, true)
        }
    }

    func testOnlyConfidentEnglishChangesTheTagalogDefault() {
        for n in 1...100 {
            let p = log(Float(n) / 100)
            XCTAssertEqual(WhisperEngine.bilingualLanguage(winner: "en", logProbability: p),
                           n >= 90 ? "en" : "tl")
            for winner in ["tl", "id", "ms", "auto", "", "tl-en"] {
                XCTAssertEqual(WhisperEngine.bilingualLanguage(winner: winner, logProbability: p), "tl")
            }
        }
    }

    func testMissingOrInvalidScoresFallBackToTagalog() {
        let invalid: [Float?] = [nil, .nan, .infinity, -.infinity, 0.1]
        for p in invalid {
            XCTAssertEqual(WhisperEngine.bilingualLanguage(winner: "en", logProbability: p), "tl")
        }
    }

    func testEnglishNeedsReliableWordsEvenWhenLanguageDetectionIsConfident() {
        // Observed on CEnTaCS SR_2F20. An English translation scored 0.43
        // despite the language token passing the 0.90 threshold.
        func result(_ confidence: Double?) -> ASROutput {
            ASROutput(tokens: [Token(text: "words", startMs: 0, endMs: 100, confidence: confidence)],
                      audioMs: 100, inferMs: 0, detectedLanguage: "en")
        }
        XCTAssertFalse(WhisperEngine.acceptsEnglish(result(0.43)))
        XCTAssertFalse(WhisperEngine.acceptsEnglish(result(nil)))
        XCTAssertFalse(WhisperEngine.acceptsEnglish(result(0.749)))
        XCTAssertTrue(WhisperEngine.acceptsEnglish(result(0.75)))
        var repeated = result(0.99)
        repeated.quality = DecodeQuality(avgLogProb: -0.1, compressionRatio: 4,
                                         isRepetitive: true, isLowConfidence: false)
        XCTAssertFalse(WhisperEngine.acceptsEnglish(repeated))
    }
}
