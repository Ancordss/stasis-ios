import Foundation
import Network

public protocol DatagramTransport: Sendable {
    func send(_ datagram: Data) async throws
    func receive() -> AsyncStream<Data>
    func cancel()
}

public enum UDPTransportError: Error, Equatable, Sendable {
    case startFailed
    case sendFailed
    case startTimeout
    case sendTimeout
}

private final class ResumeOnceGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func run(_ body: () -> Void) {
        lock.lock()
        let shouldRun = !resumed
        if shouldRun { resumed = true }
        lock.unlock()
        if shouldRun { body() }
    }
}

public final class UDPTransport: DatagramTransport, @unchecked Sendable {
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let queue: DispatchQueue
    private let startTimeout: TimeInterval = 3.0
    private let sendTimeout: TimeInterval = 1.5
    private let lock = NSLock()
    private var connection: NWConnection
    private var started = false
    private var receiveContinuation: AsyncStream<Data>.Continuation?
    public let datagrams: AsyncStream<Data>

    public init(host: String, port: UInt16, queue: DispatchQueue = DispatchQueue(label: "app.stasis.udp")) {
        let endpointHost = NWEndpoint.Host(host)
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? .any
        self.host = endpointHost
        self.port = endpointPort
        self.queue = queue
        self.connection = Self.makeConnection(host: endpointHost, port: endpointPort)
        var streamContinuation: AsyncStream<Data>.Continuation!
        self.datagrams = AsyncStream { continuation in
            streamContinuation = continuation
        }
        self.receiveContinuation = streamContinuation
    }

    private static func makeConnection(host: NWEndpoint.Host, port: NWEndpoint.Port) -> NWConnection {
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        return NWConnection(host: host, port: port, using: parameters)
    }

    private func claimStart() -> NWConnection? {
        lock.lock()
        defer { lock.unlock() }
        if started { return nil }
        started = true
        return connection
    }

    private func currentConnection() -> NWConnection {
        lock.lock()
        defer { lock.unlock() }
        return connection
    }

    private func resetConnection(_ failed: NWConnection) {
        lock.lock()
        if connection === failed {
            failed.cancel()
            connection = Self.makeConnection(host: host, port: port)
            started = false
        }
        lock.unlock()
    }

    private func startIfNeeded() async throws {
        guard let conn = claimStart() else {
            return
        }
        do {
            try await waitReady(conn)
        } catch {
            resetConnection(conn)
            throw error
        }
    }

    private func waitReady(_ conn: NWConnection) async throws {
        let guardBox = ResumeOnceGuard()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let timeout = DispatchWorkItem {
                guardBox.run { continuation.resume(throwing: UDPTransportError.startTimeout) }
            }
            queue.asyncAfter(deadline: .now() + startTimeout, execute: timeout)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guardBox.run { continuation.resume() }
                case .failed, .cancelled:
                    guardBox.run { continuation.resume(throwing: UDPTransportError.startFailed) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            receiveLoop(conn)
        }
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receiveMessage { [weak self] content, _, _, error in
            guard let self else { return }
            if let content, !content.isEmpty {
                self.receiveContinuation?.yield(content)
            }
            if error != nil {
                self.lock.lock()
                let isCurrent = self.connection === conn
                self.lock.unlock()
                if isCurrent {
                    self.receiveContinuation?.finish()
                }
                return
            }
            self.receiveLoop(conn)
        }
    }

    public func receive() -> AsyncStream<Data> {
        datagrams
    }

    public func send(_ datagram: Data) async throws {
        try await startIfNeeded()
        if Task.isCancelled {
            throw CancellationError()
        }
        let conn = currentConnection()
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let guardBox = ResumeOnceGuard()
                let timeout = DispatchWorkItem {
                    guardBox.run { continuation.resume(throwing: UDPTransportError.sendTimeout) }
                }
                queue.asyncAfter(deadline: .now() + sendTimeout, execute: timeout)
                conn.send(content: datagram, completion: .contentProcessed { error in
                    guardBox.run {
                        if error == nil {
                            continuation.resume()
                        } else {
                            continuation.resume(throwing: UDPTransportError.sendFailed)
                        }
                    }
                })
            }
        } catch {
            resetConnection(conn)
            throw error
        }
    }

    public func cancel() {
        lock.lock()
        let conn = connection
        started = false
        connection = Self.makeConnection(host: host, port: port)
        lock.unlock()
        conn.cancel()
        receiveContinuation?.finish()
    }
}
