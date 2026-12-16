import Foundation

public struct VadState: Equatable, Sendable {
    public var lastLevel: Float = 0
    public var speechMs: Int = 0
    public var trailingSilenceMs: Int = 0
    public var frames: Int = 0
}

/// Energy-based voice activity detection.
///
/// The fallback used when FluidAudio's Silero VAD cannot be loaded -- see
/// `VADEngine`, which prefers the neural detector and drops to this one. Silero
/// is markedly better in noise, but the two jobs VAD does here -- skipping
/// inference during silence, and ending a segment after trailing silence -- are
/// both threshold decisions that energy handles acceptably in a quiet room.
/// `speechThreshold` is the knob to try first if it misfires.
///
/// Frames are 32 ms to match what Silero consumes, so the two are
/// interchangeable behind this interface.
public final class EnergyVoiceActivity {
    public static let frameSamples = 512          // 32 ms at 16 kHz
    public static let frameMs = 32

    /// RMS above which a frame counts as speech. Roughly -34 dBFS.
    public var speechThreshold: Float

    private var buffer: [UInt8] = []
    private var leftover: [Float] = []
    private var state = VadState()

    public init(speechThreshold: Float = 0.02) {
        self.speechThreshold = speechThreshold
    }

    public var current: VadState { state }

    public func reset() {
        buffer.removeAll()
        leftover.removeAll()
        state = VadState()
    }

    /// Resets the speech tally without disturbing anything else. Called after a
    /// boundary flush so the next segment is measured from zero.
    public func clearSpeechCounter() {
        state.speechMs = 0
    }

    /// Float entry point. The neural detector consumes floats, so the fallback
    /// has to as well or the two would need different call sites.
    ///
    /// Mirrors the Data path: append first, then drain whole frames from the
    /// head. Scoring the new samples immediately and the carried remainder
    /// afterwards would feed the detector audio out of chronological order,
    /// corrupting `trailingSilenceMs` -- the value segment boundaries hang on.
    @discardableResult
    public func push(_ samples: [Float]) -> VadState {
        leftover.append(contentsOf: samples)
        var start = 0
        while leftover.count - start >= Self.frameSamples {
            var sum: Float = 0
            for sample in leftover[start..<(start + Self.frameSamples)] { sum += sample * sample }
            consume(sum)
            start += Self.frameSamples
        }
        if start > 0 { leftover.removeFirst(start) }
        return state
    }

    private func consume(_ sumSquares: Float) {
        let rms = (sumSquares / Float(Self.frameSamples)).squareRoot()
        state.lastLevel = rms
        state.frames += 1
        if rms >= speechThreshold {
            state.speechMs += Self.frameMs
            state.trailingSilenceMs = 0
        } else {
            state.trailingSilenceMs += Self.frameMs
        }
    }

    @discardableResult
    public func push(_ pcm: Data) -> VadState {
        buffer.append(contentsOf: pcm)
        let frameBytes = Self.frameSamples * 2
        var start = 0
        while buffer.count - start >= frameBytes {
            var sum: Float = 0
            for index in stride(from: start, to: start + frameBytes, by: 2) {
                let bits = UInt16(buffer[index]) | (UInt16(buffer[index + 1]) << 8)
                let sample = Float(Int16(bitPattern: bits)) / 32768.0
                sum += sample * sample
            }
            consume(sum)
            start += frameBytes
        }
        if start > 0 { buffer.removeFirst(start) }
        return state
    }
}
