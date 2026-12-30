import Foundation

public struct AudioPacket: Equatable, Sendable {
    private static let configFlag: UInt8 = 1 << 0

    public var ptsMicros: Int64
    public var config: Bool
    public var payload: Data

    public init(ptsMicros: Int64, config: Bool, payload: Data) {
        self.ptsMicros = ptsMicros
        self.config = config
        self.payload = payload
    }

    public func encoded() throws -> Data {
        guard !payload.isEmpty else {
            throw ProtocolError.truncatedDatagram
        }
        guard payload.count <= UDPConstants.audioMaxDataSize else {
            throw ProtocolError.datagramTooLarge
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(UDPConstants.audioHeaderSize + payload.count)
        bytes.append(contentsOf: be64(UInt64(bitPattern: ptsMicros)))
        bytes.append(config ? Self.configFlag : 0)
        bytes.append(contentsOf: [0, 0, 0])
        bytes.append(contentsOf: payload)
        return Data(bytes)
    }

    public init(decoding datagram: Data) throws {
        guard datagram.count >= UDPConstants.audioHeaderSize + 1 else {
            throw ProtocolError.truncatedDatagram
        }
        let bytes = [UInt8](datagram)
        let payloadLength = bytes.count - UDPConstants.audioHeaderSize
        guard payloadLength <= UDPConstants.audioMaxDataSize else {
            throw ProtocolError.datagramTooLarge
        }
        let flags = bytes[8]
        guard flags & ~Self.configFlag == 0 else {
            throw ProtocolError.invalidInput
        }
        guard bytes[9] == 0, bytes[10] == 0, bytes[11] == 0 else {
            throw ProtocolError.invalidInput
        }
        self.init(
            ptsMicros: Int64(bitPattern: readUInt64BE(bytes, 0)),
            config: flags & Self.configFlag != 0,
            payload: Data(bytes[UDPConstants.audioHeaderSize...])
        )
    }
}
