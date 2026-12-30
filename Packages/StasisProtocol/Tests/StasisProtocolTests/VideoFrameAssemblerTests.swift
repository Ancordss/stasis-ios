import Foundation
import Testing
@testable import StasisProtocol

private let testShardSize = UDPConstants.videoShardSize

private func makeFrameData(size: Int, seed: Int) -> Data {
    Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed &* 17) })
}

private func shardPayload(from data: Data, dataIndex: Int) -> Data {
    let start = dataIndex * testShardSize
    var bytes = [UInt8](repeating: 0, count: testShardSize)
    if start < data.count {
        let end = min(start + testShardSize, data.count)
        let slice = [UInt8](data[start..<end])
        for index in slice.indices {
            bytes[index] = slice[index]
        }
    }
    return Data(bytes)
}

private func makeFrameShards(
    frameID: UInt32,
    data: Data,
    parityPerGroup: (_ groupIndex: Int, _ k: Int) -> Int = { _, _ in 1 },
    keyframe: Bool = false,
    config: Bool = false,
    ptsMicros: Int64 = 1_000
) throws -> [VideoShard] {
    let totalDataShards = (data.count + testShardSize - 1) / testShardSize
    let expectedGroups = (totalDataShards + UDPConstants.videoMaxGroupData - 1) / UDPConstants.videoMaxGroupData
    var shards: [VideoShard] = []
    for groupIndex in 0..<expectedGroups {
        let k = min(
            UDPConstants.videoMaxGroupData,
            totalDataShards - groupIndex * UDPConstants.videoMaxGroupData
        )
        let r = parityPerGroup(groupIndex, k)
        var dataShards: [Data] = []
        for j in 0..<k {
            let globalDataIndex = groupIndex * UDPConstants.videoMaxGroupData + j
            dataShards.append(shardPayload(from: data, dataIndex: globalDataIndex))
        }
        let parity = try FEC.encode(dataShards: dataShards, parityShards: r)
        for j in 0..<k {
            shards.append(VideoShard(
                frameID: frameID,
                ptsMicros: ptsMicros,
                keyframe: keyframe,
                config: config,
                parity: false,
                groupID: UInt16(groupIndex),
                shardIndex: UInt16(j),
                groupDataShards: UInt16(k),
                groupParityShards: UInt16(r),
                frameSize: UInt32(data.count),
                data: dataShards[j]
            ))
        }
        for i in 0..<r {
            shards.append(VideoShard(
                frameID: frameID,
                ptsMicros: ptsMicros,
                keyframe: keyframe,
                config: config,
                parity: true,
                groupID: UInt16(groupIndex),
                shardIndex: UInt16(k + i),
                groupDataShards: UInt16(k),
                groupParityShards: UInt16(r),
                frameSize: UInt32(data.count),
                data: parity[i]
            ))
        }
    }
    return shards
}

private func singleShardFrame(
    frameID: UInt32,
    size: Int = 100,
    keyframe: Bool = false,
    config: Bool = false,
    ptsMicros: Int64 = 1_000,
    seed: Int = 1
) -> (shard: VideoShard, frame: EncodedFrame) {
    let data = makeFrameData(size: size, seed: seed)
    let shard = VideoShard(
        frameID: frameID,
        ptsMicros: ptsMicros,
        keyframe: keyframe,
        config: config,
        parity: false,
        groupID: 0,
        shardIndex: 0,
        groupDataShards: 1,
        groupParityShards: 0,
        frameSize: UInt32(size),
        data: shardPayload(from: data, dataIndex: 0)
    )
    let frame = EncodedFrame(
        frameID: frameID,
        ptsMicros: ptsMicros,
        keyframe: keyframe,
        config: config,
        data: data
    )
    return (shard, frame)
}

@Test func fecRecoveryDeliversTruncatedFrame() throws {
    let raw = makeFrameData(size: 1500, seed: 3)
    let shards = try makeFrameShards(
        frameID: 1,
        data: raw,
        parityPerGroup: { _, _ in 1 },
        keyframe: true,
        ptsMicros: 123_456
    )
    let expected = EncodedFrame(
        frameID: 1,
        ptsMicros: 123_456,
        keyframe: true,
        config: false,
        data: raw
    )
    var assembler = VideoFrameAssembler()
    #expect(assembler.add(shards[2], now: 0).isEmpty)
    let events = assembler.add(shards[0], now: 0.01)
    #expect(events == [AssemblyEvent.frame(expected)])
}

@Test func multiGroupFrameUsesPerGroupParity() throws {
    let raw = makeFrameData(size: 70 * testShardSize, seed: 5)
    let shards = try makeFrameShards(
        frameID: 1,
        data: raw,
        parityPerGroup: { groupIndex, _ in groupIndex == 0 ? 2 : 1 }
    )
    let groupZero = shards.filter { $0.groupID == 0 }
    let groupOne = shards.filter { $0.groupID == 1 }
    #expect(groupZero.count == 66)
    #expect(groupOne.count == 7)
    #expect(groupZero.allSatisfy { $0.groupDataShards == 64 && $0.groupParityShards == 2 })
    #expect(groupOne.allSatisfy { $0.groupDataShards == 6 && $0.groupParityShards == 1 })

    var assembler = VideoFrameAssembler()
    for shard in groupZero where !shard.parity && shard.shardIndex != 10 {
        #expect(assembler.add(shard, now: 0).isEmpty)
    }
    #expect(assembler.add(groupZero.first { $0.shardIndex == 64 }!, now: 0.01).isEmpty)

    for shard in groupOne where !shard.parity && shard.shardIndex != 2 {
        #expect(assembler.add(shard, now: 0.02).isEmpty)
    }
    let events = assembler.add(groupOne.first { $0.shardIndex == 6 }!, now: 0.03)
    let expected = EncodedFrame(
        frameID: 1,
        ptsMicros: 1_000,
        keyframe: false,
        config: false,
        data: raw
    )
    #expect(events == [AssemblyEvent.frame(expected)])
}

@Test func duplicateShardsAreIgnored() throws {
    let raw = makeFrameData(size: 1500, seed: 7)
    let shards = try makeFrameShards(frameID: 1, data: raw, parityPerGroup: { _, _ in 1 })
    let expected = EncodedFrame(
        frameID: 1,
        ptsMicros: 1_000,
        keyframe: false,
        config: false,
        data: raw
    )
    var assembler = VideoFrameAssembler()
    #expect(assembler.add(shards[0], now: 0).isEmpty)
    #expect(assembler.add(shards[0], now: 0.01).isEmpty)
    let events = assembler.add(shards[1], now: 0.02)
    #expect(events == [AssemblyEvent.frame(expected)])
    #expect(assembler.add(shards[2], now: 0.03).isEmpty)
    #expect(assembler.add(shards[0], now: 0.04).isEmpty)
}

@Test func incompleteLifecycleHasTwoNackAttempts() throws {
    let raw = makeFrameData(size: 1500, seed: 8)
    let shards = try makeFrameShards(frameID: 1, data: raw, parityPerGroup: { _, _ in 1 })
    let expectedMissing = [
        NackEntry(groupID: 0, shardIndex: 1),
        NackEntry(groupID: 0, shardIndex: 2),
    ]
    let t0 = 1.0
    var assembler = VideoFrameAssembler()
    #expect(assembler.add(shards[0], now: t0).isEmpty)
    #expect(assembler.poll(now: t0 + 0.04).isEmpty)

    let first = assembler.poll(now: t0 + 0.05)
    #expect(first == [.incomplete(frameID: 1, missing: expectedMissing, nackAttempts: 0)])
    #expect(assembler.markNackSent(frameID: 1) == true)
    #expect(assembler.poll(now: t0 + 0.07).isEmpty)

    let second = assembler.poll(now: t0 + 0.10)
    #expect(second == [.incomplete(frameID: 1, missing: expectedMissing, nackAttempts: 1)])
    #expect(assembler.markNackSent(frameID: 1) == true)
    #expect(assembler.poll(now: t0 + 0.12).isEmpty)

    let third = assembler.poll(now: t0 + 0.15)
    #expect(third == [.incomplete(frameID: 1, missing: expectedMissing, nackAttempts: 2)])
    #expect(assembler.markNackSent(frameID: 1) == false)
    #expect(assembler.poll(now: t0 + 0.20).isEmpty)
    #expect(assembler.add(shards[1], now: t0 + 0.21).isEmpty)
}

@Test func recoveringShardsBetweenAttemptsCompletesFrame() throws {
    let raw = makeFrameData(size: 1500, seed: 9)
    let shards = try makeFrameShards(frameID: 1, data: raw, parityPerGroup: { _, _ in 1 })
    let expected = EncodedFrame(
        frameID: 1,
        ptsMicros: 1_000,
        keyframe: false,
        config: false,
        data: raw
    )
    var assembler = VideoFrameAssembler()
    #expect(assembler.add(shards[0], now: 0).isEmpty)
    #expect(assembler.poll(now: 0.05) == [
        .incomplete(
            frameID: 1,
            missing: [NackEntry(groupID: 0, shardIndex: 1), NackEntry(groupID: 0, shardIndex: 2)],
            nackAttempts: 0
        ),
    ])
    #expect(assembler.markNackSent(frameID: 1) == true)
    #expect(assembler.add(shards[1], now: 0.06) == [AssemblyEvent.frame(expected)])
    #expect(assembler.markNackSent(frameID: 1) == false)
    #expect(assembler.poll(now: 0.20).isEmpty)
}

@Test func missingEntriesAreCappedAndSorted() throws {
    let frameSize = 4 * UDPConstants.videoMaxGroupData * testShardSize
    let shard = VideoShard(
        frameID: 1,
        ptsMicros: 1_000,
        keyframe: false,
        config: false,
        parity: false,
        groupID: 0,
        shardIndex: 0,
        groupDataShards: UInt16(UDPConstants.videoMaxGroupData),
        groupParityShards: UInt16(UDPConstants.videoMaxGroupParity),
        frameSize: UInt32(frameSize),
        data: Data(repeating: 0, count: testShardSize)
    )
    var assembler = VideoFrameAssembler()
    #expect(assembler.add(shard, now: 0).isEmpty)
    let events = assembler.poll(now: 0.05)
    #expect(events.count == 1)
    guard case .incomplete(let frameID, let missing, let attempts) = events[0] else {
        Issue.record("expected incomplete event")
        return
    }
    #expect(frameID == 1)
    #expect(attempts == 0)
    #expect(missing.count == UDPConstants.maxNacks)
    #expect(missing.first == NackEntry(groupID: 0, shardIndex: 1))
    #expect(missing.last == NackEntry(groupID: 3, shardIndex: 48))
    for index in 1..<missing.count {
        let previous = missing[index - 1]
        let current = missing[index]
        #expect(
            previous.groupID < current.groupID
                || (previous.groupID == current.groupID && previous.shardIndex < current.shardIndex)
        )
    }
}

@Test func highestSeenTriggersEarlyIncomplete() throws {
    let raw = makeFrameData(size: 1500, seed: 10)
    let frameOne = try makeFrameShards(frameID: 1, data: raw, parityPerGroup: { _, _ in 1 })
    let frameFour = try makeFrameShards(frameID: 4, data: raw, parityPerGroup: { _, _ in 1 })
    var assembler = VideoFrameAssembler()
    #expect(assembler.add(frameOne[0], now: 0).isEmpty)
    #expect(assembler.poll(now: 0.04).isEmpty)
    #expect(assembler.add(frameFour[0], now: 0.041).isEmpty)

    let events = assembler.poll(now: 0.042)
    #expect(events == [
        .incomplete(
            frameID: 1,
            missing: [NackEntry(groupID: 0, shardIndex: 1), NackEntry(groupID: 0, shardIndex: 2)],
            nackAttempts: 0
        ),
    ])
}

@Test func completeFramesAreDeliveredInOrder() throws {
    let frame1 = singleShardFrame(frameID: 1, seed: 1)
    let frame2 = singleShardFrame(frameID: 2, seed: 2)
    let frame3 = singleShardFrame(frameID: 3, seed: 3)
    var assembler = VideoFrameAssembler()
    #expect(assembler.add(frame3.shard, now: 0).isEmpty)
    #expect(assembler.add(frame1.shard, now: 0.1) == [AssemblyEvent.frame(frame1.frame)])
    #expect(assembler.add(frame2.shard, now: 0.2) == [
        .frame(frame2.frame),
        .frame(frame3.frame),
    ])
}

@Test func gapTimerEmitsMissingAndDrainsCompleted() throws {
    let frame2 = singleShardFrame(frameID: 2, seed: 2)
    let frame3 = singleShardFrame(frameID: 3, seed: 3)
    var assembler = VideoFrameAssembler(maxFrames: 32)
    #expect(assembler.add(frame2.shard, now: 1.0).isEmpty)
    #expect(assembler.add(frame3.shard, now: 1.0).isEmpty)
    #expect(assembler.poll(now: 1.049).isEmpty)
    let events = assembler.poll(now: 1.05)
    #expect(events == [
        .incomplete(frameID: 1, missing: [], nackAttempts: 2),
        .frame(frame2.frame),
        .frame(frame3.frame),
    ])
    #expect(assembler.poll(now: 1.30).isEmpty)
}

@Test func frameArrivalClearsGapAndNextGapStartsFresh() throws {
    let frame1 = singleShardFrame(frameID: 1, seed: 1)
    let frame2 = singleShardFrame(frameID: 2, seed: 2)
    let frame3 = singleShardFrame(frameID: 3, seed: 3)
    let frame5 = singleShardFrame(frameID: 5, seed: 5)
    var assembler = VideoFrameAssembler()
    #expect(assembler.add(frame2.shard, now: 1.0).isEmpty)
    #expect(assembler.add(frame3.shard, now: 1.0).isEmpty)
    let drained = assembler.add(frame1.shard, now: 1.04)
    #expect(drained == [
        .frame(frame1.frame),
        .frame(frame2.frame),
        .frame(frame3.frame),
    ])
    #expect(assembler.poll(now: 1.06).isEmpty)
    #expect(assembler.add(frame5.shard, now: 1.2).isEmpty)
    #expect(assembler.poll(now: 1.249).isEmpty)
    let events = assembler.poll(now: 1.25)
    #expect(events == [
        .incomplete(frameID: 4, missing: [], nackAttempts: 2),
        .frame(frame5.frame),
    ])
}

@Test func configFrameIsDeliveredNormally() throws {
    let frame = singleShardFrame(
        frameID: 1,
        size: 200,
        keyframe: false,
        config: true,
        ptsMicros: 777,
        seed: 4
    )
    var assembler = VideoFrameAssembler()
    let events = assembler.add(frame.shard, now: 0)
    #expect(events == [AssemblyEvent.frame(frame.frame)])
    #expect(frame.frame.config == true)
}

@Test func evictsOldestFrameWhenMaxFramesExceeded() throws {
    let raw = makeFrameData(size: 1500, seed: 9)
    var assembler = VideoFrameAssembler(maxFrames: 3)
    let frames = try (1...4).map { id in
        try makeFrameShards(frameID: UInt32(id), data: raw, parityPerGroup: { _, _ in 1 })
    }
    for shards in frames {
        #expect(assembler.add(shards[0], now: 0).isEmpty)
    }
    let events = assembler.poll(now: 0)
    #expect(events.contains(.incomplete(
        frameID: 1,
        missing: [NackEntry(groupID: 0, shardIndex: 1), NackEntry(groupID: 0, shardIndex: 2)],
        nackAttempts: 2
    )))
    #expect(assembler.add(frames[0][1], now: 0.01).isEmpty)
}

@Test func evictsOldestFrameWhenMaxBytesExceeded() throws {
    let raw = makeFrameData(size: 4 * testShardSize, seed: 12)
    let frame1 = try makeFrameShards(frameID: 1, data: raw, parityPerGroup: { _, _ in 1 })
    let frame2 = try makeFrameShards(frameID: 2, data: raw, parityPerGroup: { _, _ in 1 })
    let frame3 = try makeFrameShards(frameID: 3, data: raw, parityPerGroup: { _, _ in 1 })
    var assembler = VideoFrameAssembler(maxBytes: 4096)

    for shard in frame1 where shard.shardIndex < 3 {
        #expect(assembler.add(shard, now: 0).isEmpty)
    }
    for shard in frame2 where shard.shardIndex < 2 {
        #expect(assembler.add(shard, now: 0.001).isEmpty)
    }
    let evicted = assembler.poll(now: 0.002)
    #expect(evicted == [
        .incomplete(
            frameID: 1,
            missing: [NackEntry(groupID: 0, shardIndex: 3), NackEntry(groupID: 0, shardIndex: 4)],
            nackAttempts: 2
        ),
    ])

    for shard in frame3 where shard.shardIndex < 2 {
        #expect(assembler.add(shard, now: 0.003).isEmpty)
    }
    #expect(assembler.poll(now: 0.004).isEmpty)
    #expect(assembler.add(frame3.first { $0.shardIndex == 2 }!, now: 0.005).isEmpty)
    let secondEviction = assembler.poll(now: 0.006)
    #expect(secondEviction == [
        .incomplete(
            frameID: 2,
            missing: [
                NackEntry(groupID: 0, shardIndex: 2),
                NackEntry(groupID: 0, shardIndex: 3),
                NackEntry(groupID: 0, shardIndex: 4),
            ],
            nackAttempts: 2
        ),
    ])
}

@Test func lateShardsIgnoredAfterFrameEvicted() throws {
    let raw = makeFrameData(size: 1500, seed: 13)
    let frame1 = try makeFrameShards(frameID: 1, data: raw, parityPerGroup: { _, _ in 1 })
    let frame2 = try makeFrameShards(frameID: 2, data: raw, parityPerGroup: { _, _ in 1 })
    let frame3 = singleShardFrame(frameID: 3, seed: 3)
    var assembler = VideoFrameAssembler(maxFrames: 1)

    #expect(assembler.add(frame2[0], now: 0).isEmpty)
    #expect(assembler.add(frame3.shard, now: 0.001).isEmpty)
    #expect(assembler.add(frame1[0], now: 0.002).isEmpty)

    let eviction = assembler.poll(now: 0.003)
    #expect(eviction == [
        .incomplete(
            frameID: 2,
            missing: [NackEntry(groupID: 0, shardIndex: 1), NackEntry(groupID: 0, shardIndex: 2)],
            nackAttempts: 2
        ),
    ])
    #expect(assembler.add(frame2[1], now: 0.004).isEmpty)
    let events = assembler.add(frame1[1], now: 0.005)
    let expectedFrame1 = EncodedFrame(
        frameID: 1,
        ptsMicros: 1_000,
        keyframe: false,
        config: false,
        data: raw
    )
    #expect(events == [
        .frame(expectedFrame1),
        .frame(frame3.frame),
    ])
}

@Test func terminalEvictionOfNextDeliveryIDDrainsLaterFrames() throws {
    let raw = makeFrameData(size: 4 * testShardSize, seed: 14)
    let frame1 = try makeFrameShards(frameID: 1, data: raw, parityPerGroup: { _, _ in 1 })
    let frame2 = singleShardFrame(frameID: 2, seed: 2)
    let frame3 = singleShardFrame(frameID: 3, seed: 3)
    var assembler = VideoFrameAssembler(maxBytes: 1500)

    #expect(assembler.add(frame2.shard, now: 0).isEmpty)
    #expect(assembler.add(frame3.shard, now: 0).isEmpty)
    #expect(assembler.add(frame1[0], now: 0).isEmpty)
    #expect(assembler.add(frame1[1], now: 0).isEmpty)

    let events = assembler.poll(now: 0.001)
    #expect(events == [
        .incomplete(
            frameID: 1,
            missing: [
                NackEntry(groupID: 0, shardIndex: 2),
                NackEntry(groupID: 0, shardIndex: 3),
                NackEntry(groupID: 0, shardIndex: 4),
            ],
            nackAttempts: 2
        ),
        .frame(frame2.frame),
        .frame(frame3.frame),
    ])
    #expect(assembler.poll(now: 0.06).isEmpty)
    #expect(assembler.add(frame1[2], now: 0.07).isEmpty)
}

@Test func resetClearsEpochState() throws {
    let raw = makeFrameData(size: 1500, seed: 15)
    let oldFrame1Shards = try makeFrameShards(frameID: 1, data: raw, parityPerGroup: { _, _ in 1 })
    let oldFrame2Shards = try makeFrameShards(frameID: 2, data: raw, parityPerGroup: { _, _ in 1 })
    let oldFrame5 = singleShardFrame(frameID: 5, seed: 5)
    var assembler = VideoFrameAssembler(maxFrames: 1)

    #expect(assembler.add(oldFrame2Shards[0], now: 0).isEmpty)
    #expect(assembler.add(oldFrame1Shards[0], now: 0.001).isEmpty)
    #expect(assembler.poll(now: 0.002) == [
        .incomplete(
            frameID: 2,
            missing: [NackEntry(groupID: 0, shardIndex: 1), NackEntry(groupID: 0, shardIndex: 2)],
            nackAttempts: 2
        ),
    ])
    #expect(assembler.add(oldFrame5.shard, now: 0.003).isEmpty)

    assembler.reset()

    let newFrame1 = singleShardFrame(frameID: 1, seed: 21)
    let newFrame2Shards = try makeFrameShards(frameID: 2, data: raw, parityPerGroup: { _, _ in 1 })
    #expect(assembler.add(newFrame1.shard, now: 10.0) == [AssemblyEvent.frame(newFrame1.frame)])
    #expect(assembler.poll(now: 10.06).isEmpty)
    #expect(assembler.add(newFrame2Shards[0], now: 10.1).isEmpty)
    #expect(assembler.poll(now: 10.11).isEmpty)
    #expect(assembler.poll(now: 10.15) == [
        .incomplete(
            frameID: 2,
            missing: [NackEntry(groupID: 0, shardIndex: 1), NackEntry(groupID: 0, shardIndex: 2)],
            nackAttempts: 0
        ),
    ])
}

@Test func missingEntriesSkipReconstructedGroups() throws {
    let raw = makeFrameData(size: 70 * testShardSize, seed: 16)
    var shards: [VideoShard] = []
    for j in 0..<64 {
        shards.append(VideoShard(
            frameID: 1,
            ptsMicros: 1_000,
            keyframe: false,
            config: false,
            parity: false,
            groupID: 0,
            shardIndex: UInt16(j),
            groupDataShards: 64,
            groupParityShards: 2,
            frameSize: UInt32(raw.count),
            data: shardPayload(from: raw, dataIndex: j)
        ))
    }
    shards.append(VideoShard(
        frameID: 1,
        ptsMicros: 1_000,
        keyframe: false,
        config: false,
        parity: false,
        groupID: 1,
        shardIndex: 0,
        groupDataShards: 6,
        groupParityShards: 1,
        frameSize: UInt32(raw.count),
        data: shardPayload(from: raw, dataIndex: 64)
    ))

    var assembler = VideoFrameAssembler()
    for shard in shards {
        #expect(assembler.add(shard, now: 0).isEmpty)
    }
    let events = assembler.poll(now: 0.05)
    #expect(events == [
        .incomplete(
            frameID: 1,
            missing: [
                NackEntry(groupID: 1, shardIndex: 1),
                NackEntry(groupID: 1, shardIndex: 2),
                NackEntry(groupID: 1, shardIndex: 3),
                NackEntry(groupID: 1, shardIndex: 4),
                NackEntry(groupID: 1, shardIndex: 5),
                NackEntry(groupID: 1, shardIndex: 6),
            ],
            nackAttempts: 0
        ),
    ])
}
