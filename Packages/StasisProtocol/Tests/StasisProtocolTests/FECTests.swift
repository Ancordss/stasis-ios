import Foundation
import Testing
@testable import StasisProtocol

private func deterministicShards(_ count: Int, shardLength: Int) -> [Data] {
    (0..<count).map { j in
        Data((0..<shardLength).map { i in UInt8((j * 31 + i) % 251) })
    }
}

@Test func fecGoldenParity() throws {
    let data: [Data] = [
        Data([0x01, 0x02, 0x03, 0x04]),
        Data([0x05, 0x06, 0x07, 0x08]),
    ]
    let parity = try FEC.encode(dataShards: data, parityShards: 2)
    #expect(parity == [
        Data([0x8d, 0x03, 0x79, 0xf1]),
        Data([0x78, 0xf6, 0x8c, 0xf3]),
    ])
}

@Test func fecRoundTripSweep() throws {
    for k in 1...64 {
        for r in 0...16 {
            let original = deterministicShards(k, shardLength: 8)
            let parity = try FEC.encode(dataShards: original, parityShards: r)
            #expect(parity.count == r)
            #expect(parity.allSatisfy { $0.count == 8 })

            var all: [Int: Data] = [:]
            for (j, shard) in original.enumerated() {
                all[j] = shard
            }
            for (i, shard) in parity.enumerated() {
                all[k + i] = shard
            }

            let dataOnly = Dictionary(uniqueKeysWithValues: (0..<k).map { ($0, all[$0]!) })
            let decodedDataOnly = try FEC.decode(
                shards: dataOnly,
                dataShards: k,
                parityShards: r,
                shardLength: 8
            )
            #expect(decodedDataOnly == original)

            let mixed = Dictionary(uniqueKeysWithValues: (r..<(k + r)).map { ($0, all[$0]!) })
            let decodedMixed = try FEC.decode(
                shards: mixed,
                dataShards: k,
                parityShards: r,
                shardLength: 8
            )
            #expect(decodedMixed == original)
        }
    }
}

@Test func fecRoundTripLargeGroup() throws {
    let k = 64
    let r = 16
    let original = deterministicShards(k, shardLength: 1024)
    let parity = try FEC.encode(dataShards: original, parityShards: r)
    #expect(parity.count == r)
    #expect(parity.allSatisfy { $0.count == 1024 })

    var all: [Int: Data] = [:]
    for (j, shard) in original.enumerated() {
        all[j] = shard
    }
    for (i, shard) in parity.enumerated() {
        all[k + i] = shard
    }

    let lastK = Dictionary(uniqueKeysWithValues: (r..<(k + r)).map { ($0, all[$0]!) })
    let decoded = try FEC.decode(shards: lastK, dataShards: k, parityShards: r, shardLength: 1024)
    #expect(decoded == original)

    let mixed = Dictionary(uniqueKeysWithValues: (8..<(8 + k)).map { ($0, all[$0]!) })
    let decodedMixed = try FEC.decode(shards: mixed, dataShards: k, parityShards: r, shardLength: 1024)
    #expect(decodedMixed == original)
}

@Test func fecDecodeAcceptsExtraShards() throws {
    let data: [Data] = [
        Data([0x01, 0x02, 0x03, 0x04]),
        Data([0x05, 0x06, 0x07, 0x08]),
    ]
    let parity = try FEC.encode(dataShards: data, parityShards: 2)
    let all: [Int: Data] = [
        0: data[0],
        1: data[1],
        2: parity[0],
        3: parity[1],
    ]
    let decoded = try FEC.decode(shards: all, dataShards: 2, parityShards: 2, shardLength: 4)
    #expect(decoded == data)
}

@Test func fecRejectsInvalidInputs() throws {
    let one = [Data([1, 2, 3, 4])]
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.encode(dataShards: [], parityShards: 1)
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.encode(dataShards: [Data()], parityShards: 1)
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.encode(dataShards: [Data([1, 2]), Data([3])], parityShards: 1)
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.encode(dataShards: one, parityShards: -1)
    }
    let tooMany = [Data](repeating: Data([1]), count: 240)
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.encode(dataShards: tooMany, parityShards: 16)
    }

    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.decode(shards: [:], dataShards: 0, parityShards: 0, shardLength: 1)
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.decode(shards: [0: Data([1])], dataShards: 1, parityShards: -1, shardLength: 1)
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.decode(shards: [0: Data([1])], dataShards: 1, parityShards: 0, shardLength: 0)
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.decode(shards: [0: Data([1])], dataShards: 2, parityShards: 1, shardLength: 1)
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.decode(
            shards: [0: Data([1, 2]), 3: Data([3, 4])],
            dataShards: 2,
            parityShards: 1,
            shardLength: 2
        )
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.decode(
            shards: [-1: Data([1, 2]), 0: Data([1, 2])],
            dataShards: 2,
            parityShards: 0,
            shardLength: 2
        )
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.decode(
            shards: [0: Data([1, 2]), 1: Data([3])],
            dataShards: 2,
            parityShards: 1,
            shardLength: 2
        )
    }
    #expect(throws: ProtocolError.invalidFEC) {
        _ = try FEC.decode(
            shards: [0: Data([1, 2])],
            dataShards: 64,
            parityShards: 192,
            shardLength: 2
        )
    }
}
