import Foundation
import TranscriberCore
import TranscriberEngine

// Headless end-to-end run of the same pipeline the app uses.
//
// Not a second implementation: it calls `OfflinePipeline`, `LiveDecoder`,
// `SpeakerEngine` and `Exporter` exactly as the app does. That is the point --
// it verifies the real path on real audio without a window, a microphone, or a
// human, which is what makes it usable from CI and from the eval harness in
// ../eval.
//
//   swift run -c release transcribe --audio clip.wav [--reference ref.txt]
//                                   [--models DIR] [--model ID] [--tier fast]
//                                   [--language tl] [--fast-diarize|--no-diarize]
//                                   [--format txt] [--json report.json]
//
// `--live` replays the file through the live path instead -- ring buffer, VAD,
// hop schedule, LocalAgreement and finalization -- feeding 100 ms at a time.
// By default every decode is awaited so the schedule runs as if the model were
// infinitely fast and nothing is dropped: that measures the mechanism.
// `--realtime` paces the feed at wall-clock speed instead and measures drops.

struct Options {
    var audio: URL?
    var reference: URL?
    var models = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/Transcriber/Models")
    var modelId: String?
    var tier: ModelTier = .balanced
    var language = LanguageCatalogue.defaultLanguage
    /// Names and terms for the decoder, as the app's Vocabulary field.
    var vocabulary: String?
    /// Put the built-in style primer for the language in front of the prompt,
    /// as the app does by default.
    var styleHint = false
    var diarizationMode: DiarizationMode = .accurate
    var roomMode = false
    var format: ExportFormat = .txt
    var output: URL?
    var json: URL?
    // Live replay.
    var live = false
    var realtime = false
    var hopMs = SessionConfig().hopMs
    var preRollMs = SessionConfig().preRollMs
    var contextMs = SessionConfig().contextMs
    var adaptiveHop = false
    var minHopMs = SessionConfig().minHopMs
    var silenceBoundaryMs = SessionConfig().silenceBoundaryMs
    var headTolerance = SessionConfig().headTolerance
    var headMinRun = SessionConfig().headMinRun
    /// Live only: add the replay trace (every decode, drop, boundary and commit, with the
    /// commit-invariant check) to the JSON report. Numbers only, no words.
    var liveTrace = false
    // Capture smoke test.
    var record = false
    var micCheck = false
    var captureSource: CaptureSource = .microphone
    var deviceUID: String?
    /// Capture time; each capture mode has its own default.
    var seconds: Double?
    var gui = false
    var listDevices = false
    var channelScan = false
    /// Which lane of a two-lane recording to read, for measuring one against
    /// the other.
    var lane: CaptureLane?
    var logFile: URL?
    // Evaluation (docs/BENCHMARKS.md, "The evaluation framework"). None of
    // these loads a model or opens a connection.
    /// `--score MANIFEST`: score saved hypotheses; no audio, no model.
    var score: URL?
    var hypotheses: URL?
    var label: String?
    var compare: URL?
    var compareLabel: String?
    var evalConfig: URL?
    var policy: String?
    var corpusId: String?
    var modelRevision: String?
    var build: String?
    var outDir: URL?
    /// With `--reference`: a one-item evaluation report beside the run report.
    var evalJSON: URL?
    var evalMarkdown: URL?
    var printConfig = false
}

func parse() -> Options {
    var options = Options()
    var arguments = Array(CommandLine.arguments.dropFirst())
    while let flag = arguments.first {
        arguments.removeFirst()
        func value() -> String? {
            guard let next = arguments.first, !next.hasPrefix("--") else { return nil }
            arguments.removeFirst()
            return next
        }
        switch flag {
        case "--audio": options.audio = value().map { URL(fileURLWithPath: $0) }
        case "--reference": options.reference = value().map { URL(fileURLWithPath: $0) }
        case "--models": options.models = value().map { URL(fileURLWithPath: $0) } ?? options.models
        case "--model": options.modelId = value()
        case "--tier": options.tier = value().flatMap(ModelTier.init(rawValue:)) ?? options.tier
        case "--language": options.language = value() ?? options.language
        case "--prompt": options.vocabulary = value()
        case "--style-hint": options.styleHint = true
        case "--format": options.format = value().flatMap(ExportFormat.init(rawValue:)) ?? options.format
        case "--out": options.output = value().map { URL(fileURLWithPath: $0) }
        case "--json": options.json = value().map { URL(fileURLWithPath: $0) }
        case "--fast-diarize": options.diarizationMode = .fast
        case "--no-diarize": options.diarizationMode = .off
        case "--room-mode": options.roomMode = true
        case "--live": options.live = true
        case "--realtime": options.realtime = true
        case "--adaptive-hop": options.adaptiveHop = true
        case "--min-hop": options.minHopMs = value().flatMap(Int.init) ?? options.minHopMs
        case "--silence-boundary":
            options.silenceBoundaryMs = value().flatMap(Int.init) ?? options.silenceBoundaryMs
        case "--head-tolerance": options.headTolerance = value().flatMap(Int.init) ?? options.headTolerance
        case "--head-min-run": options.headMinRun = value().flatMap(Int.init) ?? options.headMinRun
        case "--live-trace": options.liveTrace = true
        case "--record": options.record = true
        case "--mic-check": options.micCheck = true
        case "--source":
            options.captureSource = value().flatMap(CaptureSource.init(rawValue:))
                ?? options.captureSource
        case "--device": options.deviceUID = value()
        case "--gui": options.gui = true
        case "--devices": options.listDevices = true
        case "--channels": options.channelScan = true
        case "--lane": options.lane = value().flatMap(CaptureLane.init(rawValue:))
        case "--log": options.logFile = value().map { URL(fileURLWithPath: $0) }
        case "--seconds": options.seconds = value().flatMap(Double.init)
        case "--hop": options.hopMs = value().flatMap(Int.init) ?? options.hopMs
        case "--pre-roll": options.preRollMs = value().flatMap(Int.init) ?? options.preRollMs
        case "--context": options.contextMs = value().flatMap(Int.init) ?? options.contextMs
        case "--score": options.score = value().map { URL(fileURLWithPath: $0) }
        case "--hypotheses": options.hypotheses = value().map { URL(fileURLWithPath: $0) }
        case "--label": options.label = value()
        case "--compare": options.compare = value().map { URL(fileURLWithPath: $0) }
        case "--compare-label": options.compareLabel = value()
        case "--eval-config": options.evalConfig = value().map { URL(fileURLWithPath: $0) }
        case "--policy": options.policy = value()
        case "--corpus-id": options.corpusId = value()
        case "--model-revision": options.modelRevision = value()
        case "--build": options.build = value()
        case "--out-dir": options.outDir = value().map { URL(fileURLWithPath: $0, isDirectory: true) }
        case "--eval-json": options.evalJSON = value().map { URL(fileURLWithPath: $0) }
        case "--eval-md": options.evalMarkdown = value().map { URL(fileURLWithPath: $0) }
        case "--print-eval-config": options.printConfig = true
        case "--help", "-h":
            print("""
            transcribe --audio FILE [--reference FILE] [--models DIR]
                       [--model ID | --tier fast|balanced|best]
                       [--language tl|tl-en|en|auto|CODE] [--prompt "Maria, Jose"] [--style-hint]
                       [--fast-diarize | --no-diarize] [--room-mode]
                       [--format txt|markdown|srt|vtt|json] [--out FILE] [--json FILE]
                       [--live [--realtime] [--hop MS] [--pre-roll MS] [--context MS] [--adaptive-hop [--min-hop MS]]
                              [--silence-boundary MS] [--head-tolerance N [--head-min-run N]] [--live-trace]]
            transcribe --record [--source microphone|systemAudio|both] [--device UID]
                       [--seconds N] [--out FILE.m4a] [--gui]
            transcribe --mic-check [--device UID] [--seconds N] [--gui]
            transcribe --audio FILE --lane room|remote   # one channel of a two-lane file
            transcribe --devices
            transcribe --score MANIFEST --hypotheses DIR [--label NAME]
                       [--compare DIR [--compare-label NAME]]
                       [--eval-config FILE | --policy ID] [--corpus-id ID]
                       [--model ID] [--model-revision REV] [--build SHA] [--out-dir DIR]
            transcribe --print-eval-config        # the default evaluation config, as JSON
            With --audio and --reference: [--eval-config FILE | --policy ID] [--label NAME]
                       [--model-revision REV] [--build SHA] [--eval-json FILE] [--eval-md FILE]
            Scoring policies: \(ScoringPolicy.presets.map(\.id).joined(separator: ", "))
            """)
            exit(0)
        default:
            FileHandle.standardError.write(Data("unknown option \(flag)\n".utf8))
            exit(2)
        }
    }
    return options
}

/// A second copy of the log on disk, for runs with no terminal attached.
/// `open` launches through LaunchServices, which is the whole point of the GUI
/// probe -- and which throws stderr away.
nonisolated(unsafe) var logFileHandle: FileHandle?

func log(_ message: String) {
    let line = Data((message + "\n").utf8)
    FileHandle.standardError.write(line)
    logFileHandle?.write(line)
}

/// Where one decode window of the offline pass lies in the audio. `eval/regress.py`
/// uses the list to say in WHICH window two runs of one binary first differ
/// (`regress.py determinism`, FINDINGS 15/16).
struct WindowSpan: Codable {
    var startMs: Int
    var endMs: Int
}

/// One run, machine-readable. What `eval/compare_language.py` reads.
struct RunReport: Codable {
    var audio: String
    var mode: String
    var model: String
    var language: String
    var detectedLanguage: String?
    var windowLanguages: [String?]
    var durationMs: Int
    var decodeMs: Int
    /// Wall-clock decode time over audio duration.
    var rtf: Double
    var wordCount: Int
    var transcript: String
    var words: [Token]
    var wer: Double?
    var live: SessionStats?
    var config: SessionConfig?
    // Added for the benchmark harness (`eval/bench_runs.py`). All optional: a
    // report from an older binary lacks them, and readers must cope.
    /// Wall time to load the model, which the RTF does not include.
    var loadMs: Int?
    /// Per-call recognizer cost, apart from the whole-run RTF above.
    var decodeTiming: DecodeTimingSummary?
    /// Live only. Words committed, against the audio fed so far.
    var commitLatency: CommitLatencySummary?
    /// Live with `--realtime` only. The same, against wall time since the replay began.
    var commitLatencyWall: CommitLatencySummary?
    /// This process's memory accounting at named stages. A footprint, not model residency.
    var memory: [MemorySnapshot]?
    /// Offline only: the decode windows, in order, so a difference between two runs can be
    /// placed in a window. Absent from older binaries and from live replays.
    var windows: [WindowSpan]?
    /// With `--reference`: the evaluation framework's score of `transcript`.
    /// `wer` above stays the legacy scorer's number.
    var evaluation: ItemScore?
    /// Live with `--live-trace` only: every decode, dropped hop, boundary and commit, the CPU
    /// the replay used and the commit-invariant check. Numbers only (`eval/live_latency.py`).
    var liveTrace: LiveReplayTrace?
    /// What produced this run: model, revision, machine, settings.
    var provenance: RunProvenance?
    /// Whole-file RTF, live latency, process footprint and model residency, apart.
    var performance: PerformanceSummary?
}

let options = parse()

if let logURL = options.logFile {
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    logFileHandle = try? FileHandle(forWritingTo: logURL)
}

// Scoring needs no audio device, no model and no network: handled before
// anything that touches one.
if options.printConfig {
    do {
        var data = try CanonicalJSON.encodePretty(loadEvaluationConfig(options))
        data.append(contentsOf: Array("\n".utf8))
        FileHandle.standardOutput.write(data)
        exit(0)
    } catch {
        log("error: \(error)")
        exit(1)
    }
}
if options.score != nil {
    runScore(options)
}

if options.listDevices {
    let defaultInput = AudioDevices.defaultInput()?.uid
    let defaultOutput = AudioDevices.defaultOutput()?.uid
    for device in AudioDevices.all() {
        var marks: [String] = []
        if device.canRecord { marks.append("in:\(device.inputChannels)") }
        if device.canPlay { marks.append("out:\(device.outputChannels)") }
        if device.uid == defaultInput { marks.append("default input") }
        if device.uid == defaultOutput { marks.append("default output") }
        print("\(device.name)  [\(marks.joined(separator: ", "))]\n    \(device.uid)")
    }
    exit(0)
}

if options.channelScan {
    runChannelScan(seconds: options.seconds ?? 10)
}

// Before the --audio requirement: these capture rather than read.
if options.micCheck {
    runMicCheck(deviceUID: options.deviceUID, seconds: options.seconds ?? 10, gui: options.gui)
}
if options.record {
    runRecord(source: options.captureSource, deviceUID: options.deviceUID,
              seconds: options.seconds ?? 10, out: options.output, gui: options.gui)
}

guard let audioURL = options.audio else {
    log("error: --audio is required (see --help)")
    exit(2)
}
// Checked here so a wrong path says so. AVFoundation reports a missing file
// as "The operation could not be completed", which sends people looking for
// a codec problem they do not have.
guard FileManager.default.fileExists(atPath: audioURL.path) else {
    log("error: no such file: \(audioURL.path)")
    exit(2)
}

// The evaluation inputs are checked before the decode, so a bad config or
// reference fails in a second rather than after a long transcription.
let itemId = audioURL.deletingPathExtension().lastPathComponent
var evaluationConfig: EvaluationConfig?
var evaluationReference: EvaluationReference?
if let referenceURL = options.reference {
    evaluationConfig = loadEvaluationConfig(options)
    switch loadReference(referenceURL, name: referenceURL.lastPathComponent, item: CorpusManifest.Item(id: itemId),
                         checkItemId: false) {
    case let .success(loaded): evaluationReference = loaded
    case let .failure(missing):
        log("error: \(missing.reason)")
        exit(2)
    }
}

let started = Date()
var memory: [MemorySnapshot] = [.current(stage: "start")]
let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("transcriber-cli-\(UUID().uuidString).wav")
defer { try? FileManager.default.removeItem(at: scratch) }

log("preparing 16 kHz working copy…"
    + (options.lane.map { " (\($0.rawValue) lane only)" } ?? ""))
do {
    // A two-lane recording holds the room and the call in separate channels.
    // Reading one of them is how the two get measured against each other:
    // the same speech, once through a microphone and once before the speaker.
    _ = try await AudioCache.build(from: audioURL, to: scratch,
                                   channel: options.lane.map(ArchiveChannels.channel(for:)))
} catch {
    log("error: could not read \(audioURL.path): \(error.localizedDescription)")
    exit(1)
}
let rawPCM: MappedPCM
do {
    rawPCM = try MappedPCM(contentsOf: scratch)
} catch {
    log("error: \(error.localizedDescription)")
    exit(1)
}
// Room mode wraps the source exactly as the queue does, so this verifies
// the shipping filter rather than a second implementation of it.
let source: any PCMSource = options.roomMode ? HighPassPCM(rawPCM) : rawPCM
if options.roomMode { log("room mode: high-pass at \(Int(HighPassFilter.roomCornerHz)) Hz") }
log("audio: \(TimeFormat.short(ms: source.durationMs)) (\(source.sampleCount) samples)")
memory.append(.current(stage: "beforeModelLoad"))

let engines = EngineHost(modelsDirectory: options.models)
let modelId = options.modelId ?? options.tier.defaultModelId
log("model: \(modelId)")
let prompt = TranscriptionPrompt.compose(language: options.language,
                                         usePrimer: options.styleHint,
                                         vocabulary: options.vocabulary)
if let prompt { log("prompt: \(prompt)") }

let loadStarted = Date()
do {
    try await engines.loadModel(modelId) { message, _ in log("  \(message)") }
} catch {
    log("error: could not load model \(modelId): \(error.localizedDescription)")
    exit(1)
}
let loadMs = Int(Date().timeIntervalSince(loadStarted) * 1000)
memory.append(.current(stage: "afterModelLoad"))
try? await engines.prepareVAD { message, _ in log("  \(message)") }
memory.append(.current(stage: "afterVADLoad"))
let vad = await engines.voiceActivity
// Every decode goes through this wrapper so the per-call cost is measured from
// outside the model, apart from the whole-run RTF. It forwards unchanged.
let timedASR = TimedRecognizer(wrapping: await engines.recognizer)
let asr: any SpeechRecognizing = timedASR

var tokens: [Token] = []
var detectedLanguage: String?
var windowLanguages: [String?] = []
var windowSpans: [WindowSpan] = []
var offlineRegions: [SpeechRegion]?
var liveStats: SessionStats?
var liveConfig: SessionConfig?
var liveReplayTrace: LiveReplayTrace?
var commitLatency = CommitLatencyTracker()
var commitLatencyWall = CommitLatencyTracker()
let decodeStarted = Date()

if options.live {
    // The live path, fed from the file. Same decoder, same schedule, same
    // commit policy as a recording -- minus the microphone.
    let config = SessionConfig(
        contextMs: options.contextMs, hopMs: options.hopMs,
        silenceBoundaryMs: options.silenceBoundaryMs, language: options.language,
        prompt: prompt, preRollMs: options.preRollMs, adaptiveHop: options.adaptiveHop,
        minHopMs: options.minHopMs, headTolerance: options.headTolerance,
        headMinRun: options.headMinRun
    )
    liveConfig = config
    await vad.reset()
    let decoder = LiveDecoder(config: config, recognizer: asr, vad: vad)
    // `fedMs` is the audio handed to the decoder so far, set before each
    // `ingest`, so a word committed during that call is measured against the
    // audio that had arrived and not the audio before it.
    var fedMs = 0
    var replayStarted = Date()
    // Always installed: it checks that committed text was only ever appended to, on every
    // live replay, and the report carries its numbers when `--live-trace` is given.
    let recorder = LiveReplayRecorder(decoder: decoder, realtime: options.realtime) { committed in
        tokens += committed
        commitLatency.record(committed, atMs: fedMs)
        if options.realtime {
            commitLatencyWall.record(
                committed, atMs: Int(Date().timeIntervalSince(replayStarted) * 1000))
        }
    }
    log("live replay: hop \(config.hopMs) ms, pre-roll \(config.preRollMs) ms, context "
        + "\(config.contextMs) ms\(config.adaptiveHop ? ", adaptive hop" : "")"
        + ", silence boundary \(config.silenceBoundaryMs) ms"
        + (config.headTolerance > 0
            ? ", head tolerance \(config.headTolerance) (run \(config.headMinRun))" : "")
        + "\(options.realtime ? ", real-time pacing" : ", every decode awaited")")

    let chunkMs = 100
    var cursor = 0
    // Real-time pacing follows one absolute clock, so a slow iteration is made up and the
    // replay does not drift by the cost of each chunk. A chunk is handed over when its last
    // sample has been "captured", as a microphone tap delivers it.
    let paceClock = ContinuousClock()
    replayStarted = Date()
    let paceStart = paceClock.now
    recorder.begin()
    while cursor < source.durationMs {
        let end = min(source.durationMs, cursor + chunkMs)
        if options.realtime {
            try? await Task.sleep(until: paceStart + .milliseconds(end), clock: paceClock)
        }
        fedMs = end
        recorder.noteFed(end)
        decoder.ingest(PCM.data(from: source.floats(msRange: cursor..<end)))
        cursor = end
        if !options.realtime {
            await decoder.drain()
        }
    }
    fedMs = source.durationMs
    recorder.noteFed(source.durationMs)
    await decoder.finish()
    liveReplayTrace = recorder.finish()
    let stats = decoder.stats
    liveStats = stats
    detectedLanguage = options.language
    log("live: \(stats.hops) decodes, \(stats.droppedHops) dropped, \(stats.skippedSilent) silent, "
        + "\(stats.forcedCommits) forced, \(stats.boundaries) boundaries "
        + "(\(stats.finalizations) final decodes, \(stats.finalizationsAbandoned) abandoned), "
        + "\(stats.unagreedTailCommits) unagreed tail words, \(stats.finalFlushOnEmpty) empty finals, "
        + "\(stats.duplicatesDropped) deduplicated, \(stats.headSkips) head skips "
        + "(\(stats.headSkippedWords) words), mean RTF \(String(format: "%.3f", stats.meanRtf))")
    if let invariants = liveReplayTrace?.invariants {
        log(invariants.holds
            ? "commit invariant: held over \(invariants.words) words in \(invariants.batches) batches"
            : "COMMIT INVARIANT VIOLATED: \(invariants.violations.map { "\($0.kind): \($0.detail)" }.joined(separator: "; "))")
    }
    if stats.failedHops > 0 {
        log("  WARNING \(stats.failedHops) decode(s) failed: \(stats.lastError ?? "")")
    }
} else {
    let regions: [SpeechRegion]
    do {
        regions = try await OfflinePipeline.speechRegions(in: source, using: vad)
    } catch {
        log("error: voice activity detection failed: \(error.localizedDescription)")
        exit(1)
    }
    let windows = OfflinePipeline.windows(for: regions, durationMs: source.durationMs)
    offlineRegions = regions
    windowSpans = windows.map { WindowSpan(startMs: $0.startMs, endMs: $0.endMs) }
    if ProcessInfo.processInfo.environment["TRANSCRIBE_DEBUG_SPANS"] != nil {
        for region in regions {
            log(String(format: "  region %7.2f-%7.2f",
                       Double(region.startMs) / 1000, Double(region.endMs) / 1000))
        }
    }
    let speechMs = regions.reduce(0) { $0 + $1.durationMs }
    log("speech: \(regions.count) regions, \(TimeFormat.short(ms: speechMs)) in \(windows.count) windows")

    let decoded: OfflinePipeline.DecodeReport
    do {
        decoded = try await OfflinePipeline.transcribe(
            source: source, windows: windows, using: asr,
            language: options.language, prompt: prompt
        )
    } catch {
        log("error: transcription failed: \(error.localizedDescription)")
        exit(1)
    }
    tokens = decoded.tokens
    detectedLanguage = decoded.detectedLanguage
    windowLanguages = decoded.windowLanguages
    if decoded.retriedWindows > 0 { log("  \(decoded.retriedWindows) window(s) needed a retry (a lead-in of silence, wider audio or half the window)") }
    if decoded.droppedWindows > 0 { log("  WARNING \(decoded.droppedWindows) window(s) never decoded — audio is missing from this transcript") }
    if options.language == "auto" || options.language == LanguageCatalogue.tagalogEnglish {
        let seen = decoded.windowLanguages.compactMap { $0 }
        let histogram = Dictionary(seen.map { ($0, 1) }, uniquingKeysWith: +)
            .sorted { $0.value > $1.value }
            .map { "\($0.key)×\($0.value)" }
            .joined(separator: " ")
        log("  detected per window: \(histogram)")
    }
}

let decodeMs = Int(Date().timeIntervalSince(decodeStarted) * 1000)
memory.append(.current(stage: "afterDecode"))
log("decoded \(tokens.count) words in \(TimeFormat.short(ms: decodeMs)) "
    + "(RTF \(String(format: "%.3f", Double(decodeMs) / Double(max(1, source.durationMs)))))")
log("model load \(loadMs) ms (not in the RTF)")
let decodeTiming = await timedASR.summary
if let t = decodeTiming {
    log(String(format: "per decode: %d calls, infer RTF %.3f, wall RTF %.3f; infer ms mean %.0f median %.0f p95 %.0f max %d; wall ms mean %.0f p95 %.0f max %d",
               t.calls, t.inferRtf, t.wallRtf, t.meanInferMs, t.medianInferMs, t.p95InferMs,
               t.maxInferMs, t.meanWallMs, t.p95WallMs, t.maxWallMs))
}
func describe(_ c: CommitLatencySummary, clock: String) -> String {
    String(format: "commit latency (%@): %d words, median %.0f ms, mean %.0f, p95 %.0f, max %d, min %d, ahead of audio %d",
           clock, c.words, c.medianMs, c.meanMs, c.p95Ms, c.maxMs, c.minMs, c.aheadOfAudio)
}
if let c = commitLatency.summary { log(describe(c, clock: "audio fed")) }
if let c = commitLatencyWall.summary { log(describe(c, clock: "wall")) }

var spans: [SpeakerSpan] = []
var roster: [SpeakerLabel] = []
if options.diarizationMode.performsDiarization {
    do {
        try await engines.prepareDiarizer { message, _ in log("  \(message)") }
        let diarizeStarted = Date()
        let raw = try await engines.diarize(
            source, speechRegions: offlineRegions, mode: options.diarizationMode
        )
        if ProcessInfo.processInfo.environment["TRANSCRIBE_DEBUG_SPANS"] != nil {
            for span in raw.sorted(by: { $0.startMs < $1.startMs }) {
                log(String(format: "  span %7.2f-%7.2f %@ q=%.2f",
                           Double(span.startMs) / 1000, Double(span.endMs) / 1000,
                           span.speakerId, span.quality ?? -1))
            }
        }
        let normalized = SegmentMerger.normalize(raw)
        spans = normalized.spans
        roster = normalized.roster
        log("speakers: \(roster.count) in "
            + "\(TimeFormat.short(ms: Int(Date().timeIntervalSince(diarizeStarted) * 1000)))")
    } catch {
        log("speaker identification unavailable: \(error.localizedDescription)")
    }
    await engines.releaseDiarizer()
}

let segments = SegmentMerger.segments(from: tokens, spans: spans)
let document = MeetingDocument(
    id: UUID(),
    title: audioURL.deletingPathExtension().lastPathComponent,
    kind: options.diarizationMode.performsDiarization ? .meeting : .recording,
    createdAt: Date(),
    durationMs: source.durationMs,
    language: detectedLanguage ?? options.language,
    modelId: modelId,
    audioFileName: audioURL.lastPathComponent,
    speakers: roster,
    segments: segments
)

let rendered = Exporter.render(options.format, document: document)
if let output = options.output {
    do {
        try rendered.write(to: output, atomically: true, encoding: .utf8)
    } catch {
        log("error: could not write \(output.path): \(error.localizedDescription)")
        exit(1)
    }
    log("wrote \(output.path)")
} else {
    print(rendered)
}

let hypothesis = segments.map(\.displayText).joined(separator: " ")
let mode = options.live ? (options.realtime ? "live-realtime" : "live") : "offline"
var settings: [String: String] = [
    "diarization": options.diarizationMode.rawValue,
    "roomMode": String(options.roomMode),
    "styleHint": String(options.styleHint),
]
if let lane = options.lane { settings["lane"] = lane.rawValue }
if let config = liveConfig {
    settings["hopMs"] = String(config.hopMs)
    settings["contextMs"] = String(config.contextMs)
    settings["preRollMs"] = String(config.preRollMs)
    settings["adaptiveHop"] = String(config.adaptiveHop)
    settings["minHopMs"] = String(config.minHopMs)
    settings["silenceBoundaryMs"] = String(config.silenceBoundaryMs)
    settings["headTolerance"] = String(config.headTolerance)
    settings["headMinRun"] = String(config.headMinRun)
}
let provenance = RunProvenance(
    label: options.label ?? modelId,
    modelId: .available(modelId),
    modelRevision: options.modelRevision.map { .available($0) }
        ?? EvaluationProvenance.modelRevision(modelId: modelId, modelsDirectory: options.models),
    hardware: .available(EvaluationProvenance.hardware),
    inference: .available(InferenceSettings(mode: mode, language: options.language, prompt: prompt,
                                            settings: settings)),
    toolVersion: options.build.map { .available($0) } ?? .unavailable(reason: "no --build given"))

var wer: Double?
var evaluation: ItemScore?
if let referenceURL = options.reference, let config = evaluationConfig, let reference = evaluationReference {
    // A plain-text reference is scored exactly as before by the legacy scorer.
    // A JSON reference (times, speakers, languages) gives the legacy scorer its
    // joined text, so `wer` never scores JSON syntax as words.
    let legacyText: String
    if referenceURL.pathExtension.lowercased() == "json" {
        legacyText = reference.rawText
    } else {
        do {
            legacyText = try String(contentsOf: referenceURL, encoding: .utf8)
        } catch {
            log("error: could not read \(referenceURL.path): \(error.localizedDescription)")
            exit(1)
        }
    }
    let score = WordErrorRate.score(reference: legacyText, hypothesis: hypothesis)
    wer = score
    log(String(format: "WER %.4f (%.1f%%)", score, score * 100))
    let scored = Evaluator.score(reference: reference,
                                 hypothesis: EvaluationHypothesis(text: hypothesis, words: tokens),
                                 config: config)
    evaluation = scored
    func pct(_ m: MetricValue) -> String { m.value.map { String(format: "%.2f%%", $0 * 100) } ?? "unavailable" }
    log("evaluation (\(config.scoring.id) v\(config.scoring.version)): WER \(pct(scored.wer)) "
        + "(S \(scored.words.substitutions) D \(scored.words.deletions) I \(scored.words.insertions) "
        + "N \(scored.words.referenceLength)), CER \(pct(scored.cer))"
        + (scored.missingSpeech.value.map { ", missing speech \(pct($0.missingShare))" } ?? ""))
}

memory.append(.current(stage: "end"))
let performance = performanceSummary(mode: mode, decodeMs: decodeMs, durationMs: source.durationMs,
                                     commitLatency: commitLatency.summary,
                                     commitLatencyWall: commitLatencyWall.summary, memory: memory)
if let config = evaluationConfig, let reference = evaluationReference,
   options.evalJSON != nil || options.evalMarkdown != nil {
    let report = CorpusEvaluation.evaluate(
        corpusId: options.corpusId ?? "single:\(itemId)",
        inputs: [CorpusItemInput(item: CorpusManifest.Item(id: itemId, audio: audioURL.path),
                                 reference: .success(reference),
                                 hypothesis: .success(EvaluationHypothesis(text: hypothesis, words: tokens)),
                                 performance: performance)],
        system: provenance, config: config)
    writeReport(report, markdown: EvaluationMarkdown.render(report),
                json: options.evalJSON, markdown: options.evalMarkdown)
}
if let jsonURL = options.json {
    let report = RunReport(
        audio: audioURL.path,
        mode: mode,
        model: modelId,
        language: options.language,
        detectedLanguage: detectedLanguage,
        windowLanguages: windowLanguages,
        durationMs: source.durationMs,
        decodeMs: decodeMs,
        rtf: Double(decodeMs) / Double(max(1, source.durationMs)),
        wordCount: tokens.count,
        transcript: hypothesis,
        words: tokens,
        wer: wer,
        live: liveStats,
        config: liveConfig,
        loadMs: loadMs,
        decodeTiming: decodeTiming,
        commitLatency: commitLatency.summary,
        commitLatencyWall: commitLatencyWall.summary,
        memory: memory,
        windows: windowSpans.isEmpty ? nil : windowSpans,
        evaluation: evaluation,
        liveTrace: options.liveTrace ? liveReplayTrace : nil,
        provenance: provenance,
        performance: performance
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        try FileManager.default.createDirectory(at: jsonURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try encoder.encode(report).write(to: jsonURL)
        log("wrote \(jsonURL.path)")
    } catch {
        log("error: could not write \(jsonURL.path): \(error.localizedDescription)")
        exit(1)
    }
}

// The line used to read "peak memory N MB". N was `phys_footprint` read once, at
// exit: the footprint at that instant, not a peak, and not model residency.
let atExit = memory.last ?? .current(stage: "end")
log("memory (one process, not model residency): footprint at exit \(atExit.physFootprintMB) MB, "
    + "lifetime peak footprint \(atExit.lifetimePeakFootprintMB) MB, "
    + "resident \(atExit.residentMB) MB; after model load \(memory.first { $0.stage == "afterModelLoad" }?.physFootprintMB ?? 0) MB "
    + "(before \(memory.first { $0.stage == "beforeModelLoad" }?.physFootprintMB ?? 0) MB)")
log("neural engine memory owned by this process, NOT in the footprint: \(atExit.neuralMB) MB now, "
    + "\(atExit.neuralPeakMB) MB peak; after model load "
    + "\(memory.first { $0.stage == "afterModelLoad" }?.neuralMB ?? 0) MB "
    + "(before \(memory.first { $0.stage == "beforeModelLoad" }?.neuralMB ?? 0) MB)")
log("total \(TimeFormat.short(ms: Int(Date().timeIntervalSince(started) * 1000)))")
