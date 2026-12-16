import CoreML
import Foundation
import TranscriberCore
import WhisperKit

/// Language detection and each language's decoder independently ask WhisperKit
/// to encode the same first 30 seconds. Share only that immutable prediction,
/// across the original window’s greedy and sampled attempts. A new lead-in,
/// a wider window or a split starts fresh.
final class WindowEncoder: AudioEncoding {
    private let base: any AudioEncoding
    init(_ base: any AudioEncoding) { self.base = base }
    var embedSize: Int? { base.embedSize }

    // WhisperKit may seek within a request. Match the actual model input, not
    // the request ID or duration. Core ML pads 3,000-column mel rows to
    // a stride of 3,008 on M2. Compare both layout and full backing bytes.
    fileprivate struct Input: Equatable {
        let shape: [NSNumber]
        let strides: [NSNumber]
        let type: MLMultiArrayDataType
        let bytes: Data

        init(_ tensor: MLMultiArray) {
            shape = tensor.shape
            type = tensor.dataType
            strides = tensor.strides
            bytes = tensor.withUnsafeBytes { Data($0) }
        }
    }

    // Access is locked even when child tasks inherit the binding. The model
    // output is only ever read by WhisperKit's language and text decoders.
    final class Window: @unchecked Sendable {
        fileprivate let lock = NSLock()
        fileprivate var first: (WindowEncoder, Input, MLMultiArray)?
    }

    @TaskLocal static var window: Window?

    // Only bilingual routing consistently needs a second encode. Avoid
    // retaining a prediction speculatively in single-language recordings.
    static func makeWindow(for language: String) -> Window? {
        language == LanguageCatalogue.tagalogEnglish ? Window() : nil
    }

    func encodeFeatures(_ features: any FeatureExtractorOutputType) async throws -> (any AudioEncoderOutputType)? {
        guard let window = Self.window, let tensor = features as? MLMultiArray else {
            return try await base.encodeFeatures(features)
        }
        try Task.checkCancellation()
        let input = Input(tensor)
        if let (encoder, previous, output) = window.lock.withLock({ window.first }),
           encoder === self, previous == input {
            return output
        }
        let result = try await base.encodeFeatures(features)
        if let output = result as? MLMultiArray {
            window.lock.withLock {
                if window.first == nil { window.first = (self, input, output) }
            }
        }
        return result
    }
}
