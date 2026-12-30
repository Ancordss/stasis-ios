import Foundation

public enum AssemblyEvent: Equatable, Sendable {
    case frame(EncodedFrame)
    case incomplete(frameID: UInt32, missing: [NackEntry], nackAttempts: Int)
}

public struct VideoFrameAssembler: Sendable {
    private struct GroupState: Sendable {
        var k: Int
        var r: Int
        var shards: [UInt16: Data] = [:]
        var reconstructed: [Data]?
    }

    private struct FrameState: Sendable {
        var ptsMicros: Int64
        var keyframe: Bool
        var config: Bool
        var frameSize: Int
        var expectedGroups: Int
        var groups: [UInt16: GroupState] = [:]
        var firstSeen: TimeInterval
        var lastIncompleteAt: TimeInterval?
        var nackAttempts: Int = 0
    }

    private static let timeEpsilon: TimeInterval = 1e-9

    private let maxFrames: Int
    private let maxBytes: Int
    private let frameTimeout: TimeInterval

    private var inFlight: [UInt32: FrameState] = [:]
    private var completed: [UInt32: EncodedFrame] = [:]
    private var abandoned: Set<UInt32> = []
    private var nextDeliveryID: UInt32 = 1
    private var highestSeen: UInt32 = 0
    private var gapSince: TimeInterval?
    private var totalBytes: Int = 0

    public init(
        maxFrames: Int = 32,
        maxBytes: Int = 32 * 1024 * 1024,
        frameTimeout: TimeInterval = 0.05
    ) {
        self.maxFrames = maxFrames
        self.maxBytes = maxBytes
        self.frameTimeout = frameTimeout
    }

    public mutating func add(_ shard: VideoShard, now: TimeInterval) -> [AssemblyEvent] {
        let frameID = shard.frameID
        if frameID < nextDeliveryID || abandoned.contains(frameID) || completed[frameID] != nil {
            return []
        }
        guard shard.frameSize > 0,
              shard.data.count == UDPConstants.videoShardSize else {
            return []
        }

        let frameSize = Int(shard.frameSize)
        let totalDataShards = (frameSize + UDPConstants.videoShardSize - 1) / UDPConstants.videoShardSize
        let expectedGroups = (totalDataShards + UDPConstants.videoMaxGroupData - 1) / UDPConstants.videoMaxGroupData
        let groupID = shard.groupID
        guard Int(groupID) < expectedGroups else { return [] }
        let expectedK = min(
            UDPConstants.videoMaxGroupData,
            totalDataShards - Int(groupID) * UDPConstants.videoMaxGroupData
        )
        let k = Int(shard.groupDataShards)
        let r = Int(shard.groupParityShards)
        guard k == expectedK,
              r <= UDPConstants.videoMaxGroupParity else {
            return []
        }
        let shardIndex = Int(shard.shardIndex)
        guard shardIndex < k + r,
              shard.parity == (shardIndex >= k) else {
            return []
        }

        if let existing = inFlight[frameID] {
            guard existing.frameSize == frameSize,
                  existing.ptsMicros == shard.ptsMicros,
                  existing.keyframe == shard.keyframe,
                  existing.config == shard.config else {
                return []
            }
            if let group = existing.groups[groupID] {
                guard group.k == k, group.r == r else { return [] }
                if group.reconstructed != nil || group.shards[shard.shardIndex] != nil {
                    return []
                }
            }
        }

        var state = inFlight[frameID] ?? FrameState(
            ptsMicros: shard.ptsMicros,
            keyframe: shard.keyframe,
            config: shard.config,
            frameSize: frameSize,
            expectedGroups: expectedGroups,
            firstSeen: now
        )
        var group = state.groups[groupID] ?? GroupState(k: k, r: r)
        group.shards[shard.shardIndex] = shard.data
        if group.reconstructed == nil, group.shards.count >= k {
            let indexed = Dictionary(uniqueKeysWithValues: group.shards.map { (Int($0.key), $0.value) })
            if let reconstructed = try? FEC.decode(
                shards: indexed,
                dataShards: k,
                parityShards: r,
                shardLength: UDPConstants.videoShardSize
            ) {
                group.reconstructed = reconstructed
            }
        }
        state.groups[groupID] = group
        inFlight[frameID] = state
        totalBytes += shard.data.count
        if frameID > highestSeen {
            highestSeen = frameID
        }

        let allReconstructed = state.groups.count == state.expectedGroups
            && (0..<state.expectedGroups).allSatisfy { state.groups[UInt16($0)]?.reconstructed != nil }

        if allReconstructed {
            var assembled = Data()
            assembled.reserveCapacity(state.frameSize)
            for groupIndex in 0..<state.expectedGroups {
                guard let reconstructed = state.groups[UInt16(groupIndex)]?.reconstructed else { continue }
                for dataShard in reconstructed {
                    assembled.append(dataShard)
                }
            }
            let frameData = Data(assembled.prefix(state.frameSize))
            totalBytes -= shardBytes(for: state)
            inFlight.removeValue(forKey: frameID)
            completed[frameID] = EncodedFrame(
                frameID: frameID,
                ptsMicros: state.ptsMicros,
                keyframe: state.keyframe,
                config: state.config,
                data: frameData
            )
            totalBytes += frameData.count
            if frameID > nextDeliveryID, gapSince == nil {
                gapSince = now
            }
            return advanceDelivery(now: now)
        }

        if frameID > nextDeliveryID, gapSince == nil {
            gapSince = now
        }
        return []
    }

    public mutating func poll(now: TimeInterval) -> [AssemblyEvent] {
        var events: [AssemblyEvent] = []

        for frameID in inFlight.keys.sorted() {
            guard let state = inFlight[frameID] else { continue }
            let sinceLastIncomplete = state.lastIncompleteAt ?? state.firstSeen
            let firstAttempt = state.nackAttempts == 0
                && (reachedDeadline(now: now, since: state.firstSeen) || isAboveTrigger(frameID: frameID))
            let secondAttempt = state.nackAttempts == 1
                && reachedDeadline(now: now, since: sinceLastIncomplete)
            let terminal = state.nackAttempts >= 2
                && reachedDeadline(now: now, since: sinceLastIncomplete)
            guard firstAttempt || secondAttempt || terminal else { continue }

            let missing = missingEntries(for: state)
            let attempts = min(state.nackAttempts, 2)
            events.append(.incomplete(frameID: frameID, missing: missing, nackAttempts: attempts))

            if terminal {
                totalBytes -= shardBytes(for: state)
                inFlight.removeValue(forKey: frameID)
                abandoned.insert(frameID)
                events.append(contentsOf: advanceDelivery(now: now))
            } else if var updated = inFlight[frameID] {
                updated.lastIncompleteAt = now
                inFlight[frameID] = updated
            }
        }

        if let gap = gapSince,
           reachedDeadline(now: now, since: gap),
           inFlight[nextDeliveryID] == nil,
           completed[nextDeliveryID] == nil,
           !abandoned.contains(nextDeliveryID) {
            let missingID = nextDeliveryID
            events.append(.incomplete(frameID: missingID, missing: [], nackAttempts: 2))
            abandoned.insert(missingID)
            events.append(contentsOf: advanceDelivery(now: now))
        }

        while !inFlight.isEmpty && (inFlight.count > maxFrames || totalBytes > maxBytes) {
            guard let oldestID = inFlight.min(by: { lhs, rhs in
                if lhs.value.firstSeen != rhs.value.firstSeen {
                    return lhs.value.firstSeen < rhs.value.firstSeen
                }
                return lhs.key < rhs.key
            })?.key, let state = inFlight[oldestID] else {
                break
            }
            let missing = missingEntries(for: state)
            totalBytes -= shardBytes(for: state)
            inFlight.removeValue(forKey: oldestID)
            abandoned.insert(oldestID)
            events.append(.incomplete(frameID: oldestID, missing: missing, nackAttempts: 2))
            events.append(contentsOf: advanceDelivery(now: now))
        }

        return events
    }

    public mutating func markNackSent(frameID: UInt32) -> Bool {
        guard var state = inFlight[frameID], state.nackAttempts < 2 else {
            return false
        }
        state.nackAttempts += 1
        inFlight[frameID] = state
        return true
    }

    public mutating func reset() {
        inFlight.removeAll()
        completed.removeAll()
        abandoned.removeAll()
        nextDeliveryID = 1
        highestSeen = 0
        gapSince = nil
        totalBytes = 0
    }

    private func isAboveTrigger(frameID: UInt32) -> Bool {
        highestSeen > frameID && highestSeen - frameID > 2
    }

    private func reachedDeadline(now: TimeInterval, since: TimeInterval) -> Bool {
        now - since + Self.timeEpsilon >= frameTimeout
    }

    private func shardBytes(for state: FrameState) -> Int {
        var total = 0
        for group in state.groups.values {
            for shard in group.shards.values {
                total += shard.count
            }
        }
        return total
    }

    private func missingEntries(for state: FrameState) -> [NackEntry] {
        var result: [NackEntry] = []
        result.reserveCapacity(UDPConstants.maxNacks)
        let totalDataShards = (state.frameSize + UDPConstants.videoShardSize - 1) / UDPConstants.videoShardSize
        for groupIndex in 0..<state.expectedGroups {
            let groupID = UInt16(groupIndex)
            if let group = state.groups[groupID] {
                if group.reconstructed != nil { continue }
                for index in 0..<(group.k + group.r) {
                    if group.shards[UInt16(index)] == nil {
                        result.append(NackEntry(groupID: groupID, shardIndex: UInt16(index)))
                        if result.count == UDPConstants.maxNacks { return result }
                    }
                }
            } else {
                let k = min(
                    UDPConstants.videoMaxGroupData,
                    totalDataShards - groupIndex * UDPConstants.videoMaxGroupData
                )
                for index in 0..<k {
                    result.append(NackEntry(groupID: groupID, shardIndex: UInt16(index)))
                    if result.count == UDPConstants.maxNacks { return result }
                }
            }
        }
        return result
    }

    private mutating func advanceDelivery(now: TimeInterval) -> [AssemblyEvent] {
        var events: [AssemblyEvent] = []
        let previousNext = nextDeliveryID
        while true {
            if let frame = completed.removeValue(forKey: nextDeliveryID) {
                totalBytes -= frame.data.count
                events.append(.frame(frame))
                nextDeliveryID &+= 1
                continue
            }
            if abandoned.contains(nextDeliveryID) {
                nextDeliveryID &+= 1
                continue
            }
            break
        }
        abandoned = abandoned.filter { $0 >= nextDeliveryID }

        if nextDeliveryID != previousNext {
            if inFlight[nextDeliveryID] == nil,
               completed[nextDeliveryID] == nil,
               hasPendingBeyond(nextDeliveryID) {
                gapSince = now
            } else {
                gapSince = nil
            }
        }
        return events
    }

    private func hasPendingBeyond(_ frameID: UInt32) -> Bool {
        inFlight.keys.contains { $0 > frameID } || completed.keys.contains { $0 > frameID }
    }
}
