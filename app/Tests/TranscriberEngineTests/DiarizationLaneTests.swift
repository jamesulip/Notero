import XCTest
import TranscriberCore
@testable import TranscriberEngine

/// Optional integration check with two different CEnTaCS narrators. See
/// eval/DIARIZATION-REAL.md for the input files and local model directory.
final class DiarizationLaneTests: XCTestCase {
    @MainActor
    func testFastModeStartsEachLaneWithAnEmptySpeakerDatabase() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let models = env["NOTERO_DIARIZATION_MODELS"],
              let audio = env["NOTERO_CENTACS_AUDIO"] else {
            throw XCTSkip("Requires offline speaker models and two real CEnTaCS recordings")
        }
        let engine = SpeakerEngine(modelsDirectory: URL(fileURLWithPath: models))
        try await engine.prepare(progress: nil)
        for name in ["SR_1M20.wav", "SR_3F21.wav"] {
            let input = URL(fileURLWithPath: audio).appendingPathComponent(name)
            let cached = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: cached) }
            _ = try await AudioCache.build(from: input, to: cached)
            let source = try MappedPCM(contentsOf: cached)
            let spans = try await engine.diarize(source, mode: .fast, progress: nil)
            // Inspect the raw ID before normalization can hide a carried voice.
            XCTAssertEqual(spans.first?.speakerId, "1", name)
        }
        await engine.unload()
    }
}
