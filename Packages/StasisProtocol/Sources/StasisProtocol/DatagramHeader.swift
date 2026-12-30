import Foundation

public struct DatagramHeader: Equatable, Sendable {
    public var channel: Channel
    public var flags: UInt8
    public var sessionID: SessionID
    public var seq: UInt64
    public var payloadLength: UInt16

    public init(channel: Channel, flags: UInt8 = 0, sessionID: SessionID, seq: UInt64, payloadLength: UInt16) {
        self.channel = channel
        self.flags = flags
        self.sessionID = sessionID
        self.seq = seq
        self.payloadLength = payloadLength
    }

    public func encoded() -> Data {
        var bytes = [UInt8]()
        bytes.reserveCapacity(UDPConstants.headerSize)
        bytes.append(UDPConstants.magic)
        bytes.append(UDPConstants.version)
        bytes.append(channel.rawValue)
        bytes.append(flags)
        bytes.append(contentsOf: sessionID.bytes)
        bytes.append(contentsOf: be64(seq))
        bytes.append(contentsOf: be16(payloadLength))
        return Data(bytes)
    }

    public init(decoding datagram: Data) throws {
        guard datagram.count >= UDPConstants.headerSize else { throw ProtocolError.truncatedDatagram }
        guard datagram.count <= UDPConstants.maxDatagramBytes else { throw ProtocolError.datagramTooLarge }
        let bytes = [UInt8](datagram)
        guard bytes[0] == UDPConstants.magic else { throw ProtocolError.badMagic }
        guard bytes[1] == UDPConstants.version else { throw ProtocolError.badVersion }
        guard let channel = Channel(rawValue: bytes[2]) else { throw ProtocolError.badChannel }
        let sessionID = try SessionID(raw: Data(bytes[4..<20]))
        let seq = readUInt64BE(bytes, 20)
        let payloadLength = readUInt16BE(bytes, 28)
        guard Int(payloadLength) == bytes.count - UDPConstants.headerSize else {
            throw ProtocolError.badPayloadLength
        }
        self.init(channel: channel, flags: bytes[3], sessionID: sessionID, seq: seq, payloadLength: payloadLength)
    }
}
