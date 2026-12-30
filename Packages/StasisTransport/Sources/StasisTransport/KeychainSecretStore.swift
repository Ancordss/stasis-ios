import Foundation
import Security

public protocol SecretStore: Sendable {
    func saveToken(_ token: String, profileID: UUID) throws
    func token(profileID: UUID) throws -> String?
    func deleteToken(profileID: UUID) throws
}

public enum SecretStoreError: Error, Equatable, Sendable {
    case keychain(OSStatus)
    case invalidTokenData
}

/// Stores the bearer token in Keychain (non-sensitive profile and pin live in UserDefaults).
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    public static let defaultService = "app.stasis.ios.server"

    private let service: String

    public init(service: String = KeychainSecretStore.defaultService) {
        self.service = service
    }

    private func baseQuery(profileID: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: profileID.uuidString,
        ]
    }

    public func saveToken(_ token: String, profileID: UUID) throws {
        let data = Data(token.utf8)
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(
            baseQuery(profileID: profileID) as CFDictionary,
            attributes as CFDictionary
        )
        if status == errSecItemNotFound {
            var addQuery = baseQuery(profileID: profileID)
            for (key, value) in attributes {
                addQuery[key] = value
            }
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychain(status)
        }
    }

    public func token(profileID: UUID) throws -> String? {
        var query = baseQuery(profileID: profileID)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychain(status)
        }
        guard let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.invalidTokenData
        }
        return token
    }

    public func deleteToken(profileID: UUID) throws {
        let status = SecItemDelete(baseQuery(profileID: profileID) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw SecretStoreError.keychain(status)
    }
}
