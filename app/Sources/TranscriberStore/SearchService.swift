import Foundation
import SwiftData
import TranscriberCore

/// Not tied to an actor: it works on the context it is given, wherever that
/// context lives. `SearchReader` runs it off the main actor.
public enum SearchService {

    /// Two passes on purpose.
    ///
    /// SwiftData narrows to the recordings whose flattened text contains the
    /// rarest-looking term -- one predicate, no joins. Everything after that is
    /// in memory over a handful of rows, which is where the per-segment
    /// timestamps and the highlight ranges come from. Running the fine pass as
    /// a predicate instead would mean fetching every segment in the store.
    public static func search(_ query: String, in context: ModelContext,
                              limit: Int = 80) throws -> [SearchHit] {
        let terms = TextSearch.terms(query)
        guard limit > 0, !terms.isEmpty else { return [] }

        // Longest term is the most selective; it is also the cheapest guess
        // available without keeping term frequencies.
        let anchor = terms.max { $0.count < $1.count } ?? terms[0]
        var descriptor = FetchDescriptor<StoredRecording>(
            predicate: #Predicate { $0.searchText.localizedStandardContains(anchor) },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 400

        var hits: [SearchHit] = []
        for recording in try context.fetch(descriptor) {
            hits.append(contentsOf: matches(in: recording, terms: terms, limit: limit - hits.count))
            if hits.count >= limit { break }
        }
        return hits
    }

    private static func matches(in recording: StoredRecording, terms: [String], limit: Int) -> [SearchHit] {
        var out: [SearchHit] = []

        func add(scope: SearchScope, id: UUID, text: String, atMs: Int?,
                 segmentId: UUID?) {
            guard out.count < limit, let matches = TextSearch.matchAll(terms, in: text) else { return }
            let snippet = TextSearch.snippet(text, matches: matches)
            out.append(SearchHit(
                id: id, recordingId: recording.id, recordingTitle: recording.title,
                recordingDate: recording.createdAt, scope: scope, atMs: atMs,
                segmentId: segmentId, snippet: snippet.text,
                highlights: snippet.highlights
            ))
        }

        add(scope: .title, id: recording.id, text: recording.title,
            atMs: nil, segmentId: nil)

        guard out.count < limit else { return out }
        for segment in recording.transcript?.orderedSegments ?? [] {
            add(scope: .transcript, id: segment.id, text: segment.displayText,
                atMs: segment.startMs, segmentId: segment.id)
            if out.count == limit { return out }
        }
        if !recording.summary.isEmpty {
            add(scope: .note, id: recording.id, text: recording.summary,
                atMs: nil, segmentId: nil)
        }
        if !recording.body.isEmpty {
            add(scope: .note, id: recording.id, text: recording.body,
                atMs: nil, segmentId: nil)
        }
        for item in recording.items ?? [] {
            add(scope: .note, id: item.id, text: item.text,
                atMs: item.sourceMs, segmentId: item.sourceSegmentId)
        }
        for bookmark in recording.bookmarks ?? [] where !bookmark.label.isEmpty {
            add(scope: .bookmark, id: bookmark.id, text: bookmark.label,
                atMs: bookmark.atMs, segmentId: nil)
        }
        return out
    }
}

/// One search on a context of its own, off the main actor.
///
/// A search fetches every segment of each recording that matches, and for a
/// six-hour meeting that is 15,000 rows: 0.5 s on this Mac for each such
/// recording, on the main actor, on every debounced keystroke, until 80 hits
/// are found. For one hour it is 66 ms. A new reader for each search, as with
/// `TranscriptReader`: a context keeps the rows it loaded, and a long-lived
/// one would read an edit that the window saved a moment ago in its old form.
///
/// **Where it runs depends on who calls it, not on who made it.** A `@ModelActor`
/// runs a call on the caller's thread: called from the main actor it ran on the
/// main thread however it was created, and called from a detached task it did not
/// (finding 32). This is a plain actor, so it is off the main thread for every
/// caller; `search(_:in:)` is the one-call form.
public actor SearchReader {

    public nonisolated let modelContainer: ModelContainer
    lazy var modelContext = ModelContext(modelContainer)

    public init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
    }

    public func search(_ query: String, limit: Int = 80) throws -> [SearchHit] {
        try SearchService.search(query, in: modelContext, limit: limit)
    }

    /// One search on a context of its own, off the main thread.
    public static func search(_ query: String, in container: ModelContainer,
                              limit: Int = 80) async throws -> [SearchHit] {
        try await SearchReader(modelContainer: container).search(query, limit: limit)
    }
}
