import CryptoKit
import Foundation
import Testing
@testable import StasisProtocol

private let goldenSecret = Data(repeating: 0x0b, count: 32)
private let goldenSessionID = try! SessionID(hex: "000102030405060708090a0b0c0d0e0f")
private let goldenClientNonce = hexData("101112131415161718191a1b1c1d1e1f")
private let goldenServerNonce = hexData("202122232425262728292a2b2c2d2e2f")
private let goldenAcceptPayload = hexData(
    "02202122232425262728292a2b2c2d2e2f31a025eaf4ad69b2ce378c3034c2857fcb27c9de5b850857dc6bf0d61ed8c3b7"
)
private let goldenKeyMaterial = (
    clientNonce: hexData("000102030405060708090a0b0c0d0e0f"),
    serverNonce: hexData("101112131415161718191a1b1c1d1e1f")
)
private let s2cVideoKeyHex = "e59cb40be960ee4d7ae14e91eed2bd0b89e0744a5a73a3455d18a6ceb1578e03"
private let goldenDatagramHex = "53010100000102030405060708090a0b0c0d0e0f0000000000000001001d"
    + "e0b78d6b7b737e2ed7f538808cc52133de37f71bf3f62ba245970ec642"
private let goldenDatagram = hexData(goldenDatagramHex)
private let goldenHeaderHex = "53010100000102030405060708090a0b0c0d0e0f0000000000000001001d"
private let goldenPayload = hexData("e0b78d6b7b737e2ed7f538808cc52133de37f71bf3f62ba245970ec642")

private func hexData(_ hex: String) -> Data {
    var bytes = [UInt8]()
    bytes.reserveCapacity(hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        guard let byte = UInt8(hex[index..<next], radix: 16) else {
            fatalError("invalid hex \(hex)")
        }
        bytes.append(byte)
        index = next
    }
    return Data(bytes)
}

private func hexString(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

private func keyData(_ key: SymmetricKey) -> Data {
    key.withUnsafeBytes { Data($0) }
}

private func flipped(_ data: Data, at index: Int, mask: UInt8 = 0x01) -> Data {
    var copy = data
    copy[copy.startIndex + index] ^= mask
    return copy
}

@Test func handshakeGolden() throws {
    let hello = try Handshake.helloPayload(
        secret: goldenSecret,
        sessionID: goldenSessionID,
        clientNonce: goldenClientNonce
    )
    #expect(hexString(hello) == "01101112131415161718191a1b1c1d1e1f5e34d3b0c5a1805fba1d7ed153cb1f2552a622123be8f744c697632cd8d31312")
    #expect(hello.count == UDPConstants.handshakePayloadSize)

    let serverNonce = try Handshake.verifyAccept(
        goldenAcceptPayload,
        secret: goldenSecret,
        sessionID: goldenSessionID,
        clientNonce: goldenClientNonce
    )
    #expect(serverNonce == goldenServerNonce)
}

@Test func handshakeRejectsTampering() throws {
    #expect(throws: ProtocolError.authFailed) {
        _ = try Handshake.verifyAccept(
            flipped(goldenAcceptPayload, at: 48),
            secret: goldenSecret,
            sessionID: goldenSessionID,
            clientNonce: goldenClientNonce
        )
    }
    #expect(throws: ProtocolError.authFailed) {
        _ = try Handshake.verifyAccept(
            flipped(goldenAcceptPayload, at: 1),
            secret: goldenSecret,
            sessionID: goldenSessionID,
            clientNonce: goldenClientNonce
        )
    }
    var wrongType = goldenAcceptPayload
    wrongType[wrongType.startIndex] = HandshakeType.hello.rawValue
    #expect(throws: ProtocolError.badHandshake) {
        _ = try Handshake.verifyAccept(
            wrongType,
            secret: goldenSecret,
            sessionID: goldenSessionID,
            clientNonce: goldenClientNonce
        )
    }
    #expect(throws: ProtocolError.badHandshake) {
        _ = try Handshake.verifyAccept(
            Data(goldenAcceptPayload.prefix(48)),
            secret: goldenSecret,
            sessionID: goldenSessionID,
            clientNonce: goldenClientNonce
        )
    }
    #expect(throws: ProtocolError.badHandshake) {
        _ = try Handshake.verifyAccept(
            goldenAcceptPayload + Data([0x00]),
            secret: goldenSecret,
            sessionID: goldenSessionID,
            clientNonce: goldenClientNonce
        )
    }
    let otherSessionID = try SessionID(hex: "000102030405060708090a0b0c0d0e10")
    #expect(throws: ProtocolError.authFailed) {
        _ = try Handshake.verifyAccept(
            goldenAcceptPayload,
            secret: goldenSecret,
            sessionID: otherSessionID,
            clientNonce: goldenClientNonce
        )
    }
    #expect(throws: ProtocolError.authFailed) {
        _ = try Handshake.verifyAccept(
            goldenAcceptPayload,
            secret: goldenSecret,
            sessionID: goldenSessionID,
            clientNonce: flipped(goldenClientNonce, at: 0)
        )
    }
}

@Test func handshakeRejectsInvalidKeyMaterial() {
    let shortSecret = Data(repeating: 0x0b, count: 31)
    let shortNonce = Data(repeating: 0x10, count: 15)
    #expect(throws: ProtocolError.invalidKeyMaterial) {
        _ = try Handshake.helloPayload(
            secret: shortSecret,
            sessionID: goldenSessionID,
            clientNonce: goldenClientNonce
        )
    }
    #expect(throws: ProtocolError.invalidKeyMaterial) {
        _ = try Handshake.helloPayload(
            secret: goldenSecret,
            sessionID: goldenSessionID,
            clientNonce: shortNonce
        )
    }
    #expect(throws: ProtocolError.invalidKeyMaterial) {
        _ = try Handshake.verifyAccept(
            goldenAcceptPayload,
            secret: shortSecret,
            sessionID: goldenSessionID,
            clientNonce: goldenClientNonce
        )
    }
    #expect(throws: ProtocolError.invalidKeyMaterial) {
        _ = try Handshake.verifyAccept(
            goldenAcceptPayload,
            secret: goldenSecret,
            sessionID: goldenSessionID,
            clientNonce: shortNonce
        )
    }
}

@Test func hkdfGolden() throws {
    let keys = try SessionKeys.derive(
        secret: goldenSecret,
        clientNonce: goldenKeyMaterial.clientNonce,
        serverNonce: goldenKeyMaterial.serverNonce
    )
    #expect(hexString(keyData(keys.s2cVideo)) == s2cVideoKeyHex)
    #expect(hexString(keyData(keys.s2cAudio)) == "ed5a70714489a887c9cec5caf50500385886ece4c77a5e645fe189e2aa170f30")
    #expect(hexString(keyData(keys.s2cFeedback)) == "1090bf4c66d4f1beb6c8cfaa3cbfbe0f1c5c70208a89ea88cb1bfa677729ff76")
    #expect(hexString(keyData(keys.c2sInput)) == "7c225c789cf322dc9aa513b8daa823825a48b513d05df6c7febc8c9cf983c153")
    #expect(hexString(keyData(keys.c2sFeedback)) == "cfc71ca0534432a7f2328c7be4f17c6a5e43eeecf7ee1919f2cb7056c48ed25f")
    #expect(keys.s2cVideo.bitCount == 256)
    #expect(keys.s2cAudio.bitCount == 256)
    #expect(keys.s2cFeedback.bitCount == 256)
    #expect(keys.c2sInput.bitCount == 256)
    #expect(keys.c2sFeedback.bitCount == 256)
}

@Test func hkdfRejectsInvalidKeyMaterial() {
    #expect(throws: ProtocolError.invalidKeyMaterial) {
        _ = try SessionKeys.derive(
            secret: Data(repeating: 0x0b, count: 31),
            clientNonce: Data(repeating: 0x00, count: 16),
            serverNonce: Data(repeating: 0x01, count: 16)
        )
    }
    #expect(throws: ProtocolError.invalidKeyMaterial) {
        _ = try SessionKeys.derive(
            secret: Data(repeating: 0x0b, count: 32),
            clientNonce: Data(repeating: 0x00, count: 15),
            serverNonce: Data(repeating: 0x01, count: 16)
        )
    }
    #expect(throws: ProtocolError.invalidKeyMaterial) {
        _ = try SessionKeys.derive(
            secret: Data(repeating: 0x0b, count: 32),
            clientNonce: Data(repeating: 0x00, count: 16),
            serverNonce: Data(repeating: 0x01, count: 15)
        )
    }
}

@Test func packetCipherSealGolden() throws {
    let key = SymmetricKey(data: hexData(s2cVideoKeyHex))
    let sealed = try PacketCipher.seal(
        channel: .video,
        flags: 0,
        sessionID: goldenSessionID,
        seq: 1,
        plaintext: Data("stasis-golden".utf8),
        key: key
    )
    #expect(hexString(sealed) == goldenDatagramHex)
    #expect(sealed.count == UDPConstants.headerSize + 13 + UDPConstants.gcmTagSize)
}

@Test func packetCipherOpenGolden() throws {
    let key = SymmetricKey(data: hexData(s2cVideoKeyHex))
    let (header, plaintext) = try PacketCipher.open(goldenDatagram, key: key)
    #expect(header == DatagramHeader(
        channel: .video,
        flags: 0,
        sessionID: goldenSessionID,
        seq: 1,
        payloadLength: 29
    ))
    #expect(plaintext == Data("stasis-golden".utf8))
}

@Test func packetCipherRoundTripsEachMediaChannel() throws {
    let key = SymmetricKey(data: hexData(s2cVideoKeyHex))
    let channels: [Channel] = [.video, .audio, .input, .feedback]
    for (offset, channel) in channels.enumerated() {
        let seq = UInt64(offset + 1) * 7
        let plaintext = Data((0..<(offset + 1) * 10).map { UInt8(($0 * 13) & 0xff) })
        let datagram = try PacketCipher.seal(
            channel: channel,
            flags: 0x5a,
            sessionID: goldenSessionID,
            seq: seq,
            plaintext: plaintext,
            key: key
        )
        let (header, opened) = try PacketCipher.open(datagram, key: key)
        #expect(header == DatagramHeader(
            channel: channel,
            flags: 0x5a,
            sessionID: goldenSessionID,
            seq: seq,
            payloadLength: UInt16(plaintext.count + UDPConstants.gcmTagSize)
        ))
        #expect(opened == plaintext)
    }
}

@Test func packetCipherRejectsInvalidSealInputs() {
    let key = SymmetricKey(data: hexData(s2cVideoKeyHex))
    #expect(throws: ProtocolError.badChannel) {
        _ = try PacketCipher.seal(
            channel: .handshake,
            flags: 0,
            sessionID: goldenSessionID,
            seq: 1,
            plaintext: Data("hello".utf8),
            key: key
        )
    }
    #expect(throws: ProtocolError.badSequence) {
        _ = try PacketCipher.seal(
            channel: .video,
            flags: 0,
            sessionID: goldenSessionID,
            seq: 0,
            plaintext: Data("hello".utf8),
            key: key
        )
    }
    #expect(throws: ProtocolError.datagramTooLarge) {
        _ = try PacketCipher.seal(
            channel: .video,
            flags: 0,
            sessionID: goldenSessionID,
            seq: 1,
            plaintext: Data(repeating: 0xaa, count: UDPConstants.maxPlaintext + 1),
            key: key
        )
    }
}

@Test func packetCipherAcceptsMaximumPlaintext() throws {
    let key = SymmetricKey(data: hexData(s2cVideoKeyHex))
    let plaintext = Data(repeating: 0xab, count: UDPConstants.maxPlaintext)
    let datagram = try PacketCipher.seal(
        channel: .audio,
        flags: 0,
        sessionID: goldenSessionID,
        seq: 9,
        plaintext: plaintext,
        key: key
    )
    #expect(datagram.count == UDPConstants.maxDatagramBytes)
    let (header, opened) = try PacketCipher.open(datagram, key: key)
    #expect(header.payloadLength == UInt16(UDPConstants.maxPlaintext + UDPConstants.gcmTagSize))
    #expect(opened == plaintext)
}

@Test func packetCipherOpenRejectsInvalidDatagrams() throws {
    let key = SymmetricKey(data: hexData(s2cVideoKeyHex))
    let otherKey = SymmetricKey(data: hexData("ed5a70714489a887c9cec5caf50500385886ece4c77a5e645fe189e2aa170f30"))

    #expect(throws: ProtocolError.badChannel) {
        _ = try PacketCipher.open(flipped(goldenDatagram, at: 2), key: key)
    }

    let seqZero = DatagramHeader(
        channel: .video,
        flags: 0,
        sessionID: goldenSessionID,
        seq: 0,
        payloadLength: UInt16(goldenPayload.count)
    ).encoded() + goldenPayload
    #expect(throws: ProtocolError.badSequence) {
        _ = try PacketCipher.open(seqZero, key: key)
    }

    #expect(throws: ProtocolError.authFailed) {
        _ = try PacketCipher.open(flipped(goldenDatagram, at: UDPConstants.headerSize), key: key)
    }
    #expect(throws: ProtocolError.authFailed) {
        _ = try PacketCipher.open(flipped(goldenDatagram, at: goldenDatagram.count - 1), key: key)
    }
    #expect(throws: ProtocolError.authFailed) {
        _ = try PacketCipher.open(flipped(goldenDatagram, at: 5), key: key)
    }
    #expect(throws: ProtocolError.authFailed) {
        _ = try PacketCipher.open(goldenDatagram, key: otherKey)
    }

    #expect(throws: ProtocolError.truncatedDatagram) {
        _ = try PacketCipher.open(Data(goldenDatagram.prefix(UDPConstants.headerSize - 1)), key: key)
    }

    #expect(throws: ProtocolError.datagramTooLarge) {
        _ = try PacketCipher.open(goldenDatagram + Data(repeating: 0, count: UDPConstants.maxDatagramBytes), key: key)
    }

    let shortPayloadDatagram = DatagramHeader(
        channel: .video,
        flags: 0,
        sessionID: goldenSessionID,
        seq: 1,
        payloadLength: 15
    ).encoded() + Data(repeating: 0, count: 15)
    #expect(throws: ProtocolError.badPayloadLength) {
        _ = try PacketCipher.open(shortPayloadDatagram, key: key)
    }
}

@Test func replayWindowSlidingSemantics() {
    var window = ReplayWindow()
    #expect(window.allow(seq: 0) == false)
    #expect(window.allow(seq: 1) == true)
    #expect(window.allow(seq: 1) == false)
    #expect(window.allow(seq: 1024) == true)
    #expect(window.allow(seq: 2048) == true)
    #expect(window.allow(seq: 1024) == false)
    #expect(window.allow(seq: 1025) == true)
    #expect(window.allow(seq: 1025) == false)
}

@Test func replayWindowResetClearsHistory() {
    var window = ReplayWindow()
    #expect(window.allow(seq: 42) == true)
    #expect(window.allow(seq: 42) == false)
    window.reset()
    #expect(window.allow(seq: 42) == true)
    #expect(window.allow(seq: 42) == false)
}
