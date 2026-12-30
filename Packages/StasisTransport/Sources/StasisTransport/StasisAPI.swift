import Foundation
import StasisProtocol

public protocol HTTPClient: Sendable {
    func request(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Real implementation over a pinned `URLSession` (delegate `PinnedURLSession`).
public final class URLSessionHTTPClient: HTTPClient, @unchecked Sendable {
    private let session: URLSession
    private let pinnedDelegate: PinnedURLSession?

    public init(session: URLSession) {
        self.session = session
        self.pinnedDelegate = session.delegate as? PinnedURLSession
    }

    public convenience init(pinnedFingerprintHex: String) {
        let delegate = PinnedURLSession(pinnedFingerprintHex: pinnedFingerprintHex)
        self.init(session: delegate.makeURLSession())
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func request(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await send(request, progress: nil)
    }

    func request(
        _ request: URLRequest,
        progress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (Data, HTTPURLResponse) {
        try await send(request, progress: progress)
    }

    private func send(
        _ request: URLRequest,
        progress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            if let pinnedDelegate {
                return try await pinnedDelegate.perform(request, in: session, progress: progress)
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }
            return (data, http)
        } catch {
            throw APIError.transport(error, pinMismatchOccurred: pinnedDelegate?.pinMismatchOccurred ?? false)
        }
    }
}

public final class StasisAPI: Sendable {
    public let profile: ServerProfile
    private let token: String
    private let client: any HTTPClient

    public init(profile: ServerProfile, token: String, client: any HTTPClient) {
        self.profile = profile
        self.token = token
        self.client = client
    }

    public convenience init(
        profile: ServerProfile,
        token: String,
        pinnedSessionFactory: @escaping @Sendable (String) -> URLSession = { PinnedURLSession.makeSession(pinnedFingerprintHex: $0) }
    ) {
        let client = URLSessionHTTPClient(session: pinnedSessionFactory(profile.tlsFingerprint))
        self.init(profile: profile, token: token, client: client)
    }

    // MARK: - Endpoints

    public func status() async throws -> ServerStatus {
        let request = try makeRequest(method: "GET", path: "/v1/status")
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(ServerStatus.self, from: data)
    }

    public func createPairingCode() async throws -> PairingCode {
        let request = try makeRequest(method: "POST", path: "/v1/pairing-codes")
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(PairingCode.self, from: data)
    }

    public func fetchServerLogs(
        limit: Int = 200,
        afterSeq: UInt64 = 0,
        level: String? = nil
    ) async throws -> ServerLogsResponse {
        var items = [
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 1000))),
            URLQueryItem(name: "after_seq", value: String(afterSeq))
        ]
        if let level, !level.isEmpty {
            items.append(URLQueryItem(name: "level", value: level))
        }
        guard var components = URLComponents(url: try endpoint("/v1/debug/logs"), resolvingAgainstBaseURL: false) else {
            throw APIError.invalidResponse
        }
        components.queryItems = items
        guard let url = components.url else {
            throw APIError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(ServerLogsResponse.self, from: data)
    }

    public func instances() async throws -> [Instance] {
        let request = try makeRequest(method: "GET", path: "/v1/instances")
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(InstanceList.self, from: data).instances
    }

    public func instance(id: UUID) async throws -> Instance {
        let request = try makeRequest(method: "GET", path: "/v1/instances/\(Self.pathComponent(id.uuidString.lowercased()))")
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(Instance.self, from: data)
    }

    public func restartInstance(instanceID: UUID) async throws -> Instance {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/restart"
        let request = try makeRequest(method: "POST", path: path)
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(Instance.self, from: data)
    }

    public func trimInstanceMemory(instanceID: UUID) async throws -> MemoryTrimResult {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/trim-memory"
        let request = try makeRequest(method: "POST", path: path)
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(MemoryTrimResult.self, from: data)
    }

    public func forceStopApps(instanceID: UUID, package: String? = nil) async throws -> ForceStopResult {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/force-stop"
        var body: Data?
        if let package, !package.isEmpty {
            body = try JSONSerialization.data(withJSONObject: ["package": package])
        }
        let request = try makeRequest(method: "POST", path: path, body: body)
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(ForceStopResult.self, from: data)
    }

    public func clearAppData(instanceID: UUID, package: String) async throws {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/apps/\(Self.pathComponent(package))/clear-data"
        let request = try makeRequest(method: "POST", path: path)
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
    }

    public func openAppSettings(instanceID: UUID, package: String) async throws {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/apps/\(Self.pathComponent(package))/settings"
        let request = try makeRequest(method: "POST", path: path)
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
    }

    public func apps(instanceID: UUID) async throws -> [App] {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/apps"
        let request = try makeRequest(method: "GET", path: path)
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(AppList.self, from: data).apps
    }

    public func app(instanceID: UUID, package: String) async throws -> App {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/apps/\(Self.pathComponent(package))"
        let request = try makeRequest(method: "GET", path: path)
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(App.self, from: data)
    }

    /// PNG icon; 404 returns nil (placeholder), other errors are propagated.
    public func appIcon(instanceID: UUID, package: String) async throws -> Data? {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/apps/\(Self.pathComponent(package))/icon"
        let request = try makeRequest(method: "GET", path: path, accept: "image/png")
        let (data, response) = try await send(request)
        if response.statusCode == 404 {
            return nil
        }
        try checkSuccess(data, response)
        return data
    }

    public func createSession(
        instanceID: UUID,
        package: String,
        capabilities: SessionCapabilities = .free
    ) async throws -> SessionCreated {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/apps/\(Self.pathComponent(package))/sessions"
        let body: Data
        do {
            body = try StasisCoding.makeEncoder().encode(SessionRequest(capabilities: capabilities))
        } catch {
            throw APIError.other(message: "Could not encode session request")
        }
        let request = try makeRequest(method: "POST", path: path, body: body, contentType: "application/json")
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(SessionCreated.self, from: data)
    }

    public func session(id: UUID) async throws -> Session {
        let request = try makeRequest(method: "GET", path: "/v1/sessions/\(Self.pathComponent(id.uuidString.lowercased()))")
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(Session.self, from: data)
    }

    public func deleteSession(id: UUID) async throws {
        let request = try makeRequest(method: "DELETE", path: "/v1/sessions/\(Self.pathComponent(id.uuidString.lowercased()))")
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
    }

    public func uploadInstall(
        instanceID: UUID,
        files: [URL],
        obb: [URL] = [],
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> AppInstall {
        let built = try MultipartFormData.build(files: files, obb: obb)
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/apps"
        var request = try makeRequest(method: "POST", path: path)
        request.setValue(built.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(String(built.contentLength), forHTTPHeaderField: "Content-Length")
        request.httpBodyStream = built.stream
        let (data, response) = try await send(request, progress: progress)
        try checkSuccess(data, response)
        return try decode(AppInstall.self, from: data)
    }

    public func install(instanceID: UUID, installID: UUID) async throws -> AppInstall {
        let path = "/v1/instances/\(Self.pathComponent(instanceID.uuidString.lowercased()))/app-installs/\(Self.pathComponent(installID.uuidString.lowercased()))"
        let request = try makeRequest(method: "GET", path: path)
        let (data, response) = try await send(request)
        try checkSuccess(data, response)
        return try decode(AppInstall.self, from: data)
    }

    // MARK: - Helpers

    private var baseString: String {
        var base = profile.baseURL.absoluteString
        while base.hasSuffix("/") {
            base.removeLast()
        }
        return base
    }

    private func endpoint(_ path: String) throws -> URL {
        guard let url = URL(string: baseString + path) else {
            throw APIError.other(message: "Invalid request URL")
        }
        return url
    }

    private static func pathComponent(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func makeRequest(
        method: String,
        path: String,
        accept: String = "application/json",
        body: Data? = nil,
        contentType: String? = nil
    ) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send(
        _ request: URLRequest,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            if let urlClient = client as? URLSessionHTTPClient, progress != nil {
                return try await urlClient.request(request, progress: progress)
            }
            return try await client.request(request)
        } catch {
            throw APIError.transport(error)
        }
    }

    private func checkSuccess(_ data: Data, _ response: HTTPURLResponse) throws {
        guard (200...299).contains(response.statusCode) else {
            throw APIError.fromResponse(status: response.statusCode, data: data)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try StasisCoding.makeDecoder().decode(type, from: data)
        } catch is ProtocolError {
            throw APIError.invalidSessionSecret
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.invalidResponse
        }
    }
}

private struct InstanceList: Decodable {
    let instances: [Instance]
}

private struct AppList: Decodable {
    let apps: [App]
}
