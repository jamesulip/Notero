import SwiftData
import XCTest
import TranscriberCore
@testable import TranscriberStore

/// A search runs off the main actor, on a context of its own (finding 16).
@MainActor
final class SearchReaderTests: XCTestCase {

    private var scratch: URL!
    private var container: ModelContainer!

    override func setUp() async throws {
        try await super.setUp()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let schema = Schema(TranscriberSchema.models)
        container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: scratch.appendingPathComponent("t.store"))
        ])
    }

    override func tearDown() async throws {
        container = nil
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    /// A recording with `rows` lines, every line containing the word "budget".
    @discardableResult
    private func seed(title: String, rows: Int, in context: ModelContext) throws -> StoredRecording {
        let recording = try RecordingStore.create(kind: .meeting, title: title, in: context)
        let transcript = StoredTranscript(modelId: "turbo", language: "tl")
        context.insert(transcript)
        transcript.recording = recording
        for index in 0..<rows {
            let row = StoredSegment(index: index, startMs: index * 1_400, endMs: index * 1_400 + 1_300,
                                    text: "pag-usapan natin ang budget line \(index)")
            context.insert(row)
            row.transcript = transcript
        }
        try context.save()
        RecordingStore.reindex(recording)
        try context.save()
        return recording
    }

    func testTheReaderFindsWhatTheServiceFindsOnAnotherContext() async throws {
        let context = container.mainContext
        try seed(title: "Quarterly budget review", rows: 30, in: context)
        try seed(title: "Offsite", rows: 5, in: context)

        let direct = try SearchService.search("budget", in: ModelContext(container))
        let read = try await SearchReader(modelContainer: container).search("budget")

        XCTAssertFalse(read.isEmpty)
        XCTAssertEqual(read.map(\.id), direct.map(\.id))
        XCTAssertEqual(read.map(\.snippet), direct.map(\.snippet))
    }

    // d517cd0: moving search to its own context must preserve order and
    // timestamps. A limit selects a prefix across recordings and scopes.
    func testEveryLimitReturnsTheSamePrefixAcrossRecordings() throws {
        let context = container.mainContext
        let older = try seed(title: "Budget review", rows: 5, in: context)
        let newer = try seed(title: "Budget trip", rows: 8, in: context)
        newer.createdAt = older.createdAt.addingTimeInterval(1)
        newer.summary = "Budget discussion"
        RecordingStore.reindex(newer)
        try context.save()
        let all = try SearchService.search("budget", in: context)
        XCTAssertEqual(all.count, 16)
        for limit in -1...(all.count + 1) {
            let hits = try SearchService.search("budget", in: context, limit: limit)
            let expected = all.prefix(max(0, limit))
            XCTAssertEqual(hits.map(\.id), expected.map(\.id))
            XCTAssertEqual(hits.map(\.snippet), expected.map(\.snippet))
            XCTAssertEqual(hits.map(\.atMs), expected.map(\.atMs))
        }
    }

    func testAFreshReaderSeesAnEditThatWasJustSaved() async throws {
        let context = container.mainContext
        let recording = try seed(title: "Weekly", rows: 3, in: context)
        _ = try await SearchReader(modelContainer: container).search("zebra")   // warms nothing it keeps

        recording.title = "Zebra planning"
        RecordingStore.reindex(recording)
        try context.save()

        let hits = try await SearchReader(modelContainer: container).search("zebra")
        XCTAssertTrue(hits.contains { $0.scope == .title })
    }

    /// The window has to keep moving while a long meeting is searched. A ticker
    /// on the main actor records the longest gap between its ticks.
    func testTheMainActorKeepsTickingWhileALongMeetingIsSearched() async throws {
        let context = container.mainContext
        for index in 0..<3 { try seed(title: "Long \(index)", rows: 6_000, in: context) }

        // A single search can finish in under 100 ms. macOS can coalesce
        // 10 ms timers into 50 ms intervals, so keep the reader busy for
        // a full sampling window without adding idle time between searches.
        let started = ContinuousClock.now
        let ticker = Task { @MainActor in
            var last = started
            var longestGap = Duration.zero
            var ticks = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(10), tolerance: .zero) }
                catch { break }
                let now = ContinuousClock.now
                longestGap = max(longestGap, now - last)
                last = now
                ticks += 1
            }
            // Include a stall at the end, but never count cancellation as a tick.
            return (max(longestGap, ContinuousClock.now - last), ticks)
        }
        defer { ticker.cancel() }
        repeat {
            let hits = try await SearchReader.search("budget", in: container)
            XCTAssertEqual(hits.count, 80, "the limit still applies")
        } while ContinuousClock.now - started < .milliseconds(300)
        ticker.cancel()
        let (longestGap, ticks) = await ticker.value

        XCTAssertGreaterThan(ticks, 3, "the ticker has to have run, or a gap of 0 means nothing")
        XCTAssertLessThan(longestGap, .milliseconds(250), "the window must not stall for a search")
    }
}
