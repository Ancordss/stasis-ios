import CryptoKit
import Foundation
import Security

public enum TLSFingerprint {
    /// Lowercase hex SHA-256 of the given bytes.
    public static func hex(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Lowercase hex SHA-256 of the leaf certificate DER bytes.
    public static func hex(certificate: SecCertificate) -> String {
        hex(data: SecCertificateCopyData(certificate) as Data)
    }

    /// Extracts the leaf certificate from a trust chain.
    public static func leafCertificate(from trust: SecTrust) -> SecCertificate? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] else {
            return nil
        }
        return chain.first
    }

    /// Lowercase hex SHA-256 of a `SecTrust` leaf, or nil if there is no chain.
    public static func leafHex(from trust: SecTrust) -> String? {
        guard let leaf = leafCertificate(from: trust) else { return nil }
        return hex(certificate: leaf)
    }

    /// Constant-time comparison of two strings (their UTF-8 bytes).
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<left.count {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }
}
