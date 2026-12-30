import Foundation
import Testing
@testable import StasisTransport

@Suite("PairingQRPayload")
struct PairingQRPayloadTests {
    private let pin = "4f2b6a0c9d1e8f7a6b5c4d3e2f1a0b9c8d7e6f5a4b3c2d1e0f9a8b7c6d5e4f3a"

    @Test func parsesServerPairingURI() throws {
        let raw = "stasis://pair?v=1&url=https%3A%2F%2Fexample.com%3A8443%2F&code=abcdefgh1234&pin=\(pin)&name=Home"
        let payload = try #require(PairingQRPayload(rawValue: raw))
        #expect(payload.baseURL.absoluteString == "https://example.com:8443")
        #expect(payload.code == "abcdefgh1234")
        #expect(payload.pin == pin)
        #expect(payload.name == "Home")
    }

    @Test func pinAndNameAreOptional() throws {
        let raw = "stasis://pair?v=1&url=https%3A%2F%2Fstasis.example.com&code=abcdefgh1234"
        let payload = try #require(PairingQRPayload(rawValue: raw))
        #expect(payload.baseURL.absoluteString == "https://stasis.example.com")
        #expect(payload.pin == nil)
        #expect(payload.name == nil)
    }

    @Test func rejectsMalformedOrUnsafePayloads() {
        let base = "stasis://pair?v=1&code=abcdefgh1234"
        #expect(PairingQRPayload(rawValue: "") == nil)
        #expect(PairingQRPayload(rawValue: "https://example.com") == nil)
        #expect(PairingQRPayload(rawValue: base + "&url=http%3A%2F%2Fexample.com") == nil)
        #expect(PairingQRPayload(rawValue: "stasis://other?v=1&url=https%3A%2F%2Fexample.com&code=abcdefgh1234") == nil)
        #expect(PairingQRPayload(rawValue: "stasis://pair?v=2&url=https%3A%2F%2Fexample.com&code=abcdefgh1234") == nil)
        #expect(PairingQRPayload(rawValue: base + "&url=https%3A%2F%2Fexample.com&pin=abc") == nil)
        #expect(PairingQRPayload(rawValue: base + "&url=https%3A%2F%2Fexample.com&code=abcdefgh1234") == nil)
        #expect(PairingQRPayload(rawValue: base + "&url=https%3A%2F%2Fexample.com&extra=1") == nil)
        #expect(PairingQRPayload(rawValue: "stasis://pair?v=1&url=https%3A%2F%2Fexample.com&code=short") == nil)
    }
}
