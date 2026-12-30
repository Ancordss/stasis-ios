import Foundation
import StasisProtocol

/// Shared JSON coding: ISO-8601 dates with fractional seconds when decoding,
/// standard ISO-8601 when encoding.
public enum StasisCoding {
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = parseISO8601(raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO-8601 date: \(raw)"
                )
            }
            return date
        }
        return decoder
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatISO8601(date))
        }
        return encoder
    }

    public static func parseISO8601(_ string: String) -> Date? {
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let date = try? fractional.parse(string) {
            return date
        }
        let plain = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        return try? plain.parse(string)
    }

    public static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}

/// Strict base64url without padding (RFC 4648 §5).
public enum Base64URL {
    public static func decode(_ string: String) -> Data? {
        guard !string.isEmpty else { return Data() }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard string.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard string.count % 4 != 1 else { return nil }
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 2 {
            base64 += "=="
        } else if remainder == 3 {
            base64 += "="
        }
        guard let data = Data(base64Encoded: base64), encode(data) == string else {
            return nil
        }
        return data
    }

    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public struct ServerStatus: Codable, Equatable, Sendable {
    public let version: String
    public let tls_fingerprint: String?
    public let udp_port: Int
    public let default_instance_id: UUID
    public let limits: Limits

    public init(
        version: String,
        tls_fingerprint: String? = nil,
        udp_port: Int,
        default_instance_id: UUID,
        limits: Limits
    ) {
        self.version = version
        self.tls_fingerprint = tls_fingerprint
        self.udp_port = udp_port
        self.default_instance_id = default_instance_id
        self.limits = limits
    }
}

public struct Limits: Codable, Equatable, Sendable {
    public let max_concurrent_sessions: Int
    public let session_grace_seconds: Int
    public let inactivity_timeout_seconds: Int
    public let idle_pause_after_seconds: Int
    public let idle_stop_after_seconds: Int
    public let max_upload_bytes: Int64

    public init(
        max_concurrent_sessions: Int,
        session_grace_seconds: Int,
        inactivity_timeout_seconds: Int,
        idle_pause_after_seconds: Int,
        idle_stop_after_seconds: Int,
        max_upload_bytes: Int64
    ) {
        self.max_concurrent_sessions = max_concurrent_sessions
        self.session_grace_seconds = session_grace_seconds
        self.inactivity_timeout_seconds = inactivity_timeout_seconds
        self.idle_pause_after_seconds = idle_pause_after_seconds
        self.idle_stop_after_seconds = idle_stop_after_seconds
        self.max_upload_bytes = max_upload_bytes
    }
}

public enum InstanceState: String, Codable, Equatable, Sendable {
    case stopped, starting, running, paused, stopping
}

public struct Instance: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let state: InstanceState
    public let is_default: Bool
    public let created_at: Date

    public init(id: UUID, name: String, state: InstanceState, is_default: Bool, created_at: Date) {
        self.id = id
        self.name = name
        self.state = state
        self.is_default = is_default
        self.created_at = created_at
    }
}

public struct InstanceCreate: Codable, Equatable, Sendable {
    public let name: String?

    public init(name: String? = nil) {
        self.name = name
    }
}

public struct App: Codable, Equatable, Sendable {
    public let instance_id: UUID
    public let package: String
    public let label: String
    public let version_code: Int64
    public let version_name: String
    public let icon_url: String
    public let size_bytes: Int64?
    public let installed_at: Date

    public init(
        instance_id: UUID,
        package: String,
        label: String,
        version_code: Int64,
        version_name: String,
        icon_url: String,
        size_bytes: Int64? = nil,
        installed_at: Date
    ) {
        self.instance_id = instance_id
        self.package = package
        self.label = label
        self.version_code = version_code
        self.version_name = version_name
        self.icon_url = icon_url
        self.size_bytes = size_bytes
        self.installed_at = installed_at
    }
}

public enum AppInstallState: String, Codable, Equatable, Sendable {
    case validating, installing, installed, failed
}

public struct AppInstall: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let instance_id: UUID
    public let state: AppInstallState
    public let package: String?
    public let label: String?
    public let error: ErrorBody?
    public let created_at: Date
    public let updated_at: Date

    public init(
        id: UUID,
        instance_id: UUID,
        state: AppInstallState,
        package: String? = nil,
        label: String? = nil,
        error: ErrorBody? = nil,
        created_at: Date,
        updated_at: Date
    ) {
        self.id = id
        self.instance_id = instance_id
        self.state = state
        self.package = package
        self.label = label
        self.error = error
        self.created_at = created_at
        self.updated_at = updated_at
    }
}

public struct SessionCapabilities: Codable, Equatable, Sendable {
    public let max_width: Int
    public let max_height: Int
    public let max_fps: Int
    public let video_codecs: [String]
    public let audio_codecs: [String]
    public let max_bitrate_kbps: Int
    public let orientation: String?

    public init(
        max_width: Int,
        max_height: Int,
        max_fps: Int,
        video_codecs: [String],
        audio_codecs: [String],
        max_bitrate_kbps: Int,
        orientation: String? = nil
    ) {
        self.max_width = max_width
        self.max_height = max_height
        self.max_fps = max_fps
        self.video_codecs = video_codecs
        self.audio_codecs = audio_codecs
        self.max_bitrate_kbps = max_bitrate_kbps
        self.orientation = orientation
    }

    public static let free = SessionCapabilities(
        max_width: 720,
        max_height: 1600,
        max_fps: 30,
        video_codecs: ["h264"],
        audio_codecs: ["aac"],
        max_bitrate_kbps: 6000
    )
}

public struct SessionRequest: Codable, Equatable, Sendable {
    public let capabilities: SessionCapabilities

    public init(capabilities: SessionCapabilities = .free) {
        self.capabilities = capabilities
    }
}

public enum SessionState: String, Codable, Equatable, Sendable {
    case preparing, active, suspended, closed
}

public struct SessionParams: Codable, Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let dpi: Int
    public let fps: Int
    public let video_codec: String
    public let video_bitrate_kbps: Int
    public let audio_codec: String

    public init(
        width: Int,
        height: Int,
        dpi: Int,
        fps: Int,
        video_codec: String,
        video_bitrate_kbps: Int,
        audio_codec: String
    ) {
        self.width = width
        self.height = height
        self.dpi = dpi
        self.fps = fps
        self.video_codec = video_codec
        self.video_bitrate_kbps = video_bitrate_kbps
        self.audio_codec = audio_codec
    }
}

public struct Session: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let instance_id: UUID
    public let package: String
    public let state: SessionState
    public let signal_url: String
    public let udp_port: Int
    public let udp_host: String?
    public let params: SessionParams?
    public let reason: String?
    public let created_at: Date

    public init(
        id: UUID,
        instance_id: UUID,
        package: String,
        state: SessionState,
        signal_url: String,
        udp_port: Int,
        udp_host: String? = nil,
        params: SessionParams? = nil,
        reason: String? = nil,
        created_at: Date
    ) {
        self.id = id
        self.instance_id = instance_id
        self.package = package
        self.state = state
        self.signal_url = signal_url
        self.udp_port = udp_port
        self.udp_host = udp_host
        self.params = params
        self.reason = reason
        self.created_at = created_at
    }
}

public struct SessionCreated: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let instance_id: UUID
    public let package: String
    public let state: SessionState
    public let signal_url: String
    public let udp_port: Int
    public let udp_host: String?
    public let params: SessionParams?
    public let reason: String?
    public let created_at: Date
    /// 32 raw bytes decoded from `session_secret` (base64url without padding). The string is not retained.
    public let secret: Data

    public init(
        id: UUID,
        instance_id: UUID,
        package: String,
        state: SessionState,
        signal_url: String,
        udp_port: Int,
        udp_host: String? = nil,
        params: SessionParams? = nil,
        reason: String? = nil,
        created_at: Date,
        secret: Data
    ) {
        self.id = id
        self.instance_id = instance_id
        self.package = package
        self.state = state
        self.signal_url = signal_url
        self.udp_port = udp_port
        self.udp_host = udp_host
        self.params = params
        self.reason = reason
        self.created_at = created_at
        self.secret = secret
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case instance_id
        case package
        case state
        case signal_url
        case udp_port
        case udp_host
        case params
        case reason
        case created_at
        case session_secret
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.instance_id = try container.decode(UUID.self, forKey: .instance_id)
        self.package = try container.decode(String.self, forKey: .package)
        self.state = try container.decode(SessionState.self, forKey: .state)
        self.signal_url = try container.decode(String.self, forKey: .signal_url)
        self.udp_port = try container.decode(Int.self, forKey: .udp_port)
        self.udp_host = try container.decodeIfPresent(String.self, forKey: .udp_host)
        self.params = try container.decodeIfPresent(SessionParams.self, forKey: .params)
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
        self.created_at = try container.decode(Date.self, forKey: .created_at)

        let secretString: String
        do {
            secretString = try container.decode(String.self, forKey: .session_secret)
        } catch {
            throw ProtocolError.authFailed
        }
        guard let secret = Base64URL.decode(secretString), secret.count == 32 else {
            throw ProtocolError.authFailed
        }
        self.secret = secret
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(instance_id, forKey: .instance_id)
        try container.encode(package, forKey: .package)
        try container.encode(state, forKey: .state)
        try container.encode(signal_url, forKey: .signal_url)
        try container.encode(udp_port, forKey: .udp_port)
        try container.encodeIfPresent(udp_host, forKey: .udp_host)
        try container.encodeIfPresent(params, forKey: .params)
        try container.encodeIfPresent(reason, forKey: .reason)
        try container.encode(created_at, forKey: .created_at)
        try container.encode(Base64URL.encode(secret), forKey: .session_secret)
    }
}

public struct MemoryTrimResult: Decodable, Sendable, Equatable {
    public let mem_available_before_kb: Int64
    public let mem_available_after_kb: Int64
    public let freed_kb: Int64

    public init(mem_available_before_kb: Int64, mem_available_after_kb: Int64, freed_kb: Int64) {
        self.mem_available_before_kb = mem_available_before_kb
        self.mem_available_after_kb = mem_available_after_kb
        self.freed_kb = freed_kb
    }
}

public struct ForceStopResult: Decodable, Sendable, Equatable {
    public let packages: [String]

    public init(packages: [String]) {
        self.packages = packages
    }
}
