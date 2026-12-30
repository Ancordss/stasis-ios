import CryptoKit
import Foundation

public struct SessionKeys: Sendable {
    public let s2cVideo: SymmetricKey
    public let s2cAudio: SymmetricKey
    public let s2cFeedback: SymmetricKey
    public let c2sInput: SymmetricKey
    public let c2sFeedback: SymmetricKey

    private static let secretSize = 32
    private static let nonceSize = 16
    private static let keySize = 32

    private static let infoS2CVideo = "stasis/udp/v1/s2c/video"
    private static let infoS2CAudio = "stasis/udp/v1/s2c/audio"
    private static let infoS2CFeedback = "stasis/udp/v1/s2c/feedback"
    private static let infoC2SInput = "stasis/udp/v1/c2s/input"
    private static let infoC2SFeedback = "stasis/udp/v1/c2s/feedback"

    public static func derive(secret: Data, clientNonce: Data, serverNonce: Data) throws -> SessionKeys {
        guard secret.count == secretSize,
              clientNonce.count == nonceSize,
              serverNonce.count == nonceSize
        else {
            throw ProtocolError.invalidKeyMaterial
        }
        let salt = clientNonce + serverNonce
        let inputKeyMaterial = SymmetricKey(data: secret)

        func deriveKey(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: inputKeyMaterial,
                salt: salt,
                info: Data(info.utf8),
                outputByteCount: keySize
            )
        }

        return SessionKeys(
            s2cVideo: deriveKey(infoS2CVideo),
            s2cAudio: deriveKey(infoS2CAudio),
            s2cFeedback: deriveKey(infoS2CFeedback),
            c2sInput: deriveKey(infoC2SInput),
            c2sFeedback: deriveKey(infoC2SFeedback)
        )
    }
}
