import Foundation

public enum FEC {
    private static let maxTotalShards = 255

    private static let tables: (exp: [UInt8], log: [UInt8]) = {
        var exp = [UInt8](repeating: 0, count: 512)
        var log = [UInt8](repeating: 0, count: 256)
        var x = 1
        for i in 0..<255 {
            let value = UInt8(x)
            exp[i] = value
            log[Int(value)] = UInt8(i)
            x <<= 1
            if x & 0x100 != 0 {
                x ^= 0x11d
            }
        }
        for i in 255..<512 {
            exp[i] = exp[i - 255]
        }
        return (exp, log)
    }()

    @inline(__always)
    private static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        if a == 0 || b == 0 { return 0 }
        return tables.exp[Int(tables.log[Int(a)]) + Int(tables.log[Int(b)])]
    }

    @inline(__always)
    private static func inv(_ a: UInt8) -> UInt8 {
        if a == 0 { return 0 }
        return tables.exp[255 - Int(tables.log[Int(a)])]
    }

    @inline(__always)
    private static func parityCoef(_ i: Int, _ r: Int, _ j: Int) -> UInt8 {
        inv(UInt8(truncatingIfNeeded: i) ^ UInt8(truncatingIfNeeded: r + j))
    }

    public static func encode(dataShards: [Data], parityShards: Int) throws -> [Data] {
        let k = dataShards.count
        let r = parityShards
        guard k >= 1 else { throw ProtocolError.invalidFEC }
        guard r >= 0 else { throw ProtocolError.invalidFEC }
        guard k + r <= maxTotalShards else { throw ProtocolError.invalidFEC }
        let shardLength = dataShards[0].count
        guard shardLength >= 1 else { throw ProtocolError.invalidFEC }
        guard dataShards.allSatisfy({ $0.count == shardLength }) else { throw ProtocolError.invalidFEC }
        if r == 0 { return [] }

        let dataBytes = dataShards.map { [UInt8]($0) }
        var parity = [Data]()
        parity.reserveCapacity(r)
        for i in 0..<r {
            var row = [UInt8](repeating: 0, count: shardLength)
            for j in 0..<k {
                let coef = parityCoef(i, r, j)
                if coef == 0 { continue }
                let source = dataBytes[j]
                for b in 0..<shardLength {
                    row[b] ^= mul(coef, source[b])
                }
            }
            parity.append(Data(row))
        }
        return parity
    }

    public static func decode(
        shards: [Int: Data],
        dataShards: Int,
        parityShards: Int,
        shardLength: Int
    ) throws -> [Data] {
        let k = dataShards
        let r = parityShards
        guard k >= 1 else { throw ProtocolError.invalidFEC }
        guard r >= 0 else { throw ProtocolError.invalidFEC }
        guard k + r <= maxTotalShards else { throw ProtocolError.invalidFEC }
        guard shardLength >= 1 else { throw ProtocolError.invalidFEC }
        guard shards.count >= k else { throw ProtocolError.invalidFEC }

        var entries: [(index: Int, bytes: [UInt8])] = []
        entries.reserveCapacity(shards.count)
        for (index, shard) in shards {
            guard index >= 0, index < k + r, shard.count == shardLength else {
                throw ProtocolError.invalidFEC
            }
            entries.append((index, [UInt8](shard)))
        }
        entries.sort { $0.index < $1.index }
        let chosen = Array(entries.prefix(k))

        let cols = 2 * k
        var aug = [UInt8](repeating: 0, count: k * cols)
        for row in 0..<k {
            let base = row * cols
            let index = chosen[row].index
            if index < k {
                aug[base + index] = 1
            } else {
                let i = index - k
                for j in 0..<k {
                    aug[base + j] = parityCoef(i, r, j)
                }
            }
            aug[base + k + row] = 1
        }

        for col in 0..<k {
            var pivot = -1
            for row in col..<k where aug[row * cols + col] != 0 {
                pivot = row
                break
            }
            guard pivot >= 0 else { throw ProtocolError.invalidFEC }
            if pivot != col {
                let first = col * cols
                let second = pivot * cols
                for c in 0..<cols {
                    aug.swapAt(first + c, second + c)
                }
            }
            let pivotInverse = inv(aug[col * cols + col])
            if pivotInverse != 1 {
                let base = col * cols
                for c in 0..<cols {
                    aug[base + c] = mul(pivotInverse, aug[base + c])
                }
            }
            for row in 0..<k where row != col {
                let factor = aug[row * cols + col]
                if factor == 0 { continue }
                let rowBase = row * cols
                let colBase = col * cols
                for c in 0..<cols {
                    aug[rowBase + c] ^= mul(factor, aug[colBase + c])
                }
            }
        }

        var data = [Data]()
        data.reserveCapacity(k)
        for j in 0..<k {
            var output = [UInt8](repeating: 0, count: shardLength)
            let base = j * cols
            for t in 0..<k {
                let coef = aug[base + k + t]
                if coef == 0 { continue }
                let source = chosen[t].bytes
                for b in 0..<shardLength {
                    output[b] ^= mul(coef, source[b])
                }
            }
            data.append(Data(output))
        }
        return data
    }
}
