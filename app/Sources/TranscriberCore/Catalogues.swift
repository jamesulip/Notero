import Foundation

/// Selectable models.
///
/// The names in WhisperKit's zoo are actively misleading, so every entry
/// carries what the model actually *is* rather than what it is called.
public struct ModelOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let detail: String
    public let approxMB: Int
    public let multilingual: Bool
    public let recommended: Bool

    public var sizeLabel: String {
        approxMB >= 1024
            ? String(format: "%.1f GB", Double(approxMB) / 1024)
            : "\(approxMB) MB"
    }
}

public enum ModelCatalogue {
    public static let all: [ModelOption] = [
        ModelOption(
            id: "openai_whisper-large-v3-v20240930_turbo",
            label: "large-v3-turbo",
            detail: "OpenAI's turbo model: large-v3 with the decoder pruned from "
                  + "32 layers to 4. Same encoder, ~809M parameters.",
            approxMB: 1638, multilingual: true, recommended: true),
        ModelOption(
            id: "openai_whisper-large-v3-v20240930_626MB",
            label: "large-v3-turbo (quantized)",
            detail: "The same turbo model, quantized. Faster and lighter; the "
                  + "accuracy cost on Tagalog is unmeasured.",
            approxMB: 626, multilingual: true, recommended: false),
        ModelOption(
            id: "openai_whisper-large-v3_turbo",
            label: "large-v3 (full, not turbo)",
            detail: "Full 1.5B large-v3. The `_turbo` suffix here is a WhisperKit "
                  + "compute variant, NOT the turbo model — its decoder is 5.3x "
                  + "heavier. Expected to be more accurate; unmeasured on Taglish "
                  + "in this project. Far slower per hop.",
            approxMB: 3195, multilingual: true, recommended: false),
        ModelOption(
            id: "openai_whisper-medium",
            label: "medium",
            detail: "Multilingual and much lighter. Expect a real accuracy drop "
                  + "on Taglish.",
            approxMB: 1530, multilingual: true, recommended: false),
        ModelOption(
            id: "openai_whisper-small",
            label: "small",
            detail: "Fastest multilingual option. Useful for checking the "
                  + "pipeline, not for transcripts you intend to keep.",
            approxMB: 483, multilingual: true, recommended: false),
        ModelOption(
            id: "distil-whisper_distil-large-v3_turbo",
            label: "distil-large-v3 (English only)",
            detail: "English-only. On Tagalog it will translate rather than "
                  + "transcribe.",
            approxMB: 600, multilingual: false, recommended: false),
    ]

    public static let defaultModel = "openai_whisper-large-v3-v20240930_turbo"

    public static func option(_ id: String) -> ModelOption? {
        all.first { $0.id == id }
    }

    /// WhisperKit lays models out under <base>/models/<repo>/<model-id>/.
    public static func directory(for id: String, modelsDirectory: URL) -> URL {
        modelsDirectory.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(id)",
                                               isDirectory: true)
    }

    /// The decoder folder's presence is a hint, not proof that the download finished:
    /// WhisperKit fetches the file names as a `Set`, so the order is random and the
    /// decoder can be the first thing on disk (QA, FINDINGS 35). The loader does not
    /// rely on it. A folder that is missing or truncated makes the load throw, and the
    /// fallback then takes the download path.
    public static func isDownloaded(_ id: String, modelsDirectory: URL) -> Bool {
        let path = directory(for: id, modelsDirectory: modelsDirectory)
            .appendingPathComponent("TextDecoder.mlmodelc")
        return FileManager.default.fileExists(atPath: path.path)
    }

    /// Bytes on disk for a downloaded model, or nil when it is not there.
    public static func sizeOnDisk(_ id: String, modelsDirectory: URL) -> Int64? {
        let root = directory(for: id, modelsDirectory: modelsDirectory)
        guard FileManager.default.fileExists(atPath: root.path),
              let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
        else { return nil }
        var total: Int64 = 0
        for case let file as URL in files {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}

public struct LanguageOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let note: String
    public let isAutoDetect: Bool
}

/// Tagalog is forced by default. Auto-detect on Taglish resolves elsewhere and
/// the model starts *translating* -- on a Taglish fixture it reported
/// Indonesian, because it hears the voice rather than reading the script. So it
/// is offered, listed last, and flagged.
public enum LanguageCatalogue {
    /// An app setting. Never pass this identifier to a model as a language token.
    public static let tagalogEnglish = "tl-en"

    public static let all: [LanguageOption] = [
        LanguageOption(id: tagalogEnglish, label: "Tagalog + English",
                       note: "Experimental. Switches between Tagalog and English. For frequent switches within a sentence, use Tagalog / Taglish to reduce unwanted translation.",
                       isAutoDetect: false),
        LanguageOption(id: "tl", label: "Tagalog / Taglish",
                       note: "Forced Tagalog. The app writes code-switched English as the speaker said it.",
                       isAutoDetect: false),
        LanguageOption(id: "en", label: "English", note: "", isAutoDetect: false),
        LanguageOption(id: "id", label: "Indonesian", note: "", isAutoDetect: false),
        LanguageOption(id: "ms", label: "Malay", note: "", isAutoDetect: false),
        LanguageOption(id: "zh", label: "Chinese", note: "", isAutoDetect: false),
        LanguageOption(id: "ja", label: "Japanese", note: "", isAutoDetect: false),
        LanguageOption(id: "ko", label: "Korean", note: "", isAutoDetect: false),
        LanguageOption(id: "es", label: "Spanish", note: "", isAutoDetect: false),
        LanguageOption(id: "fr", label: "French", note: "", isAutoDetect: false),
        LanguageOption(id: "de", label: "German", note: "", isAutoDetect: false),
        LanguageOption(id: "pt", label: "Portuguese", note: "", isAutoDetect: false),
        LanguageOption(id: "ar", label: "Arabic", note: "", isAutoDetect: false),
        LanguageOption(id: "hi", label: "Hindi", note: "", isAutoDetect: false),
        LanguageOption(id: "vi", label: "Vietnamese", note: "", isAutoDetect: false),
        LanguageOption(id: "th", label: "Thai", note: "", isAutoDetect: false),
        LanguageOption(id: "auto", label: "Auto-detect",
                       note: "Not recommended for Taglish. The decoder selects a "
                           + "language for each window, and it can translate "
                           + "instead of transcribe.",
                       isAutoDetect: true),
    ]

    public static let defaultLanguage = "tl"

    public static func option(_ id: String) -> LanguageOption? {
        all.first { $0.id == id }
    }
}

/// The three choices offered in Settings.
///
/// A tier is a *promise about speed*, not a model name -- which is the point.
/// The benchmark measures the tiers on this machine and recommends one, so the
/// UI never has to mention `openai_whisper-large-v3-v20240930_turbo` to anyone.
/// The recommendation selects a tier; it does not re-point a tier at a
/// different model id.
public enum ModelTier: String, CaseIterable, Identifiable, Sendable, Codable {
    case fast, balanced, best

    /// Accepts the name this tier had before it was called `best`.
    ///
    /// The raw value is what `UserDefaults`, a saved `BenchmarkReport` and the
    /// `--tier` flag all carry, thus a Mac that stored `accurate` must still
    /// read back as a tier rather than as nothing. `Codable` and
    /// `AppSettings` both reach this initializer, so one line covers all of
    /// them. It was renamed because "Accurate" states a property of the
    /// transcript that this project has never measured; "Best" names a
    /// position on the speed ladder instead. docs/MODELS.md holds the
    /// measured-against-inferred table.
    public init?(rawValue: String) {
        switch rawValue {
        case "fast": self = .fast
        case "balanced": self = .balanced
        case "best", "accurate": self = .best
        default: return nil
        }
    }

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .fast: return "Fast"
        case .balanced: return "Balanced"
        case .best: return "Best"
        }
    }

    public var summary: String {
        switch self {
        case .fast:
            return "Quantized turbo. The lowest latency and the smallest memory "
                 + "use. The accuracy cost on Taglish is not measured."
        case .balanced:
            return "large-v3-turbo. The default: the full large-v3 encoder with a "
                 + "4-layer decoder, which keeps live transcription in real time."
        case .best:
            return "Full large-v3. The largest model here, at about 5 times the "
                 + "decode cost per window. For a second transcription of a "
                 + "finished recording, and not for the live path. This project "
                 + "has not measured its accuracy against Balanced."
        }
    }

    /// The tier-to-model mapping.
    ///
    /// **Nothing overrides this today.** `Settings.overrides` can hold a
    /// per-tier id, but no code writes it: the benchmark recommends a tier and
    /// the user picks one, and neither re-points a tier at a different model.
    ///
    /// The `best` weights are ~3.2 GB and are not part of the first-start
    /// download, thus selecting that tier fetches them and pays the one-time
    /// CoreML compile that docs/BENCHMARKS.md records.
    public var defaultModelId: String {
        switch self {
        case .fast: return "openai_whisper-large-v3-v20240930_626MB"
        case .balanced: return ModelCatalogue.defaultModel
        case .best: return "openai_whisper-large-v3_turbo"
        }
    }

    /// Whether this tier is sane to run on the live path on an M2 Pro.
    ///
    /// `best` is not: a 15 s window costs multiples of the 1.5 s hop, so
    /// every hop would be dropped and the commit policy would never see two
    /// consecutive passes.
    public var suitableForLive: Bool { self != .best }
}

/// How much speaker-identification work to do after transcription.
///
/// The first FluidAudio pass already finds turns and speaker clusters. The
/// accurate mode then extracts a fresh embedding for every turn and clusters
/// them again, fixing similar voices that shared an internal 10-second chunk.
/// That second pass is valuable, but on a multi-hour recording it is also a
/// substantial, optional tail after the transcript itself is complete.
public enum DiarizationMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case off, fast, accurate

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .fast: return "Fast"
        case .accurate: return "Accurate"
        }
    }

    public var summary: String {
        switch self {
        case .off:
            return "No speaker identification. The transcript is ready as soon as the speech recognition is complete."
        case .fast:
            return "One speaker pass. Much shorter on a long recording, but the app can merge similar voices."
        case .accurate:
            return "Checks each speaker turn a second time. The best labels, with a longer pass after the transcription."
        }
    }

    public var performsDiarization: Bool { self != .off }
}
