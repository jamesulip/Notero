import Foundation
import XCTest
@testable import TranscriberCore

final class TimelinePropertyTests: XCTestCase {
    func testForceThenFlushPreservesEveryWordEvenWhenEndTimesGoBackwards() {
        // Forcing through 80 used to turn [A 0..100, B 50..80] into B B.
        for firstEnd in stride(from: 50, through: 150, by: 10) {
            for secondEnd in stride(from: 50, through: 150, by: 10) {
                let tokens = [Token(text: "A", startMs: 0, endMs: firstEnd),
                              Token(text: "B", startMs: 50, endMs: secondEnd)]
                for cut in stride(from: 40, through: 160, by: 10) {
                    let policy = LocalAgreement()
                    policy.insert(tokens)
                    let emitted = policy.forceCommit(before: cut)
                    XCTAssertEqual(emitted.map(\.text), tokens.prefix { $0.endMs <= cut }.map(\.text))
                    XCTAssertTrue(policy.forceCommit(before: cut).isEmpty)
                    XCTAssertEqual((emitted + policy.flush()).map(\.text), ["A", "B"])
                }
            }
        }
    }

    func testOverlappingUnsortedSpansMatchAllPairsWithStableTieBreaks() {
        var rng = SplitMix64(seed: 0xb35ad60)
        func makeSpans(_ count: Int) -> [SpeakerSpan] {
            (0..<count).map { _ in
                let start = Int.random(in: 0...30, using: &rng) * 100
                let length = Int.random(in: 0...12, using: &rng) * 100
                return SpeakerSpan(speakerId: "S\(rng.next() % 4)", startMs: start, endMs: start + length)
            }
        }
        for n in 1...60 {
            let old = makeSpans(n), spans = makeSpans(n)
            let rows = old.enumerated().map { i, span in
                Segment(index: i, startMs: span.startMs, endMs: span.endMs, text: "word")
            }
            var expected: [String: [String: Int]] = [:]
            for row in SegmentMerger.attribute(rows, to: spans) {
                var scores: [String: Int] = [:]
                for other in spans {
                    let ms = min(row.endMs, other.endMs) - max(row.startMs, other.startMs)
                    if ms > 0 { scores[other.speakerId, default: 0] += ms }
                }
                let owner = old[row.index].speakerId
                for (label, ms) in scores { expected[owner, default: [:]][label, default: 0] += ms }
                let best = scores.values.max() ?? 0
                let share = Double(best) / Double(max(1, row.durationMs))
                let label = share < 0.34 ? nil : scores.keys.filter { scores[$0] == best }.min()
                XCTAssertEqual(row.speakerId, label)
                XCTAssertEqual(SegmentMerger.dominantSpeaker(
                    startMs: row.startMs, endMs: row.endMs, spans: spans, minShare: 0.34
                )?.speakerId, label)
            }
            XCTAssertEqual(SpeakerMatching.overlaps(old: old, new: spans), expected)
        }
    }

    func testEchoIndexMatchesFullScanAndStableLaneOrder() {
        for time in [Int.min, 0, Int.max] {
            let row = Segment(index: 0, startMs: time, endMs: time, text: "word")
            let merged = LaneTranscript.merge([.init(lane: .room, segments: [row]),
                                               .init(lane: .remote, segments: [row])])
            XCTAssertEqual(merged.segments.map(\.speakerId), ["remote"])
        }
        var rng = SplitMix64(seed: 0xce011cb)
        func makeLane() -> [Segment] {
            (0..<20).map { i in
                let start = Int.random(in: 0...80, using: &rng) * 500
                let duration = Int.random(in: 0...10, using: &rng) * 500
                return Segment(index: i, startMs: start, endMs: start + duration,
                               text: ["yes yes", "no", "YES!", "…"][i % 4])
            }
        }
        for _ in 0..<80 {
            let remote = makeLane(), room = makeLane()
            let survivors = room.filter { !LaneTranscript.isEcho($0, of: remote) }
            let result = LaneTranscript.merge([.init(lane: .room, segments: room),
                                               .init(lane: .remote, segments: remote)])
            let expected = (survivors + remote).sorted { $0.startMs < $1.startMs }
            XCTAssertEqual(result.segments.map(\.id), expected.map(\.id))
            XCTAssertEqual(result.segments.map(\.index), Array(expected.indices))
        }
    }

    func testRaggedRingRetainsExactBytesAndPreviousSnapshots() {
        var rng = SplitMix64(seed: 0xbb54b83)
        for ms in [0, 1, 16, 120] {
            let ring = RingBuffer(contextMs: ms, preRollMs: ms / 2)
            var audio = Data()
            var start = 0
            var snapshot = ring.window()
            var oldStart = start, oldEnd = audio.count
            for i in 0..<400 {
                let chunk = Data(repeating: UInt8(truncatingIfNeeded: i),
                                 count: Int.random(in: 0...1100, using: &rng))
                audio.append(chunk)
                ring.push(chunk)
                start = max(start, audio.count - ring.capacityBytes)
                if i.isMultiple(of: 9) {
                    let cut = Int.random(in: 0...ring.totalMs + 100, using: &rng)
                    ring.trim(to: cut)
                    start = max(start, min(audio.count, Audio.msToBytes(max(0, cut - ring.preRollMs))))
                }
                XCTAssertEqual(ring.totalMs, Audio.bytesToMs(audio.count))
                XCTAssertEqual(ring.windowStartMs, Audio.bytesToMs(start))
                if i.isMultiple(of: 13) || i == 399 {
                    XCTAssertEqual(snapshot.pcm, audio[oldStart..<oldEnd])
                    snapshot = ring.window()
                    oldStart = start
                    oldEnd = audio.count
                    XCTAssertEqual(snapshot.pcm.startIndex, 0)
                    XCTAssertEqual(snapshot.pcm, audio[start...])
                    XCTAssertEqual(snapshot.startMs, ring.windowStartMs)
                }
            }
        }
    }

    func testRaggedPCMMatchesWholeFloatFramesIncludingPartialTailAndReset() {
        var rng = SplitMix64(seed: 0x12345)
        let input = (0..<(13 * 512 + 511)).map { i -> Int16 in
            i / 512 % 3 == 0 ? 0 : Int16.random(in: .min ... .max, using: &rng)
        }
        let bytes = input.map(\.littleEndian).withUnsafeBytes { Data($0) }
        let expected = EnergyVoiceActivity().push(input.map { Float($0) / 32768 })
        for step in [1, 7, 511, 1023, 1024, 1025, 3901] {
            let vad = EnergyVoiceActivity()
            for i in stride(from: 0, to: bytes.count, by: step) {
                vad.push(bytes[i..<min(i + step, bytes.count)])
                XCTAssertEqual(vad.current.frames, min(i + step, bytes.count) / 1024)
            }
            XCTAssertEqual(vad.current, expected)
            vad.reset()
            XCTAssertEqual(vad.push(Data(count: 2)), VadState())
        }
    }

    func testCorrectedWordErrorRateMatchesFullAlignmentIncludingEmptySides() {
        // The CLI used to trap on an empty decode (FINDINGS 9). Exercise empty
        // remainders too, including edits that consume only one side.
        let inputs = (1..<64).map { value in
            String(value, radix: 2).dropFirst().map(String.init)
        }
        for ref in inputs {
            for hyp in inputs {
                let errors = Alignment.counts(reference: ref, hypothesis: hyp).errors
                let expected = ref.isEmpty ? (hyp.isEmpty ? 0.0 : 1.0) : Double(errors) / Double(ref.count)
                let score = WordErrorRate.score(reference: ref.joined(separator: " "),
                                                hypothesis: hyp.joined(separator: " "))
                XCTAssertEqual(score, expected)
            }
        }
    }

    func testUnicodeSnippetAlwaysRetainsFirstMatchAndNeverHighlightsEllipses() {
        // A hit cut just before its last character must not borrow the ellipsis.
        for context in 25...48 {
            let text = "target" + String(repeating: "x", count: context - 1) + "yz other"
            let matches = TextSearch.matchAll(["target", "yz"], in: text)!
            let result = TextSearch.snippet(text, matches: matches, context: context)
            XCTAssertEqual(result.highlights.map { String(result.text[$0]) }, ["target"])
        }
        for term in ["mañana", "man\u{303}ana", "👩🏽‍💻", "フィリピン", "banana"] {
            let text = String(repeating: "ab \(term) c ", count: 20)
            let ranges = TextSearch.ranges(of: term, in: text)
            for context in 0...48 {
                let result = TextSearch.snippet(text, matches: Array(ranges.dropFirst(4)), context: context)
                XCTAssertFalse(result.highlights.isEmpty)
                for hit in result.highlights { XCTAssertEqual(String(result.text[hit]), term) }
            }
        }
    }
}
