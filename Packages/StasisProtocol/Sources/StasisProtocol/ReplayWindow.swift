import Foundation

public struct ReplayWindow: Sendable {
    private var bits: [UInt64]
    private var maxSeq: UInt64

    public init() {
        self.bits = [UInt64](repeating: 0, count: UDPConstants.replayWindowSize / 64)
        self.maxSeq = 0
    }

    public mutating func reset() {
        for index in bits.indices {
            bits[index] = 0
        }
        maxSeq = 0
    }

    public mutating func allow(seq: UInt64) -> Bool {
        guard seq != 0 else { return false }
        let windowSize = UInt64(UDPConstants.replayWindowSize)

        if seq > maxSeq {
            let diff = seq - maxSeq
            if diff >= windowSize {
                for index in bits.indices {
                    bits[index] = 0
                }
            } else {
                let shift = Int(diff)
                let wordShift = shift / 64
                let bitShift = UInt64(shift % 64)
                for index in bits.indices.reversed() {
                    var value: UInt64 = 0
                    if index >= wordShift {
                        value = bits[index - wordShift] << bitShift
                        if bitShift != 0 && index - wordShift - 1 >= 0 {
                            value |= bits[index - wordShift - 1] >> (64 - bitShift)
                        }
                    }
                    bits[index] = value
                }
            }
            maxSeq = seq
            bits[0] |= 1
            return true
        }

        let age = maxSeq - seq
        guard age < windowSize else { return false }
        let word = Int(age / 64)
        let bit = UInt64(age % 64)
        let mask = UInt64(1) << bit
        guard bits[word] & mask == 0 else { return false }
        bits[word] |= mask
        return true
    }
}
