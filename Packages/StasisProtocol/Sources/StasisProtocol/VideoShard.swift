import Foundation

public struct EncodedFrame: Equatable, Sendable {
    public var frameID: UInt32
    public var ptsMicros: Int64
    public var keyframe: Bool
    public var config: Bool
    public var data: Data

    public init(frameID: UInt32, ptsMicros: Int64, keyframe: Bool, config: Bool, data: Data) {
        self.frameID = frameID
        self.ptsMicros = ptsMicros
        self.keyframe = keyframe
        self.config = config
        self.data = data
    }
}

public struct NackEntry: Hashable, Sendable {
    public var groupID: UInt16
    public var shardIndex: UInt16

    public init(groupID: UInt16, shardIndex: UInt16) {
        self.groupID = groupID
        self.shardIndex = shardIndex
    }
}

public struct VideoShard: Equatable, Sendable {
    private static let definedFlagMask: UInt8 = 0b111

    public var frameID: UInt32
    public var ptsMicros: Int64
    public var keyframe: Bool
    public var config: Bool
    public var parity: Bool
    public var groupID: UInt16
    public var shardIndex: UInt16
    public var groupDataShards: UInt16
    public var groupParityShards: UInt16
    public var frameSize: UInt32
    public var data: Data

    public init(
        frameID: UInt32,
        ptsMicros: Int64,
        keyframe: Bool,
        config: Bool,
        parity: Bool,
        groupID: UInt16,
        shardIndex: UInt16,
        groupDataShards: UInt16,
        groupParityShards: UInt16,
        frameSize: UInt32,
        data: Data
    ) {
        self.frameID = frameID
        self.ptsMicros = ptsMicros
        self.keyframe = keyframe
        self.config = config
        self.parity = parity
        self.groupID = groupID
        self.shardIndex = shardIndex
        self.groupDataShards = groupDataShards
        self.groupParityShards = groupParityShards
        self.frameSize = frameSize
        self.data = data
    }

    public func encoded() throws -> Data {
        try validate()
        var bytes = [UInt8]()
        bytes.reserveCapacity(UDPConstants.videoPayloadSize)
        bytes.append(contentsOf: be32(frameID))
        bytes.append(contentsOf: be64(UInt64(bitPattern: ptsMicros)))
        var flags: UInt8 = 0
        if keyframe { flags |= 1 << 0 }
        if config { flags |= 1 << 1 }
        if parity { flags |= 1 << 2 }
        bytes.append(flags)
        bytes.append(0)
        bytes.append(contentsOf: be16(groupID))
        bytes.append(contentsOf: be16(shardIndex))
        bytes.append(contentsOf: be16(groupDataShards))
        bytes.append(contentsOf: be16(groupParityShards))
        bytes.append(contentsOf: be32(frameSize))
        bytes.append(0)
        bytes.append(0)
        bytes.append(contentsOf: data)
        return Data(bytes)
    }

    public init(decoding payload: Data) throws {
        guard payload.count == UDPConstants.videoPayloadSize else {
            throw ProtocolError.invalidShard
        }
        let bytes = [UInt8](payload)
        guard bytes[13] == 0, bytes[26] == 0, bytes[27] == 0 else {
            throw ProtocolError.invalidShard
        }
        let flags = bytes[12]
        guard flags & ~Self.definedFlagMask == 0 else {
            throw ProtocolError.invalidShard
        }
        self.init(
            frameID: readUInt32BE(bytes, 0),
            ptsMicros: Int64(bitPattern: readUInt64BE(bytes, 4)),
            keyframe: flags & (1 << 0) != 0,
            config: flags & (1 << 1) != 0,
            parity: flags & (1 << 2) != 0,
            groupID: readUInt16BE(bytes, 14),
            shardIndex: readUInt16BE(bytes, 16),
            groupDataShards: readUInt16BE(bytes, 18),
            groupParityShards: readUInt16BE(bytes, 20),
            frameSize: readUInt32BE(bytes, 22),
            data: Data(bytes[UDPConstants.videoHeaderSize...])
        )
        try validate()
    }

    private func validate() throws {
        guard data.count == UDPConstants.videoShardSize else {
            throw ProtocolError.invalidShard
        }
        guard frameSize > 0 else {
            throw ProtocolError.invalidShard
        }
        guard groupDataShards >= 1,
              groupDataShards <= UInt16(UDPConstants.videoMaxGroupData) else {
            throw ProtocolError.invalidShard
        }
        guard groupParityShards <= UInt16(UDPConstants.videoMaxGroupParity) else {
            throw ProtocolError.invalidShard
        }
        let total = UInt32(groupDataShards) + UInt32(groupParityShards)
        guard UInt32(shardIndex) < total else {
            throw ProtocolError.invalidShard
        }
        guard parity == (shardIndex >= groupDataShards) else {
            throw ProtocolError.invalidShard
        }
    }
}
