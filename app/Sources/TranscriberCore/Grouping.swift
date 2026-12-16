import Foundation

/// A run of consecutive segments from one speaker, shown as a single card.
public struct TranscriptBlock: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var speakerId: String?
    public var startMs: Int
    public var endMs: Int
    public var segments: [Segment]

    public var text: String {
        segments.map(\.displayText).joined(separator: " ")
    }

    public func contains(ms: Int) -> Bool { ms >= startMs && ms < max(endMs, startMs + 1) }
}

/// Segments stay fine-grained in storage -- each one needs its own id so a
/// search hit or a note back-link can address it -- but reading a transcript
/// one four-second row at a time is miserable. Grouping happens on the way to
/// the screen and to plain text, and leaves the stored data alone.
public enum TranscriptGrouping {

    public static func blocks(
        from segments: [Segment],
        maxGapMs: Int = 1_500,
        maxBlockMs: Int = 60_000
    ) -> [TranscriptBlock] {
        var out: [TranscriptBlock] = []
        for segment in segments.sorted(by: { $0.startMs < $1.startMs }) {
            // A nested turn must not shorten the block or manufacture a gap.
            if let i = out.indices.last, out[i].speakerId == segment.speakerId,
               segment.startMs - out[i].endMs <= maxGapMs,
               max(segment.endMs, out[i].endMs) - out[i].startMs <= maxBlockMs {
                out[i].segments.append(segment)
                out[i].endMs = max(out[i].endMs, segment.endMs)
            } else {
                out.append(TranscriptBlock(
                    id: segment.id, speakerId: segment.speakerId, startMs: segment.startMs,
                    endMs: max(segment.endMs, segment.startMs + 1), segments: [segment]
                ))
            }
        }
        return out
    }

    /// The block containing `ms`, or nil in a gap or past the end. Binary
    /// search, for the same reason as `segmentIndex`: the follower asks on
    /// every player tick.
    public static func blockIndex(at ms: Int, in blocks: [TranscriptBlock]) -> Int? {
        let next = blocks.partitionPoint { $0.startMs > ms }
        return next > 0 && blocks[next - 1].contains(ms: ms) ? next - 1 : nil
    }

    /// The segment playing at `ms`, or the last one before it.
    ///
    /// Binary search rather than a scan: this runs on every player tick, and a
    /// two-hour meeting is tens of thousands of segments.
    public static func segmentIndex(at ms: Int, in segments: [Segment]) -> Int? {
        let next = segments.partitionPoint { $0.startMs > ms }
        return next > 0 ? next - 1 : nil
    }
}
