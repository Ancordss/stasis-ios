import Foundation
import Security

/// `URLSession` delegate that pins the leaf certificate SHA-256 fingerprint,
/// rejects redirects, and collects responses for tasks managed by `perform`.
public final class PinnedURLSession: NSObject, URLSessionDelegate, URLSessionTaskDelegate, URLSessionDataDelegate, @unchecked Sendable {
    public typealias LeafFingerprintProvider = @Sendable (SecTrust?) -> String?

    /// For profiles behind a proxy with a public CA certificate, the pin
    /// stores this prefix + observed fingerprint and validation delegates to the
    /// system trust store (including renewals). A direct self-hosted profile
    /// still uses only the leaf pin.
    public static let systemCATrustPrefix = "system-ca:"

    public static func systemCATrustPin(observedFingerprintHex: String) -> String {
        systemCATrustPrefix + observedFingerprintHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var usesSystemCATrust: Bool {
        pinnedFingerprintHex.hasPrefix(Self.systemCATrustPrefix)
    }

    public let pinnedFingerprintHex: String
    private let leafFingerprintProvider: LeafFingerprintProvider

    private let lock = NSLock()
    private var _pinMismatchOccurred = false
    private var pending: [Int: Pending] = [:]

    private struct Pending {
        let continuation: CheckedContinuation<(Data, URLResponse), Error>
        let progress: (@Sendable (Int64, Int64) -> Void)?
        let bodyStreamProvider: (@Sendable () -> InputStream?)?
        var response: URLResponse?
        var data: Data
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var cancelled = false

        func set(_ task: URLSessionTask) {
            lock.lock()
            self.task = task
            let shouldCancel = cancelled
            lock.unlock()
            if shouldCancel {
                task.cancel()
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let task = task
            lock.unlock()
            task?.cancel()
        }
    }

    public init(
        pinnedFingerprintHex: String,
        leafFingerprintProvider: @escaping LeafFingerprintProvider = { PinnedURLSession.systemLeafFingerprint($0) }
    ) {
        self.pinnedFingerprintHex = pinnedFingerprintHex
        self.leafFingerprintProvider = leafFingerprintProvider
        super.init()
    }

    public static func systemLeafFingerprint(_ trust: SecTrust?) -> String? {
        guard let trust else { return nil }
        return TLSFingerprint.leafHex(from: trust)
    }

    /// Indicates whether any rejected authentication was due to a pin mismatch.
    public var pinMismatchOccurred: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _pinMismatchOccurred
    }

    /// Verifies the leaf certificate against the pin in constant time.
    public func verifyServerTrust(_ trust: SecTrust?) -> Bool {
        guard !pinnedFingerprintHex.isEmpty,
              let observed = leafFingerprintProvider(trust),
              !observed.isEmpty else {
            return false
        }
        return TLSFingerprint.constantTimeEquals(observed.lowercased(), pinnedFingerprintHex.lowercased())
    }

    public func makeURLSession(configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public static func makeSession(pinnedFingerprintHex: String) -> URLSession {
        PinnedURLSession(pinnedFingerprintHex: pinnedFingerprintHex).makeURLSession()
    }

    // MARK: - Seguridad

    private func handleChallenge(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        if usesSystemCATrust {
            // Let URLSession perform standard chain + hostname validation.
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if verifyServerTrust(trust) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            lock.lock()
            _pinMismatchOccurred = true
            lock.unlock()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    // MARK: - Tareas administradas

    public func perform(
        _ request: URLRequest,
        in session: URLSession,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let raw: (Data, URLResponse)
        do {
            raw = try await performRaw(request, in: session, progress: progress)
        } catch {
            throw APIError.transport(error, pinMismatchOccurred: pinMismatchOccurred)
        }
        guard let http = raw.1 as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        return (raw.0, http)
    }

    private func performRaw(
        _ request: URLRequest,
        in session: URLSession,
        progress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (Data, URLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let bodyStream = request.httpBodyStream
                let task: URLSessionTask
                if bodyStream != nil {
                    task = session.uploadTask(withStreamedRequest: request)
                } else {
                    task = session.dataTask(with: request)
                }
                let provider: (@Sendable () -> InputStream?)?
                if let multipart = bodyStream as? MultipartInputStream {
                    provider = { multipart.makeFreshInputStream() }
                } else {
                    provider = nil
                }
                lock.lock()
                pending[task.taskIdentifier] = Pending(
                    continuation: continuation,
                    progress: progress,
                    bodyStreamProvider: provider,
                    response: nil,
                    data: Data()
                )
                lock.unlock()
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        needNewBodyStream completionHandler: @escaping (InputStream?) -> Void
    ) {
        lock.lock()
        let provider = pending[task.taskIdentifier]?.bodyStreamProvider
        lock.unlock()
        completionHandler(provider?())
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if var entry = pending[dataTask.taskIdentifier] {
            entry.data.append(data)
            pending[dataTask.taskIdentifier] = entry
        }
        lock.unlock()
    }

    public func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        if var entry = pending[dataTask.taskIdentifier] {
            entry.response = response
            pending[dataTask.taskIdentifier] = entry
        }
        lock.unlock()
        completionHandler(.allow)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        lock.lock()
        let progress = pending[task.taskIdentifier]?.progress
        lock.unlock()
        progress?(totalBytesSent, totalBytesExpectedToSend)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let entry = pending.removeValue(forKey: task.taskIdentifier)
        let mismatch = _pinMismatchOccurred
        lock.unlock()
        guard let entry else { return }
        if let error {
            if mismatch {
                entry.continuation.resume(throwing: APIError.tlsPinMismatch)
            } else {
                entry.continuation.resume(throwing: error)
            }
        } else if let response = entry.response ?? task.response {
            entry.continuation.resume(returning: (entry.data, response))
        } else {
            entry.continuation.resume(throwing: APIError.invalidResponse)
        }
    }
}

/// Ephemeral TOFU session for `probe`: accepts any server trust and captures the leaf fingerprint.
public final class TOFUSession: @unchecked Sendable {
    public let session: URLSession
    private let delegate: TOFUSessionDelegate

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let delegate = TOFUSessionDelegate()
        self.delegate = delegate
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public var observedFingerprintHex: String? {
        delegate.observedFingerprintHex
    }

    /// True when the presented chain is trusted by the system for this host
    /// (for example a public CA certificate on a Cloudflare/Traefik deployment).
    public var isSystemTrusted: Bool {
        delegate.isSystemTrusted
    }

    public func invalidate() {
        session.invalidateAndCancel()
    }
}

private final class TOFUSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _observedFingerprintHex: String?
    private var _isSystemTrusted = false

    var observedFingerprintHex: String? {
        lock.lock()
        defer { lock.unlock() }
        return _observedFingerprintHex
    }

    var isSystemTrusted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isSystemTrusted
    }

    private func handleChallenge(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let systemTrusted = Self.evaluateSystemTrust(
            trust: trust,
            host: challenge.protectionSpace.host
        )
        if let hex = TLSFingerprint.leafHex(from: trust) {
            lock.lock()
            _observedFingerprintHex = hex
            _isSystemTrusted = systemTrusted
            lock.unlock()
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    private static func evaluateSystemTrust(trust: SecTrust, host: String) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              !chain.isEmpty else {
            return false
        }
        var evaluationTrust: SecTrust?
        let policy = SecPolicyCreateSSL(true, host as CFString)
        guard SecTrustCreateWithCertificates(
            chain as CFArray,
            policy,
            &evaluationTrust
        ) == errSecSuccess,
              let evaluationTrust else {
            return false
        }
        return SecTrustEvaluateWithError(evaluationTrust, nil)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
