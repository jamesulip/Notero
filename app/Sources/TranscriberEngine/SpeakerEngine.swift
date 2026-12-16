import CoreML
import Foundation
@preconcurrency import FluidAudio
import TranscriberCore

/// Speaker diarization.
///
/// The plan named SpeakerKit. Argmax ships that as a licensed SDK rather than a
/// public Swift package, so the shipping backend is FluidAudio's pyannote
/// segmentation plus WeSpeaker embeddings -- also CoreML, also on the Neural
/// Engine, also entirely local. `SpeakerDiarizing` is the seam: dropping
/// SpeakerKit in later is one new conformance and one line in `EngineHost`,
/// with no change above this file.
public actor SpeakerEngine: SpeakerDiarizing {

    /// Every number the speaker pipeline is tuned by.
    ///
    /// `shipping` is what the app runs and what the tests pin. The benchmark
    /// tool builds the others, so a threshold can be measured against the
    /// fixtures without editing the engine (`eval/run_diarization_ab.py` runs
    /// the arms; `eval/tuning_verdict.py` holds the rule a change has to meet).
    public struct Tuning: Sendable, Equatable {
        /// Recover short replies in Accurate mode. The second pass still
        /// requires a two-second turn to add another speaker. See the
        /// CEnTaCS and AMI comparison in docs/DIARIZATION.md.
        public var firstPassMinSpeechSeconds: Float = 0.6
        /// The same minimum for `fast` mode, which has no second pass: whatever
        /// the first pass decides is the answer, and a lower minimum lets its
        /// online clustering found phantom speakers from short segments.
        public var fastFirstPassMinSpeechSeconds: Float = 1.0
        /// Same-label spans closer than this are one span. Chunking splits a
        /// turn at a window edge; this joins it again.
        public var mergeGapMs: Int = 250
        /// Slivers shorter than this come out of overlapping segmentation.
        public var minSpanMs: Int = 120
        /// After the second pass, same-speaker spans closer than this are joined
        /// again. Zero (the shipping value) leaves them alone. Exists so the merge
        /// before clustering can be switched off (`mergeGapMs` 0), which keeps a
        /// turn boundary the first pass bridged for the embeddings to see, without
        /// losing the speech that bridging used to cover.
        public var finalMergeGapMs: Int = 0
        /// Same-speaker distance for the WeSpeaker embeddings, matching
        /// `DiarizerConfig.clusteringThreshold`'s default and scale (cosine
        /// distance of L2-normalized vectors).
        public var sameSpeakerDistance: Float = 0.7
        /// How far apart two clusters may be and still be folded together when
        /// the user's head-count says there are too many. Wider than
        /// `sameSpeakerDistance`, because the count is evidence the threshold did
        /// not have; narrower than "anything", because a real seventh voice must
        /// survive a count of six. Measured only on synthetic voices
        /// (`eval/run_headcount.py`); never on a real six-person room.
        public var consolidationDistance: Float = 0.85
        /// A turn shorter than this may join an existing speaker but never found
        /// a new one: a 1-2 s embedding is noisy enough that letting it open a
        /// cluster is how phantom third speakers get invented.
        public var foundingTurnMs: Int = 2_000
        public static let shipping = Tuning()
        public init() {}

        /// FluidAudio fixes this when its manager is built, so each mode has its own.
        func firstPassMinSpeechSeconds(for mode: DiarizationMode) -> Float {
            mode == .accurate ? firstPassMinSpeechSeconds : fastFirstPassMinSpeechSeconds
        }
    }

    private let modelsDirectory: URL
    private let tuning: Tuning
    /// Share model weights between lanes, but keep their voices separate.
    private var models: DiarizerModels?

    /// How much audio to hand the diarizer at a time.
    ///
    /// It already chunks internally at 10 s, but it takes the whole array by
    /// value. Ten minutes is 9.6M floats -- 38 MB -- and speaker identity
    /// survives across calls because the manager's speaker database is not
    /// reset between them.
    private static let windowMs = 10 * 60 * 1000
    /// A gap this long is worth skipping. Shorter pauses stay in the same
    /// diarization call: turn segmentation needs some silence for context and
    /// thousands of tiny model calls would give back the time saved.
    static let silenceSkipMs = 10_000
    /// Keep acoustic context around every VAD region so breaths and quiet word
    /// endings are not clipped by a detector tuned for transcription.
    static let speechPadMs = 1_000

    public init(modelsDirectory: URL, tuning: Tuning = .shipping) {
        self.modelsDirectory = modelsDirectory
        self.tuning = tuning
    }

    public var isAvailable: Bool { models != nil }

    public func prepare(progress: ProgressReport?) async throws {
        guard models == nil else { return }
        progress?("Loading speaker models…", nil)
        do {
            let models = try await DiarizerModels.downloadIfNeeded(
                to: modelsDirectory.appendingPathComponent("Diarizer", isDirectory: true)
            )
            self.models = models
            progress?("Speaker models ready", 1)
        } catch {
            throw EngineError.backendUnavailable(
                "Speaker identification is unavailable: \(error.localizedDescription)")
        }
    }

    public func unload() {
        models = nil
    }

    /// Each diarize call owns one speaker database across all its windows.
    /// A recording can have independent room and call lanes in the same job.
    private func manager(for mode: DiarizationMode) throws -> DiarizerManager {
        guard let models else { throw EngineError.modelNotLoaded }
        var config = DiarizerConfig.default
        config.minSpeechDuration = tuning.firstPassMinSpeechSeconds(for: mode)
        // FluidAudio 0.15.6 declares `minSilenceGap` and never reads it (the only
        // mentions are the declaration and its CLI flags), so setting it changed
        // nothing. Left at its default.
        let manager = DiarizerManager(config: config)
        manager.initialize(models: models)
        return manager
    }

    public func diarize(_ source: any PCMSource,
                        speechRegions: [SpeechRegion]? = nil,
                        mode: DiarizationMode = .accurate,
                        expectedSpeakers: Int? = nil,
                        progress: (@Sendable (Double) -> Void)?) async throws -> [SpeakerSpan] {
        guard models != nil else { throw EngineError.modelNotLoaded }
        guard source.sampleCount > Audio.sampleRate else { return [] }
        guard mode.performsDiarization else { return [] }
        let manager = try manager(for: mode)
        defer { manager.cleanup() }

        var spans: [SpeakerSpan] = []
        let windows = Self.processingWindows(
            durationMs: source.durationMs, speechRegions: speechRegions
        )
        let firstPassShare = mode == .accurate ? 0.7 : 1.0
        for (offset, window) in windows.enumerated() {
            try Task.checkCancellation()
            let samples = source.floats(msRange: window.startMs..<window.endMs)
            guard samples.count > Audio.sampleRate else { continue }
            let startSeconds = Double(window.startMs) / 1000

            let result = try manager.performCompleteDiarization(
                samples, sampleRate: Audio.sampleRate, atTime: startSeconds
            )
            // FluidAudio pads the last chunk to ten seconds. Keep that
            // padding out of the timeline and the second-pass embeddings.
            spans.append(contentsOf: result.segments.compactMap {
                let start = max(window.startMs, Int($0.startTimeSeconds * 1000))
                let end = min(window.endMs, Int($0.endTimeSeconds * 1000))
                guard start < end else { return nil }
                return SpeakerSpan(
                    speakerId: $0.speakerId,
                    startMs: start,
                    endMs: end,
                    quality: Double($0.qualityScore)
                )
            })
            progress?(firstPassShare * Double(offset + 1) / Double(max(1, windows.count)))
        }
        let merged = merge(spans)
        guard mode == .accurate else { return merged }
        let placed = try recluster(merged, in: source, using: manager,
                                   expectedSpeakers: expectedSpeakers) { fraction in
            progress?(0.7 + 0.3 * fraction)
        }
        return tuning.finalMergeGapMs > 0
            ? Self.join(placed, gapMs: tuning.finalMergeGapMs) : placed
    }

    /// Continuous ranges handed to FluidAudio. VAD is advisory: nil falls
    /// back to the complete recording, while a non-empty list removes only
    /// silences of at least `silenceSkipMs`. Every result remains on the source
    /// timeline, so no timestamp remapping or audio concatenation is involved.
    static func processingWindows(durationMs: Int,
                                  speechRegions: [SpeechRegion]?) -> [SpeechRegion] {
        guard durationMs > 0 else { return [] }
        guard let speechRegions else {
            return split(SpeechRegion(startMs: 0, endMs: durationMs))
        }
        guard !speechRegions.isEmpty else { return [] }

        let padded = speechRegions
            .map {
                SpeechRegion(startMs: max(0, $0.startMs - speechPadMs),
                             endMs: min(durationMs, $0.endMs + speechPadMs))
            }
            .filter { $0.durationMs > 0 }
            .sorted { $0.startMs < $1.startMs }

        var joined: [SpeechRegion] = []
        for region in padded {
            if var last = joined.last,
               region.startMs - last.endMs < silenceSkipMs {
                last.endMs = max(last.endMs, region.endMs)
                joined[joined.count - 1] = last
            } else {
                joined.append(region)
            }
        }
        return joined.flatMap(split)
    }

    private static func split(_ region: SpeechRegion) -> [SpeechRegion] {
        var out: [SpeechRegion] = []
        var start = region.startMs
        while start < region.endMs {
            var end = min(region.endMs, start + windowMs)
            // The model skips windows of one second or less. Move one
            // whole 10 s chunk into a short tail to keep its audio and
            // preserve the chunk boundaries used by the first pass.
            if end < region.endMs, region.endMs - end <= 1_000 {
                end -= 10_000
            }
            out.append(SpeechRegion(startMs: start, endMs: end))
            start = end
        }
        return out
    }

    // MARK: - Second pass: one embedding per turn

    /// The embedding model reads at most one 10 s window; a longer turn is
    /// represented by its first 10 s, which is fine because a turn is one
    /// speaker by construction.
    private static let embedCapMs = 10_000

    /// Re-assigns every turn its own speaker, from its own audio.
    ///
    /// The first pass cuts audio into fixed 10 s chunks and pulls ONE
    /// embedding per local speaker slot per chunk. When two voices the
    /// segmentation model cannot tell apart share a chunk -- an adult and a
    /// child, say -- both speakers collapse into one slot, one embedding, one
    /// cluster, and no clustering threshold can split them again. (Verified
    /// directly: the same two voices cluster apart the moment they stop
    /// sharing a chunk.)
    ///
    /// Re-embed each merged span from its own audio and cluster globally,
    /// longest first. The first-pass label is a fallback only if extracting
    /// an embedding fails. See `relabel` for how ambiguous labels are handled.
    private func recluster(
        _ spans: [SpeakerSpan], in source: any PCMSource, using manager: DiarizerManager,
        expectedSpeakers: Int?, progress: (Double) -> Void
    ) throws -> [SpeakerSpan] {
        guard spans.count > 1 else { return spans }

        var clusterer = TurnClusterer(sameSpeakerDistance: tuning.sameSpeakerDistance,
                                      foundingTurnMs: tuning.foundingTurnMs)
        var embeddings: [UUID: [Float]] = [:]
        embeddings.reserveCapacity(spans.count)

        let ordered = spans.sorted { $0.durationMs > $1.durationMs }
        for (index, span) in ordered.enumerated() {
            try Task.checkCancellation()
            defer { progress(Double(index + 1) / Double(spans.count)) }

            let endMs = min(span.endMs, span.startMs + Self.embedCapMs)
            let samples = source.floats(msRange: span.startMs..<endMs)
            // The extractor's doc says L2-normalized; the vectors it returns
            // are not. Normalize here or cosine distances are meaningless.
            guard let raw = try? manager.extractSpeakerEmbedding(from: samples),
                  manager.validateEmbedding(raw),
                  let embedding = TurnClusterer.normalized(raw) else {
                // Resolve the first-pass label after all turns are clustered.
                continue
            }

            embeddings[span.id] = embedding
            _ = clusterer.assign(embedding, durationMs: span.durationMs)
        }

        _ = clusterer.consolidate(toward: expectedSpeakers ?? 0,
                                  withinDistance: tuning.consolidationDistance)
        // Early turns may have been assigned before the other voice was
        // heard. Compare them again using the completed speaker profiles.
        let labels = try embeddings.compactMapValues { embedding -> String? in
            try Task.checkCancellation()
            return clusterer.speaker(for: embedding)
        }
        var placed = Self.relabel(spans, labels: labels)
        try Self.restoreOverlap(in: &placed, original: spans, embeddings: embeddings, clusterer: clusterer)
        return placed
    }

    /// Two simultaneous turns can both match the louder voice. Keep that
    /// voice across their union and recover a second one only where both
    /// were active. The input is chronological and relabel preserves order.
    static func restoreOverlap(in placed: inout [SpeakerSpan], original: [SpeakerSpan],
                               embeddings: [UUID: [Float]], clusterer: TurnClusterer) throws {
        guard placed.count > 1, clusterer.clusters.count > 1 else { return }
        let used = Set(placed.map(\.speakerId))
        let unused = Set(clusterer.clusters.map(\.id)).subtracting(used)
        // Keep original time ranges separate from any unions already emitted.
        var active: [(source: Int, output: Int)] = []
        for (i, turn) in original.enumerated() {
            try Task.checkCancellation()
            active.removeAll { original[$0.source].endMs <= turn.startMs }
            var output = i
            defer { active.append((i, output)) }
            guard active.count == 1, let previous = active.first else { continue }

            let earlier = original[previous.source]
            let end = min(earlier.endMs, turn.endMs)
            let lead = previous.output
            // Skip three-way overlaps, boundary jitter and duplicate turns.
            guard i + 1 == original.count || original[i + 1].startMs >= end,
                  end - turn.startMs >= 250,
                  earlier.speakerId != turn.speakerId,
                  placed[lead].speakerId == placed[i].speakerId,
                  let left = embeddings[earlier.id], let right = embeddings[turn.id]
            else { continue }

            let voice = earlier.durationMs < turn.durationMs ? left : right
            let occupied = unused.union([placed[lead].speakerId])
            guard let other = clusterer.speaker(for: voice, excluding: occupied) else { continue }

            placed[lead].endMs = max(placed[lead].endMs, turn.endMs)
            placed[i].endMs = end
            placed[i].speakerId = other
            placed[i].quality = nil
            output = lead
        }
    }

    /// FluidAudio's numeric IDs and our T-prefixed IDs name different sets
    /// of speakers. Reuse an established label for a failed embedding only
    /// when every successfully placed turn of that first-pass speaker agrees.
    /// A split or unknown voice keeps its original ID. Adjacency alone is
    /// unreliable evidence at a speaker change.
    static func relabel(_ spans: [SpeakerSpan], labels: [UUID: String]) -> [SpeakerSpan] {
        var candidates: [String: Set<String>] = [:]
        if labels.count < spans.count {
            for span in spans {
                if let label = labels[span.id] {
                    candidates[span.speakerId, default: []].insert(label)
                }
            }
        }
        // Keep the chronological order produced by merge, including ties.
        return spans.map { span in
            var copy = span
            if let label = labels[span.id] {
                copy.speakerId = label
            } else if let matches = candidates[span.speakerId], matches.count == 1,
                      let label = matches.first {
                copy.speakerId = label
            }
            return copy
        }
    }

    /// Joins spans the chunking split at a window edge, and drops the
    /// sub-frame slivers that come out of overlapping segmentation.
    private func merge(_ spans: [SpeakerSpan]) -> [SpeakerSpan] {
        let sorted = spans.sorted { $0.startMs < $1.startMs }
            .filter { $0.durationMs >= tuning.minSpanMs }
        return Self.join(sorted, gapMs: tuning.mergeGapMs)
    }

    /// Consecutive spans of one speaker that are no further apart than `gapMs`
    /// become one. `sorted` is in start order. Only the span directly before
    /// is considered, so a span of another speaker in between keeps two apart.
    static func join(_ sorted: [SpeakerSpan], gapMs: Int) -> [SpeakerSpan] {
        var out: [SpeakerSpan] = []
        out.reserveCapacity(sorted.count)
        for span in sorted {
            if var last = out.last, last.speakerId == span.speakerId,
               span.startMs - last.endMs <= gapMs {
                last.endMs = max(last.endMs, span.endMs)
                out[out.count - 1] = last
            } else {
                out.append(span)
            }
        }
        return out
    }
}
