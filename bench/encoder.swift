// Compare repeated front-end passes on unmodified speech. See eval/ASR-SPEED.md.
import CoreML
import CryptoKit
import Foundation
import TranscriberCore
import TranscriberEngine
import WhisperKit

private final class CountingEncoder: AudioEncoding {
    let base: any AudioEncoding
    var calls = 0
    init(_ base: any AudioEncoding) { self.base = base }
    var embedSize: Int? { base.embedSize }

    func encodeFeatures(_ features: any FeatureExtractorOutputType) async throws -> (any AudioEncoderOutputType)? {
        calls += 1
        return try await base.encodeFeatures(features)
    }
}

@main
enum EncoderBench {
    static func main() async throws {
        guard CommandLine.arguments.count == 3 else {
            fatalError("Usage: encoder MODELS MANIFEST.tsv")
        }
        let models = URL(fileURLWithPath: CommandLine.arguments[1])
        let manifest = URL(fileURLWithPath: CommandLine.arguments[2])
        let model = ModelCatalogue.defaultModel
        let folder = ModelCatalogue.directory(for: model, modelsDirectory: models)
        let kit = try await WhisperKit(WhisperKitConfig(
            model: model, downloadBase: models, modelFolder: folder.path,
            verbose: false, prewarm: true, load: true, download: false
        ))
        let meter = CountingEncoder(kit.audioEncoder)
        let candidate = WindowEncoder(meter)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: cache) }
        let lines = try String(contentsOf: manifest, encoding: .utf8).split(separator: "\n")
        print("id\tmode\tms\tcalls\toutput")
        for (i, line) in lines.enumerated() {
            let row = line.split(separator: "\t", maxSplits: 2)
            guard row.count == 3 else { throw CocoaError(.fileReadCorruptFile) }
            let audio = manifest.deletingLastPathComponent().appendingPathComponent(String(row[1]))
            let id = audio.deletingPathExtension().lastPathComponent
            _ = try await AudioCache.build(from: audio, to: cache)
            let source = try MappedPCM(contentsOf: cache)
            let samples = source.floats(0..<min(28 * Audio.sampleRate, source.sampleCount))

            func pass(_ encoder: any AudioEncoding) async throws -> MLMultiArray {
                guard let length = kit.featureExtractor.windowSamples,
                      let padded = kit.audioProcessor.padOrTrim(fromArray: samples, startAt: 0, toLength: length),
                      let mel = try await kit.featureExtractor.logMelSpectrogram(fromAudio: padded),
                      let output = try await encoder.encodeFeatures(mel) as? MLMultiArray else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return output
            }

            if i == 0 { _ = try await pass(meter) }
            var previous: String?
            for j in 0..<2 {
                let enabled = (i + j) % 2 == 1
                let encoder: any AudioEncoding = enabled ? candidate : meter
                meter.calls = 0
                let start = DispatchTime.now().uptimeNanoseconds
                let (first, second) = try await WindowEncoder.$window.withValue(WindowEncoder.Window()) {
                    let first = try await pass(encoder)
                    let second = try await pass(encoder)
                    return (first, second)
                }
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                let digest = hash(first)
                precondition(digest == hash(second))
                if let previous { precondition(previous == digest) }
                previous = digest
                print("\(id)\t\(enabled ? "new" : "old")\t\(elapsed)\t\(meter.calls)\t\(digest)")
                fflush(stdout)
            }
            try FileManager.default.removeItem(at: cache)
        }
    }

    static func hash(_ tensor: MLMultiArray) -> String {
        tensor.withUnsafeBytes { SHA256.hash(data: Data($0)).map { String(format: "%02x", $0) }.joined() }
    }
}
