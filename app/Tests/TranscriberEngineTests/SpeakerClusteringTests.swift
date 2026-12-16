import XCTest
import TranscriberCore
@testable import TranscriberEngine

/// The turn-clustering policy, on synthetic unit vectors.
///
/// The real embeddings come from a CoreML model that needs 200 MB of weights
/// and an audio file; the decisions made over them do not, and the decisions
/// are what went wrong in the six-person room that came back as fourteen.
final class SpeakerClusteringTests: XCTestCase {

    func testDiarizationWindowsSkipOnlyLongSilence() {
        let windows = SpeakerEngine.processingWindows(
            durationMs: 90_000,
            speechRegions: [
                SpeechRegion(startMs: 5_000, endMs: 10_000),
                SpeechRegion(startMs: 14_000, endMs: 20_000),
                SpeechRegion(startMs: 50_000, endMs: 60_000),
            ]
        )

        XCTAssertEqual(windows, [
            SpeechRegion(startMs: 4_000, endMs: 21_000),
            SpeechRegion(startMs: 49_000, endMs: 61_000),
        ])
    }

    func testDiarizationWindowsStayUnderTheMemoryCap() {
        let windows = SpeakerEngine.processingWindows(
            durationMs: 1_500_000,
            speechRegions: [SpeechRegion(startMs: 0, endMs: 1_500_000)]
        )
        XCTAssertEqual(windows.map(\.durationMs), [600_000, 600_000, 300_000])
    }

    func testDiarizationWithoutVADFallsBackToTheWholeSource() {
        let windows = SpeakerEngine.processingWindows(
            durationMs: 700_000, speechRegions: nil
        )
        XCTAssertEqual(windows, [
            SpeechRegion(startMs: 0, endMs: 600_000),
            SpeechRegion(startMs: 600_000, endMs: 700_000),
        ])
    }

    func testDiarizationKeepsShortTailsAcrossTenMinuteBoundaries() {
        // The engine skips windows no longer than one second. A split must
        // never leave the last reply in a window that will be skipped.
        for count in 1...3 {
            for tail in [0, 1, 599, 600, 999, 1_000, 1_001, 10_000] {
                let end = count * 600_000 + tail
                let windows = SpeakerEngine.processingWindows(durationMs: end, speechRegions: nil)
                XCTAssertEqual(windows.first?.startMs, 0)
                XCTAssertEqual(windows.last?.endMs, end)
                for window in windows {
                    XCTAssertGreaterThan(window.durationMs, 1_000)
                    XCTAssertLessThanOrEqual(window.durationMs, 600_000)
                    XCTAssertEqual(window.startMs % 10_000, 0)
                }
                for (left, right) in zip(windows, windows.dropFirst()) {
                    XCTAssertEqual(left.endMs, right.startMs)
                }
            }
        }
    }

    /// Unit vector along one axis of an 8-dimensional space. Two different axes
    /// are at cosine distance 1.0 -- unmistakably different voices.
    private func axis(_ index: Int) -> [Float] {
        var vector = [Float](repeating: 0, count: 8)
        vector[index] = 1
        return vector
    }

    /// The same axis nudged sideways: a second turn from the same voice.
    private func near(_ index: Int, by amount: Float = 0.2) -> [Float] {
        var vector = axis(index)
        vector[(index + 1) % 8] = amount
        return TurnClusterer.normalized(vector)!
    }

    /// A unit vector in the plane of the first two axes, at an angle from
    /// axis 0. Cosine distance from axis 0 is 1 - cos(angle): 72.5° is the
    /// 0.7 same-speaker threshold, 81.4° the 0.85 consolidation limit.
    private func direction(_ degrees: Double) -> [Float] {
        var vector = [Float](repeating: 0, count: 8)
        vector[0] = Float(cos(degrees * .pi / 180))
        vector[1] = Float(sin(degrees * .pi / 180))
        return vector
    }

    func testDistinctVoicesFoundDistinctClusters() {
        var clusterer = TurnClusterer()
        let a = clusterer.assign(axis(0), durationMs: 5_000)
        let b = clusterer.assign(axis(1), durationMs: 5_000)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(clusterer.clusters.count, 2)
    }

    func testEarlyTurnCanMatchAVoiceDiscoveredLater() {
        var clusterer = TurnClusterer()
        let first = clusterer.assign(direction(0), durationMs: 30_000)
        let early = direction(66)
        XCTAssertEqual(clusterer.assign(early, durationMs: 4_000), first)
        let second = clusterer.assign(direction(82), durationMs: 3_000)
        XCTAssertNotEqual(first, second)
        let profiles = clusterer.clusters
        XCTAssertEqual(clusterer.speaker(for: early), second)
        XCTAssertEqual(clusterer.speaker(for: direction(0)), first)
        XCTAssertEqual(clusterer.clusters, profiles)
    }

    func testFinalMatchUsesSurvivingSpeakersAndBreaksTiesByCreationOrder() {
        var clusterer = TurnClusterer()
        XCTAssertNil(clusterer.speaker(for: axis(0)))
        let first = clusterer.assign(axis(0), durationMs: 6_000)
        let second = clusterer.assign(axis(1), durationMs: 4_000)
        XCTAssertEqual(clusterer.speaker(for: axis(2)), first)
        XCTAssertEqual(clusterer.speaker(for: axis(1)), second)
        _ = clusterer.consolidate(toward: 1, withinDistance: 1.1)
        XCTAssertEqual(clusterer.speaker(for: axis(1)), first)
    }

    func testANearbyTurnJoinsTheExistingCluster() {
        var clusterer = TurnClusterer()
        let first = clusterer.assign(axis(0), durationMs: 5_000)
        let second = clusterer.assign(near(0), durationMs: 5_000)
        XCTAssertEqual(first, second)
        XCTAssertEqual(clusterer.clusters.count, 1)
    }

    func testAShortTurnNeverFoundsACluster() {
        // A two-second "sige" from a genuinely new voice still joins the
        // nearest speaker: a noisy embedding must not invent a person.
        var clusterer = TurnClusterer()
        _ = clusterer.assign(axis(0), durationMs: 5_000)
        let short = clusterer.assign(axis(1), durationMs: 1_500)
        XCTAssertEqual(short, "T1")
        XCTAssertEqual(clusterer.clusters.count, 1)
    }

    func testConsolidationMergesTheClosestPairTowardTheHeadCount() {
        var clusterer = TurnClusterer()
        for index in 0..<6 { _ = clusterer.assign(axis(index), durationMs: 20_000) }
        // A seventh cluster that is really speaker 3 heard badly: just past the
        // same-speaker threshold (distance ~0.76), but not far.
        var wobble = axis(3)
        wobble[7] = 4
        let seventh = clusterer.assign(TurnClusterer.normalized(wobble)!, durationMs: 3_000)
        XCTAssertEqual(clusterer.clusters.count, 7, "it did found a cluster")

        let aliases = clusterer.consolidate(toward: 6, withinDistance: 0.85)

        XCTAssertEqual(clusterer.clusters.count, 6)
        XCTAssertEqual(aliases[seventh], "T4", "folded into speaker 3's cluster, the heavier one")
    }

    func testConsolidationStopsAtVoicesThatAreClearlyDifferent() {
        // Six orthogonal voices and a head-count of four: nothing is within
        // reach, so nothing merges. The count is a target, not a cap.
        var clusterer = TurnClusterer()
        for index in 0..<6 { _ = clusterer.assign(axis(index), durationMs: 20_000) }

        let aliases = clusterer.consolidate(toward: 4, withinDistance: 0.85)

        XCTAssertTrue(aliases.isEmpty)
        XCTAssertEqual(clusterer.clusters.count, 6)
    }

    func testConsolidationResolvesChainsOfMerges() {
        // Three clusters in a line: A at 0°, B at 76° (0.76 from A), C at
        // 149.5° (0.72 from B, far from A). B-C is the closest pair, so B
        // absorbs the light C first; B barely moves, A then absorbs B. C's
        // alias must point at A, the survivor -- not at the retired B.
        var clusterer = TurnClusterer()
        let a = clusterer.assign(direction(0), durationMs: 50_000)
        let b = clusterer.assign(direction(76), durationMs: 40_000)
        let c = clusterer.assign(direction(149.5), durationMs: 2_500)
        XCTAssertEqual(clusterer.clusters.count, 3)

        let aliases = clusterer.consolidate(toward: 1, withinDistance: 0.85)

        XCTAssertEqual(clusterer.clusters.count, 1)
        XCTAssertEqual(aliases[b], a)
        XCTAssertEqual(aliases[c], a, "resolved through the chain, not left at \(b)")
    }

    func testNoTargetMeansNoConsolidation() {
        var clusterer = TurnClusterer()
        _ = clusterer.assign(axis(0), durationMs: 5_000)
        _ = clusterer.assign(near(0, by: 4), durationMs: 5_000)
        XCTAssertTrue(clusterer.consolidate(toward: 0, withinDistance: 0.85).isEmpty)
        XCTAssertEqual(clusterer.clusters.count, 2)
    }

    // MARK: - Joining spans

    private func span(_ id: String, _ start: Int, _ end: Int) -> SpeakerSpan {
        SpeakerSpan(speakerId: id, startMs: start, endMs: end)
    }

    // MARK: - Overlapping turns

    private func recover(_ turns: [SpeakerSpan], voices: [Int], missing: Int? = nil,
                         clusterCount: Int = 2) throws -> [SpeakerSpan] {
        var clusterer = TurnClusterer()
        for i in 0..<clusterCount {
            _ = clusterer.assign(axis(i), durationMs: 5_000)
        }
        var vectors: [UUID: [Float]] = [:]
        var placed = turns
        for i in turns.indices {
            if i != missing { vectors[turns[i].id] = axis(voices[i]) }
            placed[i].speakerId = "T" + String(voices[i] + 1)
        }
        try SpeakerEngine.restoreOverlap(in: &placed, original: turns,
                                         embeddings: vectors, clusterer: clusterer)
        return placed
    }

    func testOverlapRecoveryOnlyChangesTheIntersection() throws {
        for start in [0, 1, 500, 1_750, 1_751, 2_000, 2_001] {
            for length in [600, 1_500, 3_000] {
                let turns = [span("A", 0, 2_000), span("B", start, start + length),
                             span("B", 6_000, 10_000)]
                let result = try recover(turns, voices: [0, 0, 1])
                XCTAssertEqual(result.map(\.id), turns.map(\.id))
                let end = min(2_000, start + length)
                let split = end - start >= 250
                XCTAssertEqual(result[0].endMs, split ? max(2_000, start + length) : 2_000)
                XCTAssertEqual(result[1].startMs, start)
                XCTAssertEqual(result[1].endMs, split ? end : start + length)
                XCTAssertEqual(result[1].speakerId, split ? "T2" : "T1")
                XCTAssertEqual(result.map(\.durationMs).reduce(0, +), turns.map(\.durationMs).reduce(0, +))
            }
        }
    }

    func testOverlapRecoveryRequiresTwoKnownVoicesAndTwoEmbeddings() throws {
        let turns = [span("A", 0, 4_000), span("B", 1_000, 2_000), span("B", 5_000, 8_000)]
        let silent = try recover(turns, voices: [0, 0, 0])
        XCTAssertEqual(silent.map(\.speakerId), ["T1", "T1", "T1"])
        for index in [0, 1] {
            let missing = try recover(turns, voices: [0, 0, 1], missing: index)
            XCTAssertEqual(missing.map(\.speakerId), ["T1", "T1", "T2"])
        }
        var duplicate = turns
        duplicate[1].speakerId = "A"
        XCTAssertEqual(try recover(duplicate, voices: [0, 0, 1]).map(\.speakerId), ["T1", "T1", "T2"])
        XCTAssertEqual(try recover(turns, voices: [0, 1, 1]).map(\.speakerId), ["T1", "T2", "T2"])
    }

    func testOverlapRecoveryKeepsOriginalBoundariesForChainedConflicts() throws {
        let turns = [span("A", 0, 2_000), span("B", 1_000, 4_000),
                     span("A", 3_000, 5_000), span("C", 6_000, 9_000)]
        // T2 exists in the clusterer but has no turn. Only T3 is supported.
        let result = try recover(turns, voices: [0, 0, 0, 2], clusterCount: 3)
        XCTAssertEqual(result.map(\.speakerId), ["T1", "T3", "T3", "T3"])
        XCTAssertEqual(result.map(\.endMs), [5_000, 2_000, 4_000, 9_000])
    }

    func testThreeSimultaneousTurnsAreLeftAlone() throws {
        let turns = [span("A", 0, 3_000), span("B", 500, 2_000),
                     span("C", 1_000, 1_500), span("B", 4_000, 6_000)]
        let result = try recover(turns, voices: [0, 0, 0, 1])
        XCTAssertEqual(result.map(\.speakerId), ["T1", "T1", "T1", "T2"])
        XCTAssertEqual(result.map(\.endMs), turns.map(\.endMs))
    }

    func testFailedEmbeddingFollowsConsensusWithoutChangingTimingOrIdentity() {
        let spans = [span("1", 0, 650), span("2", 670, 3_000), span("1", 3_000, 6_000)]
        let labels = [spans[1].id: "T1", spans[2].id: "T2"]
        let result = SpeakerEngine.relabel(spans, labels: labels)
        XCTAssertEqual(result.map(\.speakerId), ["T2", "T1", "T2"])
        for (original, updated) in zip(spans, result) {
            var restored = updated
            restored.speakerId = original.speakerId
            XCTAssertEqual(restored, original)
        }
    }

    func testUnplacedVoiceIsNotGuessedFromAnAdjacentOrSplitSpeaker() {
        let spans = [span("1", 0, 3_000), span("1", 3_100, 3_800),
                     span("1", 4_000, 8_000), span("2", 8_100, 8_800)]
        let labels = [spans[0].id: "T1", spans[2].id: "T2"]
        let split = SpeakerEngine.relabel(spans, labels: labels)
        XCTAssertEqual(split.map(\.speakerId), ["T1", "1", "T2", "2"])
        let consolidated = SpeakerEngine.relabel(spans, labels: [spans[0].id: "T1", spans[2].id: "T1"])
        XCTAssertEqual(consolidated.map(\.speakerId), ["T1", "T1", "T1", "2"])
        XCTAssertEqual(SpeakerEngine.relabel(spans, labels: [:]), spans)
    }

    func testSameSpeakerSpansWithinTheGapAreJoinedAndOthersAreNot() {
        let spans = [span("A", 0, 1_000), span("A", 1_200, 2_000), span("A", 2_500, 3_000),
                     span("B", 3_100, 4_000), span("A", 4_200, 5_000)]
        let joined = SpeakerEngine.join(spans, gapMs: 250)
        XCTAssertEqual(joined.map(\.speakerId), ["A", "A", "B", "A"])
        XCTAssertEqual(joined[0].startMs, 0)
        XCTAssertEqual(joined[0].endMs, 2_000, "200 ms apart is within 250")
        XCTAssertEqual(joined[1].startMs, 2_500, "500 ms apart is not")
    }

    func testAGapOfZeroJoinsOnlyTouchingSpansAndNothingJoinsAcrossAnotherSpeaker() {
        let spans = [span("A", 0, 1_000), span("A", 1_000, 2_000), span("B", 2_000, 3_000),
                     span("A", 3_000, 4_000)]
        XCTAssertEqual(SpeakerEngine.join(spans, gapMs: 0).map { [$0.startMs, $0.endMs] },
                       [[0, 2_000], [2_000, 3_000], [3_000, 4_000]])
    }

    func testJoiningKeepsTheLongerEndWhenASpanIsInsideAnother() {
        let spans = [span("A", 0, 5_000), span("A", 1_000, 2_000)]
        XCTAssertEqual(SpeakerEngine.join(spans, gapMs: 0).map { [$0.startMs, $0.endMs] }, [[0, 5_000]])
    }

    func testShippingTuningRecordsEveryNumberTheEngineRunsOn() {
        let tuning = SpeakerEngine.Tuning.shipping
        XCTAssertEqual(tuning.mergeGapMs, 250)
        XCTAssertEqual(tuning.minSpanMs, 120)
        XCTAssertEqual(tuning.firstPassMinSpeechSeconds, 0.6)
        XCTAssertEqual(tuning.fastFirstPassMinSpeechSeconds, 1.0)
        XCTAssertEqual(tuning.sameSpeakerDistance, 0.7)
        XCTAssertEqual(tuning.consolidationDistance, 0.85)
        XCTAssertEqual(tuning.foundingTurnMs, 2_000)
        XCTAssertEqual(tuning.finalMergeGapMs, 0, "off: the engine did not join after clustering")
    }

    func testEachModeReadsItsOwnFirstPassMinimum() {
        var tuning = SpeakerEngine.Tuning.shipping
        tuning.firstPassMinSpeechSeconds = 0.8
        tuning.fastFirstPassMinSpeechSeconds = 0.9
        XCTAssertEqual(tuning.firstPassMinSpeechSeconds(for: .accurate), 0.8)
        XCTAssertEqual(tuning.firstPassMinSpeechSeconds(for: .fast), 0.9,
                       "fast has no second pass and must not inherit accurate's minimum")
    }
}
