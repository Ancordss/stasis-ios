import Foundation

public enum FeedbackKind: UInt8, CaseIterable, Sendable {
    case nack = 1
    case pli = 2
    case stats = 3
    case bitrateRequest = 4
    case inputAck = 5
    case keepalive = 6
}

public struct FeedbackMessage: Equatable, Sendable {
    private static let maxNacks = UDPConstants.maxNacks

    public var kind: FeedbackKind
    public var frameID: UInt32
    public var nacks: [NackEntry]
    public var rttUS: UInt32
    public var decodeUS: UInt32
    public var lossPermille: UInt16
    public var fpsX100: UInt16
    public var bitrateKbps: UInt32
    public var inputID: UInt32

    public init(
        kind: FeedbackKind,
        frameID: UInt32 = 0,
        nacks: [NackEntry] = [],
        rttUS: UInt32 = 0,
        decodeUS: UInt32 = 0,
        lossPermille: UInt16 = 0,
        fpsX100: UInt16 = 0,
        bitrateKbps: UInt32 = 0,
        inputID: UInt32 = 0
    ) {
        self.kind = kind
        self.frameID = frameID
        self.nacks = nacks
        self.rttUS = rttUS
        self.decodeUS = decodeUS
        self.lossPermille = lossPermille
        self.fpsX100 = fpsX100
        self.bitrateKbps = bitrateKbps
        self.inputID = inputID
    }

    public func encoded() throws -> Data {
        var bytes: [UInt8] = [kind.rawValue]
        switch kind {
        case .nack:
            guard nacks.count <= Self.maxNacks else {
                throw ProtocolError.invalidFeedback
            }
            bytes.reserveCapacity(7 + 4 * nacks.count)
            bytes.append(contentsOf: be32(frameID))
            bytes.append(contentsOf: be16(UInt16(nacks.count)))
            for entry in nacks {
                bytes.append(contentsOf: be16(entry.groupID))
                bytes.append(contentsOf: be16(entry.shardIndex))
            }
        case .pli:
            bytes.append(contentsOf: be32(frameID))
        case .stats:
            bytes.append(contentsOf: be32(rttUS))
            bytes.append(contentsOf: be32(decodeUS))
            bytes.append(contentsOf: be16(lossPermille))
            bytes.append(contentsOf: be16(fpsX100))
        case .bitrateRequest:
            bytes.append(contentsOf: be32(bitrateKbps))
        case .inputAck:
            bytes.append(contentsOf: be32(inputID))
        case .keepalive:
            break
        }
        return Data(bytes)
    }

    public init(decoding payload: Data) throws {
        guard let typeByte = payload.first else {
            throw ProtocolError.invalidFeedback
        }
        guard let kind = FeedbackKind(rawValue: typeByte) else {
            throw ProtocolError.invalidFeedback
        }
        let body = Array(payload.dropFirst())
        var message = FeedbackMessage(kind: kind)

        switch kind {
        case .nack:
            guard body.count >= 6 else {
                throw ProtocolError.invalidFeedback
            }
            message.frameID = readUInt32BE(body, 0)
            let count = Int(readUInt16BE(body, 4))
            guard count <= Self.maxNacks else {
                throw ProtocolError.invalidFeedback
            }
            guard body.count == 6 + 4 * count else {
                throw ProtocolError.invalidFeedback
            }
            var entries: [NackEntry] = []
            entries.reserveCapacity(count)
            var offset = 6
            for _ in 0..<count {
                entries.append(NackEntry(
                    groupID: readUInt16BE(body, offset),
                    shardIndex: readUInt16BE(body, offset + 2)
                ))
                offset += 4
            }
            message.nacks = entries
        case .pli:
            guard body.count == 4 else {
                throw ProtocolError.invalidFeedback
            }
            message.frameID = readUInt32BE(body, 0)
        case .stats:
            guard body.count == 12 else {
                throw ProtocolError.invalidFeedback
            }
            message.rttUS = readUInt32BE(body, 0)
            message.decodeUS = readUInt32BE(body, 4)
            message.lossPermille = readUInt16BE(body, 8)
            message.fpsX100 = readUInt16BE(body, 10)
        case .bitrateRequest:
            guard body.count == 4 else {
                throw ProtocolError.invalidFeedback
            }
            message.bitrateKbps = readUInt32BE(body, 0)
        case .inputAck:
            guard body.count == 4 else {
                throw ProtocolError.invalidFeedback
            }
            message.inputID = readUInt32BE(body, 0)
        case .keepalive:
            guard body.isEmpty else {
                throw ProtocolError.invalidFeedback
            }
        }
        self = message
    }
}
