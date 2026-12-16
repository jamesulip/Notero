import CoreML
import TranscriberCore
import WhisperKit
import XCTest
@testable import TranscriberEngine

final class WindowEncoderTests: XCTestCase {
    private final class CountingEncoder: AudioEncoding {
        var embedSize: Int? { 8 }
        var calls = 0
        var returnNil = false
        func encodeFeatures(_ features: any FeatureExtractorOutputType) async throws -> (any AudioEncoderOutputType)? {
            calls += 1
            if returnNil { return nil }
            return try MLMultiArray(shape: [1], dataType: .float32)
        }
    }

    func testReuseIsLimitedToBilingualRouting() {
        XCTAssertNotNil(WindowEncoder.makeWindow(for: LanguageCatalogue.tagalogEnglish))
        for language in [LanguageCatalogue.defaultLanguage, "tl", "en", "auto", "es"] {
            XCTAssertNil(WindowEncoder.makeWindow(for: language))
        }
    }

    private func input(_ shape: [NSNumber] = [1, 2]) throws -> MLMultiArray {
        let tensor = try MLMultiArray(shape: shape, dataType: .float32)
        tensor[0] = 3
        tensor[1] = 5
        return tensor
    }

    func testExactInputOnlyAndOriginalSurvivesOtherSeeks() async throws {
        let base = CountingEncoder()
        let encoder = WindowEncoder(base)
        XCTAssertEqual(encoder.embedSize, base.embedSize)
        try await WindowEncoder.$window.withValue(WindowEncoder.Window()) {
            let original = try input()
            let first = try await encoder.encodeFeatures(original) as? MLMultiArray
            let equal = try await encoder.encodeFeatures(input()) as? MLMultiArray
            XCTAssertNotNil(first)
            XCTAssertTrue(first === equal)
            original[1] = 6
            _ = try await encoder.encodeFeatures(original)
            _ = try await encoder.encodeFeatures(input([2, 1]))
            let bits = try MLMultiArray(shape: [1, 2], dataType: .int32)
            bits[0] = NSNumber(value: Float(3).bitPattern)
            bits[1] = NSNumber(value: Float(5).bitPattern)
            _ = try await encoder.encodeFeatures(bits)
            let retry = try await encoder.encodeFeatures(input()) as? MLMultiArray
            XCTAssertTrue(first === retry)
            XCTAssertEqual(base.calls, 4)
        }
    }

    func testCoreMLPaddedRowsMatchAndLastValueMatters() async throws {
        // Real large-v3-turbo mel rows have 3,000 columns and a 3,008 stride.
        func padded() throws -> MLMultiArray {
            let n = 2 * 3008
            let storage = UnsafeMutablePointer<Float16>.allocate(capacity: n)
            storage.initialize(repeating: 0, count: n)
            return try MLMultiArray(
                dataPointer: storage, shape: [1, 2, 1, 3000], dataType: .float16,
                strides: [6016, 3008, 3008, 1], deallocator: { $0.deallocate() }
            )
        }
        let base = CountingEncoder()
        let encoder = WindowEncoder(base)
        try await WindowEncoder.$window.withValue(WindowEncoder.Window()) {
            let first = try padded()
            let copy = try padded()
            _ = try await encoder.encodeFeatures(first)
            _ = try await encoder.encodeFeatures(copy)
            XCTAssertEqual(base.calls, 1)
            copy[[0, 1, 0, 2999]] = 1
            _ = try await encoder.encodeFeatures(copy)
            XCTAssertEqual(base.calls, 2)
        }
    }

    func testCancellationStillStopsACacheHit() async throws {
        let task = Task {
            let encoder = WindowEncoder(CountingEncoder())
            let tensor = try MLMultiArray(shape: [1], dataType: .float32)
            tensor[0] = 1
            try await WindowEncoder.$window.withValue(WindowEncoder.Window()) {
                _ = try await encoder.encodeFeatures(tensor)
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try await encoder.encodeFeatures(tensor)
            }
        }
        do {
            try await task.value
            XCTFail("A cancelled request returned a cached result")
        } catch is CancellationError {}
    }

    func testNoReuseAcrossModelsOrRequestsOrAfterNil() async throws {
        let base = CountingEncoder()
        let encoder = WindowEncoder(base)
        let other = WindowEncoder(base)
        try await WindowEncoder.$window.withValue(WindowEncoder.Window()) {
            base.returnNil = true
            _ = try await encoder.encodeFeatures(input())
            base.returnNil = false
            _ = try await encoder.encodeFeatures(input())
            _ = try await other.encodeFeatures(input())
            _ = try await encoder.encodeFeatures(input())
            XCTAssertEqual(base.calls, 3)
        }
        try await WindowEncoder.$window.withValue(WindowEncoder.Window()) {
            _ = try await encoder.encodeFeatures(input())
        }
        _ = try await encoder.encodeFeatures(input())
        _ = try await encoder.encodeFeatures(input())
        XCTAssertEqual(base.calls, 6)
    }
}
