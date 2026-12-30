import CryptoKit
import Foundation

public enum PacketCipher {
    private static let keySize = 32

    public static func seal(
        channel: Channel,
        flags: UInt8 = 0,
        sessionID: SessionID,
        seq: UInt64,
        plaintext: Data,
        key: SymmetricKey
    ) throws -> Data {
        guard channel != .handshake else { throw ProtocolError.badChannel }
        guard seq >= 1 else { throw ProtocolError.badSequence }
        guard key.bitCount == keySize * 8 else { throw ProtocolError.invalidKeyMaterial }
        guard plaintext.count <= UDPConstants.maxPlaintext else { throw ProtocolError.datagramTooLarge }

        let payloadLength = plaintext.count + UDPConstants.gcmTagSize
        let header = DatagramHeader(
            channel: channel,
            flags: flags,
            sessionID: sessionID,
            seq: seq,
            payloadLength: UInt16(payloadLength)
        )
        let headerBytes = header.encoded()
        let nonce = try AES.GCM.Nonce(data: makeNonce(seq: seq))
        let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: headerBytes)

        var datagram = headerBytes
        datagram.append(box.ciphertext)
        datagram.append(box.tag)
        return datagram
    }

    public static func open(_ datagram: Data, key: SymmetricKey) throws -> (header: DatagramHeader, plaintext: Data) {
        let header = try DatagramHeader(decoding: datagram)
        guard header.channel != .handshake else { throw ProtocolError.badChannel }
        guard header.seq >= 1 else { throw ProtocolError.badSequence }
        guard key.bitCount == keySize * 8 else { throw ProtocolError.invalidKeyMaterial }

        let payloadLength = Int(header.payloadLength)
        guard payloadLength >= UDPConstants.gcmTagSize else { throw ProtocolError.badPayloadLength }

        let bytes = [UInt8](datagram)
        let payload = bytes[UDPConstants.headerSize...]
        let ciphertext = Data(payload.prefix(payloadLength - UDPConstants.gcmTagSize))
        let tag = Data(payload.suffix(UDPConstants.gcmTagSize))
        let headerBytes = Data(bytes[0..<UDPConstants.headerSize])

        do {
            let nonce = try AES.GCM.Nonce(data: makeNonce(seq: header.seq))
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext = try AES.GCM.open(box, using: key, authenticating: headerBytes)
            return (header, plaintext)
        } catch {
            throw ProtocolError.authFailed
        }
    }

    private static func makeNonce(seq: UInt64) -> Data {
        Data([0, 0, 0, 0] + be64(seq))
    }
}
