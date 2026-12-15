extension Array {
    /// First true in a false-then-true predicate, or endIndex if none.
    func partitionPoint(_ predicate: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = low + (high - low) / 2
            if predicate(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

package protocol TimedInterval {
    var startMs: Int { get }
    var endMs: Int { get }
}

extension SpeakerSpan: TimedInterval {}
extension Segment: TimedInterval {}

/// Reused across all queries on one timeline. Starts are sorted, but an early
/// interval may outlast many later ones, so only the prefix maximum of ends
/// is safe to binary-search.
package struct OverlapIndex<Element: TimedInterval> {
    private let sorted: [Element]
    private let latestEnd: [Int]

    package init(_ elements: [Element]) {
        sorted = elements.sorted { $0.startMs < $1.startMs }
        var end = Int.min
        latestEnd = sorted.map { end = max(end, $0.endMs); return end }
    }

    /// Before low every end is too early. From high every start is too late.
    /// Inside, check each actual overlap. Touching counts for echo detection.
    func candidates(startMs: Int, endMs: Int) -> ArraySlice<Element> {
        let low = latestEnd.partitionPoint { $0 >= startMs }
        let high = sorted.partitionPoint { $0.startMs > endMs }
        return sorted[low..<max(low, high)]
    }
}
