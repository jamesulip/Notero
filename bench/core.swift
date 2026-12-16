// Build against either source tree from the repository root. No models or SwiftPM dependencies.
// swiftc -O -package-name Transcriber app/Sources/TranscriberCore/{,Evaluation/}*.swift bench/core.swift -o /tmp/core-bench
import Foundation

@main
enum CoreBench {
    static func measure(_ name: String, _ body: () -> Int) {
        let expected = body()
        let times = (0..<5).map { _ in
            let start = DispatchTime.now().uptimeNanoseconds
            precondition(body() == expected)
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        print(name, String(format: "%.3f ms", times.sorted()[2]), "checksum", expected)
    }

    static func main() {
        let spans = (0..<12_000).map { i in
            SpeakerSpan(speakerId: "S\(i % 4)", startMs: i * 1000, endMs: i * 1000 + 1150)
        }
        let rows = spans.enumerated().map { i, span in
            Segment(index: i, startMs: span.startMs, endMs: span.endMs, text: "good morning")
        }
        measure("attribute 12k rows against 12k spans") {
            SegmentMerger.attribute(rows, to: spans).reduce(0) { $0 + ($1.speakerId == "S2" ? 1 : 0) }
        }
        let room = rows.prefix(5000).map { segment in
            var copy = segment
            copy.text = segment.index.isMultiple(of: 2) ? "good morning" : "hello there"
            return copy
        }
        let lanes = [LaneTranscript.Lane(lane: .room, segments: room),
                     .init(lane: .remote, segments: Array(rows.prefix(room.count)))]
        measure("merge 2 x 5k segments") { LaneTranscript.merge(lanes).segments.count }

        let text = String(repeating: "mañana 🌴 meeting ", count: 4000)
            + String(repeating: "budget agenda ", count: 12)
        let matches = TextSearch.matchAll(["budget", "agenda"], in: text)!
        measure("10 snippets, 24 hits near end") {
            (0..<10).reduce(0) { total, _ in
                total + TextSearch.snippet(text, matches: matches).highlights.count
            }
        }

        let words = (0..<6000).map { "word\($0 % 51)" }
        let original = words.joined(separator: " ")
        var corrected = words
        corrected[3000] = "corrected"
        let reference = corrected.joined(separator: " ")
        measure("6k-word WER, one correction") {
            Int((WordErrorRate.score(reference: reference, hypothesis: original) * 6000).rounded())
        }
        let other = Array(words.reversed()).prefix(2000).joined(separator: " ")
        let first = words.prefix(2000).joined(separator: " ")
        measure("2k-word WER, dense changes") {
            Int((WordErrorRate.score(reference: first, hypothesis: other) * 2000).rounded())
        }

        let chunk = Data(repeating: 42, count: Audio.msToBytes(85))
        measure("20 min ring, 85 ms pushes, 1.53 s reads") {
            let ring = RingBuffer(contextMs: 15_000, preRollMs: 1_500)
            var sum = 0
            for i in 0..<(1_200_000 / 85) {
                ring.push(chunk)
                if i.isMultiple(of: 18) { sum += ring.window().pcm.count }
            }
            return sum + ring.windowStartMs
        }
        measure("20 min energy VAD, 85 ms pushes") {
            let vad = EnergyVoiceActivity()
            for _ in 0..<(1_200_000 / 85) { vad.push(chunk) }
            return vad.current.speechMs
        }
    }
}
