import AVFoundation
import XCTest
@testable import TranscriberEngine

final class TakePlayerTests: XCTestCase {
    func testPlaybackUsesStandardMonoFormatAndPreservesSignedSamples() throws {
        let pcm = Data([0, 128, 0, 0, 255, 127, 42])
        let buffer = try XCTUnwrap(TakePlayer.playbackBuffer(pcm))
        XCTAssertTrue(buffer.format.isStandard)
        XCTAssertEqual(buffer.format.sampleRate, 16_000)
        XCTAssertEqual(buffer.format.channelCount, 1)
        XCTAssertEqual(buffer.frameLength, 3)
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        XCTAssertEqual(Array(UnsafeBufferPointer(start: samples, count: 3)), [-1, 0, 32767.0 / 32768.0])
    }

    func testIncompleteSampleHasNoPlayableFrames() {
        XCTAssertNil(TakePlayer.playbackBuffer(Data()))
        XCTAssertNil(TakePlayer.playbackBuffer(Data([0])))
    }
}
