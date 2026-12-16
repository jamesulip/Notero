// Standalone macOS microbenchmarks. From the repository root using bash or zsh:
// d=$(mktemp -d)
// swiftc -O -whole-module-optimization -package-name Notero -emit-object -emit-module -module-name TranscriberCore app/Sources/TranscriberCore/{,Evaluation/}*.swift -emit-module-path "$d/TranscriberCore.swiftmodule" -o "$d/Core.o"
// swiftc -O -I "$d" "$d/Core.o" app/Sources/TranscriberEngine/{Protocols,AudioCache,DiskSpace,PCM,WaveformAnalyzer,SpeakerClustering}.swift bench/audio.swift -o "$d/audio"
// "$d/audio"
// On 05c27e6, replace PCM.swift in the compile command with "$d/PCM.swift" made by
// { echo 'import Foundation'; sed -n '/^public enum PCM/,$p' app/Sources/TranscriberEngine/WhisperEngine.swift; } > "$d/PCM.swift"
import Foundation
import TranscriberCore

@main
enum AudioBench {
    static func measure<T: Equatable>(_ name: String, _ body: () -> T) {
        let expected = body()
        let times = (0..<7).map { _ in
            let start = DispatchTime.now().uptimeNanoseconds
            let value = body()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            precondition(value == expected)
            return Double(elapsed) / 1e6
        }
        print(name, String(format: "%.3f ms", times.sorted()[3]))
    }

    static func main() throws {
        let samples = (0..<(30 * Audio.sampleRate)).map { Float($0 % 4000 - 2000) / 1700 }
        let pcm = PCM.data(from: samples)
        measure("Encode 30s") { PCM.data(from: samples) }
        measure("Decode 30s") { PCM.floats(from: pcm) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try WavWriter(url: file)
        for _ in 0..<60 { writer.write(pcm) }
        writer.close()
        let source = try MappedPCM(contentsOf: file)
        precondition(source.sampleCount == 60 * samples.count)
        precondition(source.floats(0..<samples.count) == PCM.floats(from: pcm))
        measure("Mapped waveform 30 min") { WaveformAnalyzer.envelope(of: source) }
        let voices = (0..<12).map { i -> [Float] in
            var v = Array(repeating: Float(0), count: 256)
            v[i] = 1
            return v
        }
        measure("Assign 12k turns, 12 voices") {
            var clusterer = TurnClusterer()
            for i in 0..<12_000 { _ = clusterer.assign(voices[i % voices.count], durationMs: 3_000) }
            return clusterer.clusters
        }
    }
}
