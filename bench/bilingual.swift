// Run on real, independently transcribed recordings. See eval/BILINGUAL.md.
import CryptoKit
import Foundation
import TranscriberCore
import TranscriberEngine

/// Counts consecutive requests with identical PCM. Lead-ins and widened
/// windows break a streak, so this is not a count of encoder cache hits.
private actor CallMeter: SpeechRecognizing {
    let base: any SpeechRecognizing
    private var previous: [Float] = []
    private(set) var calls = 0
    private(set) var repeats = 0
    private(set) var repeatMs = 0

    init(_ base: any SpeechRecognizing) { self.base = base }

    var loadedModel: String? { get async { await base.loadedModel } }
    func load(model: String, progress: ProgressReport?) async throws {
        try await base.load(model: model, progress: progress)
    }
    func unload() async { await base.unload() }

    func transcribe(_ request: ASRRequest) async throws -> ASROutput {
        let repeated = previous == request.samples
        previous = request.samples
        calls += 1
        let output = try await base.transcribe(request)
        if repeated {
            repeats += 1
            repeatMs += output.inferMs
        }
        return output
    }
}

@main
enum BilingualBench {
    static func main() async throws {
        let args = CommandLine.arguments
        let candidateOnly = args.count == 4 && args.last == "--candidate-only"
        let speed = args.count == 5 && args[3] == "--speed" && ["tl", "tl-en"].contains(args[4])
        guard args.count == 3 || candidateOnly || speed else {
            fatalError("Usage: bilingual MODELS MANIFEST.tsv [--candidate-only | --speed tl|tl-en]")
        }
        let models = URL(fileURLWithPath: CommandLine.arguments[1])
        let manifest = URL(fileURLWithPath: CommandLine.arguments[2])
        let lines = try String(contentsOf: manifest, encoding: .utf8).split(separator: "\n")
        let host = EngineHost(modelsDirectory: models)
        try await host.loadModel(ModelCatalogue.defaultModel)
        try await host.prepareVAD()
        FileHandle.standardError.write(Data("VAD: \(await host.vadBackendName)\n".utf8))
        let vad = await host.voiceActivity
        let asr = await host.recognizer
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: cache) }

        if speed {
            print("set\tid\tmode\taudio_ms\tdecode_ms\twords\terrors\tdropped\twindows\tcalls\trepeats\trepeat_ms\ttokens\tdigest\troutes")
        } else {
            print("set\tid\tmode\taudio_ms\tdecode_ms\twords\tsub\tdel\tins\tdropped\troutes")
        }
        for (i, line) in lines.enumerated() {
            let row = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard row.count == 3 else { throw CocoaError(.fileReadCorruptFile) }
            let audio = manifest.deletingLastPathComponent().appendingPathComponent(row[1])
            let id = audio.deletingPathExtension().lastPathComponent
            let reference = EvaluationReference.plainText(row[2], itemId: id)
            _ = try await AudioCache.build(from: audio, to: cache)
            let source = try MappedPCM(contentsOf: cache)
            await host.resetVAD()
            let regions = try await OfflinePipeline.speechRegions(in: source, using: vad)
            let windows = OfflinePipeline.windows(for: regions, durationMs: source.durationMs)
            var modes = ["tl", LanguageCatalogue.tagalogEnglish]
            if row[0] == "en_us" { modes.append("en") }
            if candidateOnly { modes = [LanguageCatalogue.tagalogEnglish] }
            if speed { modes = [args[4]] }
            // Rotate which mode runs first to spread any warm-up cost.
            for j in modes.indices {
                let mode = modes[(i + j) % modes.count]
                let meter = CallMeter(asr)
                let recognizer: any SpeechRecognizing = speed ? meter : asr
                let start = DispatchTime.now().uptimeNanoseconds
                let result = try await OfflinePipeline.transcribe(
                    source: source, windows: windows, using: recognizer, language: mode, prompt: nil)
                let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                if mode == LanguageCatalogue.tagalogEnglish {
                    precondition(result.detectedLanguage == mode)
                    precondition(result.windowLanguages.allSatisfy { $0 == "en" || $0 == "tl" })
                }
                let segments = SegmentMerger.segments(from: result.tokens, spans: [])
                let text = segments.map(\.displayText).joined(separator: " ")
                let hypothesis = EvaluationHypothesis(text: text)
                let counts = Evaluator.score(reference: reference, hypothesis: hypothesis, config: .default).words
                let routes = result.windowLanguages.map { $0 ?? "?" }.joined(separator: ",")
                var columns = [row[0], id, mode, String(source.durationMs), String(elapsed)]
                if speed {
                    let errors = counts.substitutions + counts.deletions + counts.insertions
                    let numbers = [row[2] == "-" ? 0 : counts.referenceLength, row[2] == "-" ? 0 : errors,
                                   result.droppedWindows, windows.count, await meter.calls,
                                   await meter.repeats, await meter.repeatMs, result.tokens.count]
                    columns += numbers.map(String.init)
                    columns.append(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined())
                } else {
                    columns += [counts.referenceLength, counts.substitutions, counts.deletions,
                                counts.insertions, result.droppedWindows].map(String.init)
                }
                columns.append(routes)
                print(columns.joined(separator: "\t"))
                fflush(stdout)
            }
            try FileManager.default.removeItem(at: cache)
        }
    }
}
