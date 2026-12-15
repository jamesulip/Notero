import Foundation
import XCTest
import TranscriberCore
@testable import TranscriberEngine

final class AudioPropertyTests: XCTestCase {
    func testEveryPCMCodeAndUnalignedSlices() {
        var bytes = Data([0])
        var expected: [Float] = []
        for value in Int16.min...Int16.max {
            bytes.append(littleEndian: value)
            expected.append(Float(value) / 32768)
        }
        bytes.append(0) // interrupted halfway through one more sample
        XCTAssertEqual(PCM.floats(from: bytes.dropFirst()), expected)
        XCTAssertEqual(PCM.floats(from: Data()), [])

        let samples = expected + [-2, 2, .infinity, -.infinity, .nan]
        var reference = Data()
        for sample in samples {
            reference.append(littleEndian: Int16(max(-1, min(1, sample)) * 32767))
        }
        XCTAssertEqual(PCM.data(from: samples), reference)
    }

    // ea504a0 and 23fdbb4. After an interrupted capture the physical file
    // bounds what can be read, even if the header says zero or all ones.
    func testTruncatedWAVKeepsExactlyTheCompleteSamples() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WavWriter(url: url)
        let pcm = PCM.data(from: (0..<128).map { Float($0) / 128 })
        writer.write(pcm)
        writer.close()
        var wav = try Data(contentsOf: url)
        for declared in [UInt32(0), UInt32.max, UInt32(pcm.count)] {
            var size = Data()
            size.append(littleEndian: declared)
            wav.replaceSubrange(40..<44, with: size)
            for remaining in stride(from: 2, through: pcm.count, by: 7) {
                try wav.prefix(44 + remaining).write(to: url, options: .atomic)
                let mapped = try MappedPCM(contentsOf: url)
                XCTAssertEqual(mapped.floats(-1..<500), PCM.floats(from: pcm.prefix(remaining)))
            }
        }
    }

    func testEveryInputSampleCanSetAWaveformPeak() {
        for length in 1...24 {
            for impulse in 0..<length {
                var samples = [Float](repeating: 0, count: length)
                samples[impulse] = -0.5
                for buckets in [1, 2, 5, 8, 13, 32] {
                    let peaks = WaveformAnalyzer.envelope(of: ArrayPCM(samples), buckets: buckets)
                    XCTAssertEqual(peaks.count, min(length, buckets))
                    XCTAssertEqual(peaks.reduce(0, +), 1)
                    XCTAssertEqual(peaks.firstIndex(of: 1), ((impulse + 1) * peaks.count - 1) / length)
                }
            }
        }
    }

    func testNonpositiveMeterLimitsProduceNoHistory() {
        for limit in [Int.min, -1, 0] {
            XCTAssertTrue(WaveformAnalyzer.appending(0.5, to: [0.2], limit: limit).isEmpty)
        }
    }

    // 32d1e68 and acd1bc5. The safety margin must not scale with duration.
    func testCoverageIsBoundedAtEveryDuration() {
        for duration in [1, 2_000, 60_000, 7_200_000, 86_400_000, Int.max - 10_000] {
            for delta in [-2_001, -2_000, -1, 0, 1, 2_000, 2_001, 5_000] where duration + delta >= 0 {
                let copy = duration + delta
                XCTAssertEqual(WorkingCopyPolicy.archiveCovers(archiveMs: duration, workingCopyMs: copy),
                               delta <= 2_000)
                XCTAssertEqual(WorkingCopyPolicy.isTruncated(workingCopyMs: copy, archiveMs: duration),
                               delta < -2_000)
            }
        }
        for unavailable in [nil, 0, -1] as [Int?] {
            XCTAssertFalse(WorkingCopyPolicy.archiveCovers(archiveMs: unavailable, workingCopyMs: 1))
        }
        XCTAssertTrue(WorkingCopyPolicy.archiveCovers(archiveMs: Int.max, workingCopyMs: Int.max))
        XCTAssertFalse(WorkingCopyPolicy.isTruncated(workingCopyMs: Int.max, archiveMs: Int.max))
    }

    func testFailureToReadANonemptyCopyNeverAuthorizesItsDeletion() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for length in [0, 1, 43, 44, 45, 16_000] {
            try Data(repeating: 0, count: length).write(to: url)
            let discard = await WorkingCopyPolicy.canDiscard(workingCopy: url, archive: nil) { _ in nil }
            XCTAssertEqual(discard, length == 0)
        }
    }

    func testDiscardRemovesOnlyTheRequestedRecordingsMixedAndLaneCopies() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let removed = UUID(), kept = UUID()
        func copies(_ id: UUID) -> [URL] {
            [AudioCache.url(for: id, under: root)] + CaptureLane.allCases.map {
                AudioCache.url(for: id, lane: $0, under: root)
            }
        }
        for file in copies(removed) + copies(kept) { try Data([1]).write(to: file) }
        AudioCache.discard(removed, under: root)
        for file in copies(removed) { XCTAssertFalse(fm.fileExists(atPath: file.path)) }
        for file in copies(kept) { XCTAssertTrue(fm.fileExists(atPath: file.path)) }
    }

    func testClusteringNeverReusesLiveOrRetiredLabels() {
        var clusterer = TurnClusterer()
        var seen = Set<String>()
        var total = 0
        for i in 0..<32 {
            var axis = [Float](repeating: 0, count: 32)
            axis[i] = 1
            let ms = 2_000 + 100 * i
            let id = clusterer.assign(axis, durationMs: ms)
            XCTAssertTrue(seen.insert(id).inserted)
            total += ms
            let aliases = clusterer.consolidate(toward: 2, withinDistance: 1)
            let live = Set(clusterer.clusters.map(\.id))
            XCTAssertTrue(live.isDisjoint(with: aliases.keys))
            XCTAssertTrue(live.isSuperset(of: aliases.values))
            XCTAssertEqual(clusterer.clusters.reduce(0) { $0 + $1.weightMs }, total)
        }
    }
}
