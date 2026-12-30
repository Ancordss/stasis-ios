import Foundation
import StasisProtocol

/// Subset of the REST API used by `SessionCoordinator`.
public protocol SessionCoordinatorAPI: Sendable {
    func createSession(
        instanceID: UUID,
        package: String,
        capabilities: SessionCapabilities
    ) async throws -> SessionCreated
    func session(id: UUID) async throws -> Session
    func deleteSession(id: UUID) async throws
    func status() async throws -> ServerStatus
}

extension StasisAPI: SessionCoordinatorAPI {}

/// Creates a fresh signaling channel for every WSS connection attempt.
public protocol SessionCoordinatorSignalFactory: Sendable {
    func makeChannel(sessionID: UUID, signalURL: URL) -> any SignalChannel
}

/// Production signaling factory backed by `SignalClient` over a pinned session.
public final class SessionCoordinatorPinnedSignalFactory: SessionCoordinatorSignalFactory, @unchecked Sendable {
    private let token: String
    private let session: URLSession

    public init(profile: ServerProfile, token: String) {
        self.token = token
        self.session = PinnedURLSession.makeSession(pinnedFingerprintHex: profile.tlsFingerprint)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func makeChannel(sessionID: UUID, signalURL: URL) -> any SignalChannel {
        SignalClient(url: signalURL, token: token, session: session)
    }
}

/// Creates a fresh UDP datagram transport for a session's UDP endpoint.
public protocol SessionCoordinatorDatagramFactory: Sendable {
    func makeTransport(host: String, port: UInt16) -> any DatagramTransport
}

public struct SessionCoordinatorUDPFactory: SessionCoordinatorDatagramFactory, Sendable {
    public init() {}

    public func makeTransport(host: String, port: UInt16) -> any DatagramTransport {
        UDPTransport(host: host, port: port)
    }
}

/// Injectable clock used for scheduling and reactive methods.
public protocol SessionCoordinatorClock: Sendable {
    func now() -> TimeInterval
}

public struct SessionCoordinatorSystemClock: SessionCoordinatorClock, Sendable {
    public init() {}

    public func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}

public struct SessionCoordinatorSignalError: Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

extension SessionCoordinatorSignalError {
    static func from(_ error: APIError) -> SessionCoordinatorSignalError {
        switch error {
        case .server(_, let code, let message, _):
            let effectiveMessage = message.isEmpty ? (error.errorDescription ?? "Server error") : message
            return SessionCoordinatorSignalError(code: code, message: effectiveMessage)
        case .tlsPinMismatch:
            return SessionCoordinatorSignalError(
                code: "tls_pin_mismatch",
                message: error.errorDescription ?? "The Server certificate changed"
            )
        case .notConnected:
            return SessionCoordinatorSignalError(
                code: "not_connected",
                message: error.errorDescription ?? "Could not connect"
            )
        case .invalidResponse:
            return SessionCoordinatorSignalError(
                code: "invalid_response",
                message: error.errorDescription ?? "Invalid Server response"
            )
        case .invalidSessionSecret:
            return SessionCoordinatorSignalError(
                code: "invalid_session_secret",
                message: error.errorDescription ?? "The Server returned an invalid session_secret"
            )
        case .invalidUpload:
            return SessionCoordinatorSignalError(
                code: "invalid_upload",
                message: error.errorDescription ?? "Invalid upload"
            )
        case .cancelled:
            return SessionCoordinatorSignalError(
                code: "cancelled",
                message: error.errorDescription ?? "Operation cancelled"
            )
        case .other(let message):
            return SessionCoordinatorSignalError(code: "error", message: message)
        }
    }
}
