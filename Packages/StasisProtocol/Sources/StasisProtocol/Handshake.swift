import CryptoKit
import Foundation

public enum Handshake {
    public static let helloInfo = "stasis/udp/v1/hello"
    public static let acceptInfo = "stasis/udp/v1/accept"

    private static let secretSize = 32
    private static let nonceSize = 16

    public static func helloPayload(secret: Data, sessionID: SessionID, clientNonce: Data) throws -> Data {
        try validate(secret: secret, nonce: clientNonce)
        let message = Data(helloInfo.utf8) + sessionID.bytes + clientNonce
        let mac = Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: secret)))
        return Data([HandshakeType.hello.rawValue]) + clientNonce + mac
    }

    public static func verifyAccept(
        _ payload: Data,
        secret: Data,
        sessionID: SessionID,
        clientNonce: Data
    ) throws -> Data {
        try validate(secret: secret, nonce: clientNonce)
        let bytes = [UInt8](payload)
        guard bytes.count == UDPConstants.handshakePayloadSize,
              bytes[0] == HandshakeType.accept.rawValue
        else {
            throw ProtocolError.badHandshake
        }
        let serverNonce = Data(bytes[1..<17])
        let mac = Data(bytes[17..<49])
        let message = Data(acceptInfo.utf8) + sessionID.bytes + clientNonce + serverNonce
        guard HMAC<SHA256>.isValidAuthenticationCode(
            mac,
            authenticating: message,
            using: SymmetricKey(data: secret)
        ) else {
            throw ProtocolError.authFailed
        }
        return serverNonce
    }

    private static func validate(secret: Data, nonce: Data) throws {
        guard secret.count == secretSize, nonce.count == nonceSize else {
            throw ProtocolError.invalidKeyMaterial
        }
    }
}
