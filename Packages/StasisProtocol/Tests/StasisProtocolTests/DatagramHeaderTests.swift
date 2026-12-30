import Foundation
import Testing
@testable import StasisProtocol

@Test func headerRoundTripGolden() throws {
    let sid = try SessionID(hex: "000102030405060708090a0b0c0d0e0f")
    let h = DatagramHeader(channel: .video, flags: 0, sessionID: sid, seq: 0x0102030405060708, payloadLength: 3)
    let encoded = h.encoded()
    #expect(encoded == Data([
        0x53, 0x01, 0x01, 0x00,
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f,
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
        0x00, 0x03,
    ]))
    let datagram = encoded + Data([0xaa, 0xbb, 0xcc])
    let decoded = try DatagramHeader(decoding: datagram)
    #expect(decoded == h)
}

@Test func rejectsInvalidHeaders() throws {
    let sid = try SessionID(hex: "000102030405060708090a0b0c0d0e0f")
    let good = DatagramHeader(channel: .video, flags: 0, sessionID: sid, seq: 1, payloadLength: 0).encoded()
    #expect(throws: ProtocolError.badMagic) { _ = try DatagramHeader(decoding: Data([0x00]) + good.dropFirst()) }
    #expect(throws: ProtocolError.badVersion) { _ = try DatagramHeader(decoding: Data([0x53, 0x02]) + good.dropFirst(2)) }
    #expect(throws: ProtocolError.badChannel) { _ = try DatagramHeader(decoding: Data([0x53, 0x01, 0x05]) + good.dropFirst(3)) }
    #expect(throws: ProtocolError.truncatedDatagram) { _ = try DatagramHeader(decoding: good.dropLast()) }
    #expect(throws: ProtocolError.badPayloadLength) { _ = try DatagramHeader(decoding: good + Data([0x00])) }
    #expect(throws: ProtocolError.datagramTooLarge) { _ = try DatagramHeader(decoding: good + Data(repeating: 0, count: 1200)) }
}

@Test func sessionIDParsing() throws {
    let uuid = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let sid = SessionID(uuid: uuid)
    #expect(sid.hex == "11111111222233334444555555555555")
    let fromUUIDString = try SessionID(string: "11111111-2222-3333-4444-555555555555")
    #expect(fromUUIDString == sid)
    let fromBareHex = try SessionID(string: "11111111222233334444555555555555")
    #expect(fromBareHex == sid)
    let fromHex = try SessionID(hex: "11111111222233334444555555555555")
    #expect(fromHex == sid)
    let upper = try SessionID(hex: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
    let lower = try SessionID(hex: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    #expect(upper == lower)
    #expect(throws: ProtocolError.invalidSessionID) { _ = try SessionID(string: "not-a-uuid") }
    #expect(throws: ProtocolError.invalidSessionID) { _ = try SessionID(hex: "zz") }
    let encoded = try JSONEncoder().encode(sid)
    #expect(String(data: encoded, encoding: .utf8) == "\"11111111-2222-3333-4444-555555555555\"")
    #expect(try JSONDecoder().decode(SessionID.self, from: encoded) == sid)
}
