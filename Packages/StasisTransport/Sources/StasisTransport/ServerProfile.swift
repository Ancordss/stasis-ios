import Foundation

public struct ServerProfile: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public let baseURL: URL
    public let tlsFingerprint: String

    public init(id: UUID = UUID(), name: String, baseURL: URL, tlsFingerprint: String) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.tlsFingerprint = tlsFingerprint
    }

    public init(id: UUID = UUID(), baseURL: URL, tlsFingerprint: String) {
        self.init(id: id, name: ServerProfile.defaultName(for: baseURL), baseURL: baseURL, tlsFingerprint: tlsFingerprint)
    }

    /// Normalizes the base URL: requires HTTPS, non-empty host, no query/fragment, and no trailing `/`.
    public static func normalizeBaseURL(_ url: URL) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "https" else {
            throw APIError.other(message: "The base URL must use HTTPS")
        }
        guard let host = components.host, !host.isEmpty else {
            throw APIError.other(message: "The base URL has no valid host")
        }
        guard components.user == nil, components.password == nil else {
            throw APIError.other(message: "The base URL must not include credentials")
        }
        guard components.query == nil, components.fragment == nil else {
            throw APIError.other(message: "The base URL must not include a query or fragment")
        }
        components.scheme = "https"
        if components.port == 443 {
            components.port = nil
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path
        guard let normalized = components.url else {
            throw APIError.other(message: "The base URL is invalid")
        }
        return normalized
    }

    /// Default profile name: host, with `:port` if not 443.
    public static func defaultName(for baseURL: URL) -> String {
        let host = baseURL.host ?? ""
        let displayHost = host.contains(":") ? "[\(host)]" : host
        if let port = baseURL.port, port != 443 {
            return "\(displayHost):\(port)"
        }
        return displayHost
    }
}

public struct PairingProbe: Codable, Equatable, Sendable {
    public let observedFingerprintHex: String
    public let isSystemTrusted: Bool

    public init(observedFingerprintHex: String, isSystemTrusted: Bool = false) {
        self.observedFingerprintHex = observedFingerprintHex
        self.isSystemTrusted = isSystemTrusted
    }

    private enum CodingKeys: String, CodingKey {
        case observedFingerprintHex
        case isSystemTrusted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        observedFingerprintHex = try container.decode(String.self, forKey: .observedFingerprintHex)
        isSystemTrusted = try container.decodeIfPresent(Bool.self, forKey: .isSystemTrusted) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(observedFingerprintHex, forKey: .observedFingerprintHex)
        try container.encode(isSystemTrusted, forKey: .isSystemTrusted)
    }
}

public struct PairingResult: Codable, Equatable, Sendable {
    public let profile: ServerProfile
    public let status: ServerStatus

    public init(profile: ServerProfile, status: ServerStatus) {
        self.profile = profile
        self.status = status
    }
}

public struct PairingCode: Codable, Equatable, Sendable {
    public let code: String
    public let expires_at: Date
    public let pairing_uri: String

    public init(code: String, expires_at: Date, pairing_uri: String) {
        self.code = code
        self.expires_at = expires_at
        self.pairing_uri = pairing_uri
    }
}

public struct ServerLogEntry: Codable, Equatable, Sendable {
    public let seq: UInt64
    public let time: Date
    public let level: String
    public let message: String
    public let attrs: [String: String]?

    public init(
        seq: UInt64,
        time: Date,
        level: String,
        message: String,
        attrs: [String: String]? = nil
    ) {
        self.seq = seq
        self.time = time
        self.level = level
        self.message = message
        self.attrs = attrs
    }
}

public struct ServerLogsResponse: Codable, Equatable, Sendable {
    public let entries: [ServerLogEntry]
    public let latest_seq: UInt64
    public let dropped: UInt64

    public init(entries: [ServerLogEntry], latest_seq: UInt64, dropped: UInt64) {
        self.entries = entries
        self.latest_seq = latest_seq
        self.dropped = dropped
    }
}

public protocol ServerProfileStore: Sendable {
    func saveActiveProfile(_ profile: ServerProfile)
    func activeProfile() -> ServerProfile?
    func clearActiveProfile()
    func saveStatus(_ status: ServerStatus, for profileID: UUID)
    func status(for profileID: UUID) -> ServerStatus?
    func removeStatus(for profileID: UUID)
}

/// Non-sensitive persistence in UserDefaults: active profile (including pin) and per-profile status.
public final class UserDefaultsServerProfileStore: ServerProfileStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let keyPrefix: String

    public init(defaults: UserDefaults = .standard, keyPrefix: String = "app.stasis.ios.") {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    private var activeProfileKey: String {
        keyPrefix + "activeProfile"
    }

    private func statusKey(for profileID: UUID) -> String {
        keyPrefix + "status." + profileID.uuidString
    }

    public func saveActiveProfile(_ profile: ServerProfile) {
        guard let data = try? StasisCoding.makeEncoder().encode(profile) else { return }
        defaults.set(data, forKey: activeProfileKey)
    }

    public func activeProfile() -> ServerProfile? {
        guard let data = defaults.data(forKey: activeProfileKey) else { return nil }
        return try? StasisCoding.makeDecoder().decode(ServerProfile.self, from: data)
    }

    public func clearActiveProfile() {
        defaults.removeObject(forKey: activeProfileKey)
    }

    public func saveStatus(_ status: ServerStatus, for profileID: UUID) {
        guard let data = try? StasisCoding.makeEncoder().encode(status) else { return }
        defaults.set(data, forKey: statusKey(for: profileID))
    }

    public func status(for profileID: UUID) -> ServerStatus? {
        guard let data = defaults.data(forKey: statusKey(for: profileID)) else { return nil }
        return try? StasisCoding.makeDecoder().decode(ServerStatus.self, from: data)
    }

    public func removeStatus(for profileID: UUID) {
        defaults.removeObject(forKey: statusKey(for: profileID))
    }
}
