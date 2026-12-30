import Foundation

/// Parsing and serialization helpers for H.264 Annex B byte streams.
public enum AnnexB {
    /// Splits an Annex B byte stream into NAL units (without start codes).
    ///
    /// Accepts both 3-byte (`00 00 01`) and 4-byte (`00 00 00 01`) start codes,
    /// additional leading zero bytes, and drops empty units. Trailing zero bytes
    /// are removed from each NAL unit.
    public static func parse(_ data: Data) throws -> [Data] {
        guard !data.isEmpty else { return [] }
        let bytes = [UInt8](data)
        let count = bytes.count

        var nalUnits: [Data] = []
        var payloadStart: Int?

        var index = 2
        while index < count {
            if bytes[index] == 0x01,
               bytes[index - 1] == 0x00,
               bytes[index - 2] == 0x00 {
                var prefixStart = index - 2
                while prefixStart > 0 && bytes[prefixStart - 1] == 0x00 {
                    prefixStart -= 1
                }

                if let start = payloadStart {
                    appendNAL(from: bytes, range: start..<prefixStart, to: &nalUnits)
                } else if prefixStart > 0 {
                    // Non-zero bytes before the first start code are not Annex B.
                    throw MediaError.invalidNAL
                }

                payloadStart = index + 1
            }
            index += 1
        }

        if let start = payloadStart {
            appendNAL(from: bytes, range: start..<count, to: &nalUnits)
        }

        guard !nalUnits.isEmpty else { throw MediaError.invalidNAL }
        return nalUnits
    }

    /// Serializes NAL units in AVCC format: each NAL is prefixed by a 4-byte
    /// big-endian length.
    public static func avcc(from nals: [Data]) -> Data {
        let capacity = nals.reduce(0) { $0 + 4 + $1.count }
        var result = Data()
        result.reserveCapacity(capacity)
        for nal in nals {
            let length = UInt32(nal.count)
            var bigEndianLength = length.bigEndian
            withUnsafeBytes(of: &bigEndianLength) { raw in
                result.append(contentsOf: raw)
            }
            result.append(nal)
        }
        return result
    }

    private static func appendNAL(from bytes: [UInt8], range: Range<Int>, to nalUnits: inout [Data]) {
        var end = range.upperBound
        while end > range.lowerBound && bytes[end - 1] == 0x00 {
            end -= 1
        }
        guard end > range.lowerBound else { return }
        nalUnits.append(Data(bytes[range.lowerBound..<end]))
    }
}
