import Foundation

public enum PCM {
    /// Int16 little-endian bytes to normalized floats.
    public static func floats(from pcm: Data) -> [Float] {
        pcm.withUnsafeBytes { floats($0) }
    }

    /// Also used on slices of the mapped WAV. A Data slice can start on
    /// an odd byte, and a truncated recording can end on half a sample.
    static func floats(_ raw: UnsafeRawBufferPointer) -> [Float] {
        let count = raw.count / 2
        return [Float](unsafeUninitializedCapacity: count) { out, initialized in
            for i in 0..<count {
                let sample = raw.loadUnaligned(fromByteOffset: 2 * i, as: Int16.self)
                out[i] = Float(sample.littleEndian) / 32768
            }
            initialized = count
        }
    }

    /// Normalized floats to Int16 little-endian bytes.
    public static func data(from samples: [Float]) -> Data {
        var out = Data(count: samples.count * 2)
        out.withUnsafeMutableBytes { buffer in
            for i in samples.indices {
                let value = Int16(max(-1, min(1, samples[i])) * 32767).littleEndian
                buffer.storeBytes(of: value, toByteOffset: i * 2, as: Int16.self)
            }
        }
        return out
    }
}
