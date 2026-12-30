import Foundation

public enum SignalEvent: Equatable, Sendable {
    case state(SessionState, SessionParams?, reason: String?)
    case error(code: String, message: String)
    case pong(id: Int)
    case disconnected
}

public enum SignalOutbound: Equatable, Sendable {
    case suspend
    case close
    case ping(id: Int)
}

public enum SignalCodecError: Error, Equatable {
    case badMessage
}

public enum SignalMessageCodec {
    private struct StateMessage: Decodable {
        let type: String
        let state: SessionState
        let params: SessionParams?
        let reason: String?
    }

    private struct ErrorMessage: Decodable {
        let type: String
        let code: String
        let message: String
    }

    private struct PongMessage: Decodable {
        let type: String
        let id: Int
    }

    public static func decode(_ text: String) -> SignalEvent? {
        guard let data = text.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        if let stateMessage = try? decoder.decode(StateMessage.self, from: data) {
            return .state(stateMessage.state, stateMessage.params, reason: stateMessage.reason)
        }
        if let errorMessage = try? decoder.decode(ErrorMessage.self, from: data) {
            return .error(code: errorMessage.code, message: errorMessage.message)
        }
        if let pongMessage = try? decoder.decode(PongMessage.self, from: data) {
            return .pong(id: pongMessage.id)
        }
        return nil
    }

    public static func encode(_ outbound: SignalOutbound) throws -> String {
        switch outbound {
        case .suspend:
            return #"{"type":"suspend"}"#
        case .close:
            return #"{"type":"close"}"#
        case .ping(let id):
            return "{\"type\":\"ping\",\"id\":\(id)}"
        }
    }
}

public protocol SignalChannel: Sendable {
    var events: AsyncStream<SignalEvent> { get }
    func connect() async throws
    func send(_ outbound: SignalOutbound) async throws
    func disconnect()
}

public final class SignalClient: SignalChannel, @unchecked Sendable {
    private let request: URLRequest
    private let session: URLSession
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var continuation: AsyncStream<SignalEvent>.Continuation?
    public let events: AsyncStream<SignalEvent>

    public init(url: URL, token: String, session: URLSession) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        self.request = request
        self.session = session
        var streamContinuation: AsyncStream<SignalEvent>.Continuation!
        self.events = AsyncStream { continuation in
            streamContinuation = continuation
        }
        self.continuation = streamContinuation
    }

    private func storeTask(_ socket: URLSessionWebSocketTask?) -> URLSessionWebSocketTask? {
        lock.lock()
        defer { lock.unlock() }
        let previous = task
        task = socket
        return previous
    }

    private func currentTask() -> URLSessionWebSocketTask? {
        lock.lock()
        defer { lock.unlock() }
        return task
    }

    public func connect() async throws {
        let socket = session.webSocketTask(with: request)
        _ = storeTask(socket)
        socket.resume()
        try Task.checkCancellation()
        Task { [weak self] in
            await self?.receiveLoop(socket)
        }
    }

    private func receiveLoop(_ socket: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await socket.receive()
                let text: String
                switch message {
                case .string(let value):
                    text = value
                case .data(let data):
                    guard let value = String(data: data, encoding: .utf8) else { continue }
                    text = value
                @unknown default:
                    continue
                }
                if let event = SignalMessageCodec.decode(text) {
                    continuation?.yield(event)
                }
            } catch {
                continuation?.yield(.disconnected)
                continuation?.finish()
                return
            }
        }
    }

    public func send(_ outbound: SignalOutbound) async throws {
        let text = try SignalMessageCodec.encode(outbound)
        guard let socket = currentTask() else { throw SignalCodecError.badMessage }
        try await socket.send(.string(text))
    }

    public func disconnect() {
        let socket = storeTask(nil)
        socket?.cancel(with: .normalClosure, reason: nil)
        continuation?.finish()
    }
}
