import Foundation

/// Combining two separately decoded lanes into one transcript.
///
/// Each lane is decoded on its own rather than mixed, and this is why: mixing
/// throws away the one piece of speaker information that costs nothing and
/// cannot be wrong. Nobody in the room is on the remote lane and nobody on the
/// call is on the room lane, so the attribution is a fact about where the
/// samples came from rather than a clustering decision with a threshold in it.
///
/// Decoding separately also means overlapping speech survives. When someone in
/// the room talks over someone on the call, a mixed recording gives the model
/// two voices at once and it returns one garbled line; two lanes give two
/// clean lines that happen to share a timestamp.
public enum LaneTranscript {

    /// One lane's decoded segments, before they are given a speaker.
    public struct Lane: Sendable {
        public let lane: CaptureLane
        public let segments: [Segment]

        public init(lane: CaptureLane, segments: [Segment]) {
            self.lane = lane
            self.segments = segments
        }
    }

    /// Interleaves the lanes by time and gives every segment a speaker.
    ///
    /// Segments keep their own text and boundaries; only the order, the index
    /// and the speaker change. Ties go to the earlier lane in the list, which
    /// keeps the result stable rather than dependent on dictionary order. A
    /// room segment that is an echo of the call is dropped first; see
    /// `isEcho`.
    public static func merge(_ lanes: [Lane]) -> (segments: [Segment], roster: [SpeakerLabel]) {
        var merged: [Segment] = []
        var speech: [CaptureLane: Int] = [:]
        let remote = OverlapIndex(lanes.first { $0.lane == .remote }?.segments ?? [])

        for lane in lanes {
            for segment in lane.segments {
                if lane.lane == .room, isEcho(segment, candidates: remote.candidates) { continue }
                var copy = segment
                // Only when the lane has something to say. A segment that
                // already carries a diarized speaker from within its own lane
                // keeps it, so "Room 2" survives this step.
                if copy.speakerId == nil { copy.speakerId = lane.lane.rawValue }
                merged.append(copy)
                speech[lane.lane, default: 0] += segment.durationMs
            }
        }

        // Swift's stable sort preserves both lane order and input order on ties.
        merged.sort { $0.startMs < $1.startMs }
        for i in merged.indices { merged[i].index = i }

        let roster = lanes.compactMap { lane -> SpeakerLabel? in
            guard let ms = speech[lane.lane], ms > 0 else { return nil }
            return SpeakerLabel(id: lane.lane.rawValue,
                                displayName: lane.lane.speakerLabel,
                                speechMs: ms)
        }
        return (merged, roster)
    }

    // MARK: - Echo

    /// How far apart in time a room segment and a remote segment can be and
    /// still be the same words heard twice. The speakers delay the copy by a
    /// fraction of a second, but the two lanes are segmented on their own, so
    /// their boundaries can differ by a second or more.
    public static let echoToleranceMs = 1500

    /// The share of a room segment's words that must already be in the
    /// overlapping remote speech for the segment to count as an echo.
    public static let echoWordShare = 0.7

    /// Whether a room segment repeats what the call lane said at that moment.
    ///
    /// The tap hears only what the Mac plays, so the remote lane is the clean
    /// copy of every remote voice. The microphone hears the room and the
    /// speakers both, so when the room listens through speakers the room lane
    /// carries a second, worse copy of each remote sentence a few hundred
    /// milliseconds later. Left alone, every remote line appears twice under
    /// two speakers. Measured on a clip played through the built-in speakers,
    /// the room lane came back as a near-complete duplicate of the remote lane.
    ///
    /// Judged on words rather than on audio. The audio answer -- an adaptive
    /// filter that subtracts the remote lane from the microphone -- is a
    /// project of its own, and the decoded words already say whether the two
    /// lanes heard the same thing. A room segment is an echo when it overlaps
    /// remote speech in time and most of its words are in that speech. Room
    /// speech with its own words during a remote turn stays. A person in the
    /// room who repeats the caller word for word in the same second is the
    /// cost, and is rarer than a room with speakers.
    public static func isEcho(_ segment: Segment, of remote: [Segment]) -> Bool {
        isEcho(segment) { _, _ in remote[...] }
    }

    private static func isEcho(_ segment: Segment, candidates: (Int, Int) -> ArraySlice<Segment>) -> Bool {
        let start = max(Int.min + echoToleranceMs, segment.startMs) - echoToleranceMs
        let end = min(Int.max - echoToleranceMs, segment.endMs) + echoToleranceMs
        let remote = candidates(start, end)
        guard !remote.isEmpty else { return false }
        let own = words(of: segment.text)
        guard !own.isEmpty else { return false }
        var heard: [String: Int] = [:]
        for candidate in remote where candidate.startMs <= end && start <= candidate.endMs {
            for word in words(of: candidate.text) { heard[word, default: 0] += 1 }
        }
        guard !heard.isEmpty else { return false }
        var matched = 0
        for word in own where (heard[word] ?? 0) > 0 {
            heard[word]! -= 1
            matched += 1
        }
        return Double(matched) / Double(own.count) >= echoWordShare
    }

    /// Lower-case words with the punctuation taken off, so "Divorce?" and
    /// "divorce," are the same word.
    static func words(of text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
            .map(String.init)
    }

    /// Prefixes a lane's own diarization so two lanes cannot collide.
    ///
    /// Both lanes are diarized independently and both call their first speaker
    /// `S1`. Left alone, the person at the head of the table and the loudest
    /// person on the call merge into one speaker who appears to interrupt
    /// themselves.
    public static func qualify(_ spans: [SpeakerSpan], as lane: CaptureLane) -> [SpeakerSpan] {
        spans.map { span in
            var copy = span
            copy.speakerId = "\(lane.rawValue)-\(span.speakerId)"
            return copy
        }
    }

    /// The speakers a finished two-lane transcript actually has.
    ///
    /// Diarization within a lane does not cover every segment: a stretch the
    /// diarizer had no opinion about leaves a segment attributed to its lane
    /// and to nobody in particular. That segment is not a mistake -- the lane
    /// is real information, and "someone in the room" is the honest label --
    /// but without an entry naming it, the transcript renders the raw id and
    /// shows a speaker called `room`.
    ///
    /// So the roster is built from what the segments actually reference, and
    /// from nothing else. A diarized speaker nobody was assigned to does not
    /// appear, and neither does a lane that every segment attributed more
    /// precisely.
    public static func roster(for segments: [Segment], lanes: [CaptureLane],
                              diarized: [SpeakerLabel]) -> [SpeakerLabel] {
        var speech: [String: Int] = [:]
        for segment in segments {
            guard let id = segment.speakerId else { continue }
            speech[id, default: 0] += segment.durationMs
        }

        var roster: [SpeakerLabel] = []
        for lane in lanes {
            // The lane's own diarized speakers first, then the catch-all for
            // that lane, so the people of one side stay together.
            for label in diarized where label.id.hasPrefix("\(lane.rawValue)-") {
                if let ms = speech[label.id] {
                    roster.append(SpeakerLabel(id: label.id,
                                               displayName: label.displayName,
                                               speechMs: ms))
                }
            }
            if let ms = speech[lane.rawValue] {
                roster.append(SpeakerLabel(id: lane.rawValue,
                                           displayName: lane.speakerLabel,
                                           speechMs: ms))
            }
        }
        return roster
    }

    /// Display names for lane-qualified speakers: "Room 1", "Remote 2".
    public static func qualify(_ roster: [SpeakerLabel], as lane: CaptureLane) -> [SpeakerLabel] {
        roster.enumerated().map { index, label in
            SpeakerLabel(id: "\(lane.rawValue)-\(label.id)",
                         displayName: roster.count == 1
                             ? lane.speakerLabel
                             : "\(lane.speakerLabel) \(index + 1)",
                         speechMs: label.speechMs)
        }
    }
}
