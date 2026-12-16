import Foundation
import TranscriberCore
import WhisperKit

/// WhisperKit behind `SpeechRecognizing`.
///
/// The model id matters more than it looks. WhisperKit's `_turbo` suffix marks
/// a *compute variant*, not OpenAI's large-v3-turbo -- that one is published
/// under its September 2024 date stamp. `openai_whisper-large-v3_turbo` is full
/// 1.5B large-v3 with a decoder 5.3x heavier, which in a loop that re-decodes
/// the whole window every hop is the difference between real-time and not.
public actor WhisperEngine: SpeechRecognizing {

    /// Builds a ready WhisperKit for a model id, downloading it first if it is
    /// not on disk. A seam: a test can stand in for the 1.6 GB load.
    typealias PipelineFactory = @Sendable (
        _ model: String, _ modelsDirectory: URL, _ progress: ProgressReport?
    ) async throws -> sending WhisperKit

    private let modelsDirectory: URL
    private let makePipeline: PipelineFactory
    private var pipeline: WhisperKit?
    private var currentModel: String?
    public private(set) var loadMs: Int = 0

    /// How a load that other callers waited on ended, as each of them sees it.
    private enum LoadOutcome {
        case loaded
        /// The load failed. The failure belongs to callers that asked for the
        /// same model.
        case failed(Error)
        /// The caller that was running the load was cancelled. That says
        /// nothing about the callers waiting behind it, which load for
        /// themselves.
        case ownerCancelled
    }

    private struct Waiter {
        var id: Int
        var continuation: CheckedContinuation<LoadOutcome, Error>
    }

    /// The load in progress, and the callers waiting for it.
    private struct LoadInFlight {
        var model: String
        var waiters: [Waiter] = []
    }
    private var inFlight: LoadInFlight?
    private var nextWaiterId = 0

    /// Counts releases. A switch that fails puts the old model back only if no
    /// release happened while it was loading.
    private var releases = 0

    public init(modelsDirectory: URL) {
        self.modelsDirectory = modelsDirectory
        self.makePipeline = Self.loadPipeline
    }

    init(modelsDirectory: URL, makePipeline: @escaping PipelineFactory) {
        self.modelsDirectory = modelsDirectory
        self.makePipeline = makePipeline
    }

    public var loadedModel: String? { currentModel }

    /// Callers parked behind the load in progress. For tests.
    var waitingLoads: Int { inFlight?.waiters.count ?? 0 }

    // MARK: - Lifecycle

    /// Loads `model`, once.
    ///
    /// The `pipeline` guard below only sees a *finished* load, and a load takes
    /// seconds to minutes (the first compile of a model took 284 s). The actor
    /// is re-entered at every `await`, so a second call that arrived while the
    /// first was still loading found `pipeline == nil` and started a second
    /// 1.6 GB load of the same model: the launch warm-up and a Dock-drop import
    /// can both ask within that window. A call for the model that is loading now
    /// waits for that load and shares its result; a call for a different model
    /// waits its turn, because two loads at once cannot both leave `pipeline`
    /// as the caller asked.
    public func load(model: String, progress: ProgressReport?) async throws {
        // Not a cancellable load: once a load has started it runs to its end.
        // This only refuses to start one for a caller that has already gone.
        try Task.checkCancellation()
        while true {
            if pipeline != nil, currentModel == model { return }
            guard let running = inFlight else { break }
            // Throws only if *this* caller is cancelled while it waits.
            switch try await waitForLoad() {
            case .failed(let error):
                // The failure belongs to whoever asked for that model.
                if running.model == model { throw error }
            case .loaded:
                if running.model == model, pipeline != nil, currentModel == model {
                    progress?("Ready", 1)
                }
            case .ownerCancelled:
                break
            }
        }

        inFlight = LoadInFlight(model: model)
        // The model being replaced is released BEFORE the new one loads. Holding
        // it until the switch succeeded meant both were resident at the peak:
        // 2458 MB of Neural Engine memory for Balanced to Fast (1580 MB for
        // Balanced alone), and 4581 MB for Balanced to Best (3000 MB for Best
        // alone). On a 16 GB Mac that is wired memory, which the system can
        // neither compress nor swap. Nothing
        // is given up: `pipeline` is nil while the new model loads either way, so
        // no decode could have used the old one. A failed switch loads the old
        // model again, from the compile cache.
        let replacedName = currentModel
        let releasesAtStart = releases
        pipeline = nil
        currentModel = nil

        let started = Date()
        do {
            let loaded = try await makePipeline(model, modelsDirectory, progress)
            install(loaded, model: model)
            loadMs = Int(Date().timeIntervalSince(started) * 1000)
            progress?("Ready", 1)
            finishLoad(.loaded)
        } catch {
            // Leave the working model in place rather than no model at all --
            // a failed switch should not take the session down with it. Not if
            // it was released while this loaded: that is someone's decision, and
            // a failure does not undo it. The reload is one attempt, quiet; if it
            // fails too (or the caller was cancelled and the reload with it) the
            // engine is empty and the next `load` starts clean.
            if let replacedName, releases == releasesAtStart,
               let back = try? await makePipeline(replacedName, modelsDirectory, nil),
               releases == releasesAtStart, pipeline == nil {
                install(back, model: replacedName)
            }
            // A cancelled owner may report its cancellation as another error
            // (a URLSession task, a Core ML wrapper), so the task is asked too.
            let cancelled = error is CancellationError || Task.isCancelled
            finishLoad(cancelled ? .ownerCancelled : .failed(error))
            throw error
        }
    }

    private func install(_ kit: WhisperKit, model: String) {
        kit.audioEncoder = WindowEncoder(kit.audioEncoder)
        pipeline = kit
        currentModel = model
    }

    /// Parks the caller behind the load in progress. A caller that is cancelled
    /// while parked leaves at once; it used to stay until the load finished, which
    /// for a first compile is minutes, and `setLiveActive` waits on the job that
    /// it belongs to.
    private func waitForLoad() async throws -> LoadOutcome {
        let id = nextWaiterId
        nextWaiterId += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Runs on the actor before any suspension, so `inFlight` is still
                // the load that was seen a line ago.
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    inFlight?.waiters.append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.abandonWait(id) }
        }
    }

    private func abandonWait(_ id: Int) {
        guard let index = inFlight?.waiters.firstIndex(where: { $0.id == id }),
              let waiter = inFlight?.waiters.remove(at: index) else { return }
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func finishLoad(_ outcome: LoadOutcome) {
        let waiters = inFlight?.waiters ?? []
        inFlight = nil
        for waiter in waiters { waiter.continuation.resume(returning: outcome) }
    }

    /// The configuration that loads a model already on disk straight from its
    /// folder, or nil when the model is not there.
    ///
    /// With `download: true` and no folder, WhisperKit asks the Hub which files
    /// the model has and checks each against the disk on every load, whether or
    /// not anything is missing. On the Mac mini M2 Pro that cost 7 s of an 8.7 s
    /// load of a model that was already complete, and it needs the network for a
    /// model that is local. Handed the folder it loads in 1.6 s with the same
    /// 1580 MB on the Neural Engine and the same transcript.
    static func localConfiguration(model: String, modelsDirectory: URL) -> WhisperKitConfig? {
        guard ModelCatalogue.isDownloaded(model, modelsDirectory: modelsDirectory) else { return nil }
        let folder = ModelCatalogue.directory(for: model, modelsDirectory: modelsDirectory)
        return WhisperKitConfig(
            model: model,
            downloadBase: modelsDirectory,
            modelFolder: folder.path,
            verbose: false,
            prewarm: true,
            load: true,
            download: false
        )
    }

    private static func loadPipeline(model: String, modelsDirectory: URL,
                                     progress: ProgressReport?) async throws -> sending WhisperKit {
        let option = ModelCatalogue.option(model)
        let label = option?.label ?? model

        if let local = localConfiguration(model: model, modelsDirectory: modelsDirectory) {
            progress?("Loading \(label)…", nil)
            do {
                return try await WhisperKit(local)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A folder that is damaged or missing a file: fall through to the
                // path that asks the Hub, which downloads whatever is missing.
            }
        }

        let known = ModelCatalogue.isDownloaded(model, modelsDirectory: modelsDirectory)
        if !known {
            // Fetched separately first: the combined download-and-load
            // path reports nothing until the weights are on disk, and a
            // 1.6 GB wait behind a spinner reads as a hang.
            let title = "Downloading \(label) (\(option?.sizeLabel ?? "~1.6 GB"))…"
            progress?(title, 0)
            _ = try await WhisperKit.download(variant: model, downloadBase: modelsDirectory) { report in
                progress?(title, report.fractionCompleted)
            }
        }
        progress?("Loading \(label)…", nil)
        let config = WhisperKitConfig(
            model: model,
            downloadBase: modelsDirectory,
            verbose: false,
            prewarm: true,
            load: true,
            download: true
        )
        return try await WhisperKit(config)
    }

    public func unload() {
        pipeline = nil
        currentModel = nil
        releases += 1
        loadMs = 0
    }

    // MARK: - Inference

    /// Where WhisperKit's temperature ladder starts and how long it is.
    struct Sampling: Equatable {
        var temperature: Float
        var fallbackCount: Int
    }

    /// The standard ladder, and the two halves of it that the offline pass runs
    /// separately.
    ///
    /// Attempt 0 is greedy. A retry warms the sampler: the failure being
    /// retried is a window whose greedy first token looked improbable, and
    /// repeating the same deterministic decode would fail identically.
    ///
    /// Zero fallbacks on a request that is allowed to fall back is silent data
    /// loss: WhisperKit discards any window whose first token looks improbable,
    /// and with nothing to fall back to the window returns empty rather than
    /// being retried. Sliding windows start mid-word every hop, so this fires
    /// often -- measured at 37% of hops with no fallbacks, 16% with two.
    /// `.greedyOnly` is for a caller that retries on its own.
    static func sampling(for request: ASRRequest) -> Sampling {
        let attempt = request.decodeAttempt
        switch request.sampling {
        case .standard:
            return Sampling(temperature: Float(attempt) * 0.2, fallbackCount: 2 + attempt * 2)
        case .greedyOnly:
            return Sampling(temperature: 0, fallbackCount: 0)
        case .resampleOnly:
            // The standard ladder at attempt 0 is temperatures 0, 0.2, 0.4;
            // this is 0.2, 0.4. Later attempts never started at 0.
            return attempt == 0
                ? Sampling(temperature: 0.2, fallbackCount: 1)
                : Sampling(temperature: Float(attempt) * 0.2, fallbackCount: 2 + attempt * 2)
        }
    }

    /// WhisperKit 1.1 returns the winning language token's log probability.
    /// A weak English guess on mixed speech can turn Tagalog into a translation.
    /// Keep the usual Taglish decoder unless English wins with high confidence.
    static func bilingualLanguage(winner: String, logProbability: Float?) -> String {
        guard winner == "en", let p = logProbability, p.isFinite,
              p <= 0, p >= log(Float(0.9)) else { return "tl" }
        return "en"
    }

    /// English can win the language check even while Whisper is translating
    /// mixed speech. Require evidence from the words as well as the language
    /// token. Prefer the Taglish pass when it recovers more confident words.
    static func acceptsEnglish(_ output: ASROutput) -> Bool {
        guard output.quality?.passedGates != false,
              let confidence = output.tokens.meanConfidence else { return false }
        return confidence >= 0.75
    }

    public func transcribe(_ request: ASRRequest) async throws -> ASROutput {
        if WindowEncoder.window == nil, let window = WindowEncoder.makeWindow(for: request.language) {
            return try await WindowEncoder.$window.withValue(window) {
                try await recognize(request)
            }
        }
        return try await recognize(request)
    }

    private func recognize(_ request: ASRRequest) async throws -> ASROutput {
        guard let pipeline else { throw EngineError.modelNotLoaded }
        guard !request.samples.isEmpty else {
            return ASROutput(tokens: [], audioMs: 0, inferMs: 0,
                             detectedLanguage: request.language)
        }

        var options = DecodingOptions()
        options.verbose = false
        options.task = .transcribe
        options.skipSpecialTokens = true
        options.wordTimestamps = request.wordTimestamps
        options.withoutTimestamps = false
        options.chunkingStrategy = nil
        let sampling = Self.sampling(for: request)
        options.temperature = sampling.temperature
        options.temperatureIncrementOnFallback = 0.2
        options.temperatureFallbackCount = sampling.fallbackCount

        let started = Date()
        if request.language == LanguageCatalogue.tagalogEnglish {
            guard pipeline.textDecoder.isModelMultilingual else {
                throw EngineError.backendUnavailable("Choose a multilingual model for Tagalog + English.")
            }
            try Task.checkCancellation()
            // The audio-array overload is spelled detectLangauge in WhisperKit 1.1.
            let guess = try? await pipeline.detectLangauge(audioArray: request.samples)
            try Task.checkCancellation()
            options.detectLanguage = false
            options.language = Self.bilingualLanguage(winner: guess?.language ?? "",
                                                       logProbability: guess?.langProbs["en"])
        } else if request.language == "auto" {
            // Auto-detect resolves Taglish elsewhere and starts translating; on
            // a Taglish fixture it reported Indonesian, because it hears the
            // voice rather than reading the script.
            options.detectLanguage = true
            options.language = nil
        } else {
            options.detectLanguage = false
            options.language = request.language
        }
        if let prompt = request.prompt, !prompt.isEmpty,
           let promptTokens = pipeline.tokenizer?.encode(text: " " + prompt) {
            options.promptTokens = promptTokens
            options.usePrefillPrompt = true
        }

        var output = try await decode(request.samples, using: pipeline, options: options)
        if request.language == LanguageCatalogue.tagalogEnglish, options.language == "en",
           !Self.acceptsEnglish(output) {
            try Task.checkCancellation()
            options.language = "tl"
            let taglish = try await decode(request.samples, using: pipeline, options: options)
            if !taglish.tokens.isEmpty,
               output.tokens.isEmpty || (taglish.tokens.meanConfidence ?? 0) > (output.tokens.meanConfidence ?? 0) {
                output = taglish
            }
        }
        output.inferMs = Int(Date().timeIntervalSince(started) * 1000)
        return output
    }

    private func decode(_ samples: [Float], using pipeline: WhisperKit,
                        options: DecodingOptions) async throws -> ASROutput {
        let results = try await pipeline.transcribe(audioArray: samples, decodeOptions: options)

        var tokens: [Token] = []
        var logProbs: [Double] = []
        // The gates are WhisperKit's own, read back from the segments of the
        // decode it returned. See `DecodeQuality`.
        var worstLogProb = Double.infinity
        var worstCompression = 0.0
        for result in results {
            for segment in result.segments {
                // Whisper reports how sure it is that a window is silence.
                // Above this it is almost always about to invent a sentence.
                if segment.noSpeechProb > 0.85 { continue }
                logProbs.append(Double(segment.avgLogprob))
                if !segment.text.trimmed.isEmpty {
                    worstLogProb = min(worstLogProb, Double(segment.avgLogprob))
                    worstCompression = max(worstCompression, Double(segment.compressionRatio))
                }

                if let words = segment.words, !words.isEmpty {
                    for word in words where !word.word.trimmed.isEmpty {
                        tokens.append(Token(
                            text: word.word,
                            startMs: Int(word.start * 1000),
                            endMs: Int(word.end * 1000),
                            confidence: Double(word.probability)
                        ))
                    }
                } else if !segment.text.trimmed.isEmpty {
                    // A segment with no text is a decode that produced only
                    // special tokens. Emitting it as one word spanning the whole
                    // window would look like a successful empty transcription.
                    tokens.append(Token(
                        text: segment.text,
                        startMs: Int(segment.start * 1000),
                        endMs: Int(segment.end * 1000),
                        confidence: Double(exp(segment.avgLogprob))
                    ))
                }
            }
        }

        let confidence = logProbs.isEmpty
            ? nil
            : min(1, max(0, exp(logProbs.reduce(0, +) / Double(logProbs.count))))
        var quality: DecodeQuality?
        if worstLogProb.isFinite {
            quality = DecodeQuality(
                avgLogProb: worstLogProb,
                compressionRatio: worstCompression,
                isRepetitive: options.compressionRatioThreshold.map { worstCompression > Double($0) } ?? false,
                isLowConfidence: options.logProbThreshold.map { worstLogProb < Double($0) } ?? false
            )
        }
        return ASROutput(tokens: tokens, audioMs: samples.count * 1000 / Audio.sampleRate, inferMs: 0,
                         detectedLanguage: results.first?.language ?? options.language ?? "auto",
                         confidence: confidence, quality: quality)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
