import Foundation
import StasisProtocol
import Testing
@testable import StasisTransport

private let apiInstanceID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
private let apiSessionID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
private let apiInstallID = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!
private let apiFingerprint = "4f2b6a0c9d1e8f7a6b5c4d3e2f1a0b9c8d7e6f5a4b3c2d1e0f9a8b7c6d5e4f3a"
private let apiToken = "top-secret-token"

private func makeAPIProfile() -> ServerProfile {
    ServerProfile(
        id: UUID(uuidString: "33333333-2222-1111-0000-AAAAAAAAAAAA")!,
        name: "Test Server",
        baseURL: URL(string: "https://server.example:8443")!,
        tlsFingerprint: apiFingerprint
    )
}

private func expectedServerStatus() -> ServerStatus {
    ServerStatus(
        version: "0.1.0",
        tls_fingerprint: apiFingerprint,
        udp_port: 40000,
        default_instance_id: apiInstanceID,
        limits: Limits(
            max_concurrent_sessions: 1,
            session_grace_seconds: 60,
            inactivity_timeout_seconds: 5,
            idle_pause_after_seconds: 300,
            idle_stop_after_seconds: 3600,
            max_upload_bytes: 4_294_967_296
        )
    )
}

private let statusResponseJSON = """
{
  "version": "0.1.0",
  "tls_fingerprint": "\(apiFingerprint)",
  "udp_port": 40000,
  "default_instance_id": "11111111-2222-3333-4444-555555555555",
  "limits": {
    "max_concurrent_sessions": 1,
    "session_grace_seconds": 60,
    "inactivity_timeout_seconds": 5,
    "idle_pause_after_seconds": 300,
    "idle_stop_after_seconds": 3600,
    "max_upload_bytes": 4294967296
  }
}
"""

private let instancesResponseJSON = """
{
  "instances": [
    {
      "id": "11111111-2222-3333-4444-555555555555",
      "name": "Default",
      "state": "running",
      "is_default": true,
      "created_at": "2026-12-29T10:00:00.123456789Z"
    },
    {
      "id": "22222222-2222-3333-4444-555555555555",
      "name": "Second",
      "state": "stopped",
      "is_default": false,
      "created_at": "2026-12-29T10:00:00Z"
    }
  ]
}
"""

private let instanceResponseJSON = """
{
  "id": "11111111-2222-3333-4444-555555555555",
  "name": "Default",
  "state": "running",
  "is_default": true,
  "created_at": "2026-12-29T10:00:00Z"
}
"""

private let appsResponseJSON = """
{
  "apps": [
    {
      "instance_id": "11111111-2222-3333-4444-555555555555",
      "package": "org.fdroid.fdroid",
      "label": "F-Droid",
      "version_code": 1020304,
      "version_name": "1.20.3",
      "icon_url": "/v1/instances/11111111-2222-3333-4444-555555555555/apps/org.fdroid.fdroid/icon",
      "size_bytes": 12345678,
      "installed_at": "2026-12-29T10:00:00Z"
    }
  ]
}
"""

private let appResponseJSON = """
{
  "instance_id": "11111111-2222-3333-4444-555555555555",
  "package": "org.fdroid.fdroid",
  "label": "F-Droid",
  "version_code": 1020304,
  "version_name": "1.20.3",
  "icon_url": "/v1/instances/11111111-2222-3333-4444-555555555555/apps/org.fdroid.fdroid/icon",
  "installed_at": "2026-12-29T10:00:00Z"
}
"""

private let sessionResponseJSON = """
{
  "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
  "instance_id": "11111111-2222-3333-4444-555555555555",
  "package": "org.fdroid.fdroid",
  "state": "suspended",
  "signal_url": "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal",
  "udp_port": 40000,
  "params": {
    "width": 720,
    "height": 1600,
    "dpi": 320,
    "fps": 30,
    "video_codec": "h264",
    "video_bitrate_kbps": 3000,
    "audio_codec": "aac"
  },
  "reason": "udp_inactivity",
  "created_at": "2026-12-29T10:00:00Z"
}
"""

private let validatingInstallJSON = """
{
  "id": "99999999-8888-7777-6666-555555555555",
  "instance_id": "11111111-2222-3333-4444-555555555555",
  "state": "validating",
  "created_at": "2026-12-29T10:00:00Z",
  "updated_at": "2026-12-29T10:00:00Z"
}
"""

private let failedInstallJSON = """
{
  "id": "99999999-8888-7777-6666-555555555555",
  "instance_id": "11111111-2222-3333-4444-555555555555",
  "state": "failed",
  "package": "org.fdroid.fdroid",
  "label": "F-Droid",
  "error": {"code": "invalid_upload", "message": "invalid APK"},
  "created_at": "2026-12-29T10:00:00Z",
  "updated_at": "2026-12-29T10:00:01Z"
}
"""

private func sessionCreatedJSON(secret: String?) -> String {
    let secretField = secret.map { ",\n  \"session_secret\": \"\($0)\"" } ?? ""
    return """
    {
      "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
      "instance_id": "11111111-2222-3333-4444-555555555555",
      "package": "org.fdroid.fdroid",
      "state": "preparing",
      "signal_url": "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal",
      "udp_port": 40000,
      "params": {
        "width": 720,
        "height": 1600,
        "dpi": 320,
        "fps": 30,
        "video_codec": "h264",
        "video_bitrate_kbps": 3000,
        "audio_codec": "aac"
      },
      "created_at": "2026-12-29T10:00:00Z"\(secretField)
    }
    """
}

private func apiHTTPResponse(_ url: URL, status: Int) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
}

private final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

    private let lock = NSLock()
    private var handler: Handler
    private var requestsStorage: [URLRequest] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func request(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let currentHandler: Handler = locked {
            requestsStorage.append(request)
            return handler
        }
        return try currentHandler(request)
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requestsStorage
    }
}

private func captureStasisAPIError(_ operation: () async throws -> Void) async -> APIError? {
    do {
        try await operation()
        return nil
    } catch let error as APIError {
        return error
    } catch {
        Issue.record("Expected APIError, got \(error)")
        return nil
    }
}

private final class BodyCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ data: Data) {
        lock.lock()
        self.data = data
        lock.unlock()
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

private func readBodyStream(_ stream: InputStream) -> Data {
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 29)
    while true {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count > 0 {
            data.append(contentsOf: buffer[0..<count])
        } else {
            break
        }
    }
    return data
}

@Suite("StasisAPI")
struct StasisAPITests {
    @Test func statusSuccessSetsBearerAndDecodes() async throws {
        let mock = MockHTTPClient { request in
            (Data(statusResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)

        let status = try await api.status()
        #expect(status == expectedServerStatus())

        let request = try #require(mock.requests.first)
        #expect(request.httpMethod == "GET")
        let urlString = try #require(request.url?.absoluteString)
        #expect(urlString == "https://server.example:8443/v1/status")
        #expect(!urlString.contains(apiToken))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(mock.requests.count == 1)
    }

    @Test func instancesAndInstanceDecodePathsAndDates() async throws {
        let mock = MockHTTPClient { request in
            let path = request.url?.path ?? ""
            if path == "/v1/instances" {
                return (Data(instancesResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
            }
            return (Data(instanceResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)

        let instances = try await api.instances()
        #expect(instances.count == 2)
        #expect(instances[0].id == apiInstanceID)
        #expect(instances[0].name == "Default")
        #expect(instances[0].state == .running)
        #expect(instances[0].is_default)
        #expect(abs(instances[0].created_at.timeIntervalSince1970 - 1_798_538_400.123456789) < 0.00001)
        #expect(instances[1].state == .stopped)

        let single = try await api.instance(id: apiInstanceID)
        #expect(single.id == apiInstanceID)
        #expect(single.name == "Default")
        #expect(single.state == .running)
        #expect(single.created_at.timeIntervalSince1970 == 1_798_538_400)

        #expect(mock.requests.count == 2)
        let first = mock.requests[0]
        #expect(first.url?.path == "/v1/instances")
        #expect(first.httpMethod == "GET")
        #expect(first.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
        let second = mock.requests[1]
        #expect(second.url?.path == "/v1/instances/\(apiInstanceID.uuidString)")
        #expect(second.httpMethod == "GET")
        #expect(second.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
    }

    @Test func appsAndAppDecodeAndPercentEncodePackage() async throws {
        let mock = MockHTTPClient { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/apps") {
                return (Data(appsResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
            }
            return (Data(appResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)

        let apps = try await api.apps(instanceID: apiInstanceID)
        #expect(apps.count == 1)
        #expect(apps[0].package == "org.fdroid.fdroid")
        #expect(apps[0].label == "F-Droid")
        #expect(apps[0].version_code == 1_020_304)
        #expect(apps[0].version_name == "1.20.3")
        #expect(apps[0].icon_url.contains("/icon"))

        let package = "com.example app+test"
        let app = try await api.app(instanceID: apiInstanceID, package: package)
        #expect(app.package == "org.fdroid.fdroid")

        #expect(mock.requests.count == 2)
        #expect(mock.requests[0].url?.path == "/v1/instances/\(apiInstanceID.uuidString)/apps")
        #expect(mock.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
        let encodedURL = try #require(mock.requests[1].url?.absoluteString)
        #expect(
            encodedURL
                == "https://server.example:8443/v1/instances/\(apiInstanceID.uuidString)/apps/com.example%20app%2Btest"
        )
        #expect(mock.requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
    }

    @Test func appIconReturnsDataOn200() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        let mock = MockHTTPClient { request in
            (png, apiHTTPResponse(request.url!, status: 200))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)
        let data = try await api.appIcon(instanceID: apiInstanceID, package: "org.fdroid.fdroid")
        #expect(data == png)
        let request = try #require(mock.requests.first)
        #expect(
            request.url?.path
                == "/v1/instances/\(apiInstanceID.uuidString)/apps/org.fdroid.fdroid/icon"
        )
        #expect(request.value(forHTTPHeaderField: "Accept") == "image/png")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
    }

    @Test func appIconReturnsNilOn404() async throws {
        let mock = MockHTTPClient { request in
            (
                Data(#"{"code":"not_found","message":"not found"}"#.utf8),
                apiHTTPResponse(request.url!, status: 404)
            )
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)
        let data = try await api.appIcon(instanceID: apiInstanceID, package: "org.fdroid.fdroid")
        #expect(data == nil)
        #expect(mock.requests.count == 1)
    }

    @Test func appIconThrowsOnNon404Errors() async {
        let mock = MockHTTPClient { request in
            (
                Data(#"{"code":"internal","message":"boom"}"#.utf8),
                apiHTTPResponse(request.url!, status: 500)
            )
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)
        let error = await captureStasisAPIError {
            _ = try await api.appIcon(instanceID: apiInstanceID, package: "org.fdroid.fdroid")
        }
        #expect(error == .server(status: 500, code: "internal", message: "boom", details: nil))
    }

    @Test func restErrorParsesDetailsAndPreservesMessage() async {
        let conflictMock = MockHTTPClient { request in
            (
                Data(
                    """
                    {
                      "code": "session_already_exists",
                      "message": "session already exists",
                      "details": {"session_id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"}
                    }
                    """.utf8
                ),
                apiHTTPResponse(request.url!, status: 409)
            )
        }
        let conflictAPI = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: conflictMock)
        let conflictError = await captureStasisAPIError {
            _ = try await conflictAPI.instances()
        }
        #expect(
            conflictError
                == .server(
                    status: 409,
                    code: "session_already_exists",
                    message: "session already exists",
                    details: .object(["session_id": .string("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")])
                )
        )

        let invalidUploadMock = MockHTTPClient { request in
            (
                Data(#"{"code":"invalid_upload","message":"duplicate upload filename"}"#.utf8),
                apiHTTPResponse(request.url!, status: 422)
            )
        }
        let invalidUploadAPI = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: invalidUploadMock)
        let uploadError = await captureStasisAPIError {
            _ = try await invalidUploadAPI.apps(instanceID: apiInstanceID)
        }
        #expect(
            uploadError
                == .server(
                    status: 422,
                    code: "invalid_upload",
                    message: "duplicate upload filename",
                    details: nil
                )
        )
    }

    @Test func restErrorsParseBodyAndGenericFallbacks() async {
        let cases: [(status: Int, code: String)] = [
            (401, "unauthorized"),
            (404, "not_found"),
            (409, "conflict"),
            (413, "payload_too_large"),
            (422, "unprocessable"),
        ]
        for testCase in cases {
            let bodyMock = MockHTTPClient { request in
                (
                    Data(#"{"code":"server_code","message":"server message"}"#.utf8),
                    apiHTTPResponse(request.url!, status: testCase.status)
                )
            }
            let bodyAPI = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: bodyMock)
            let parsedError = await captureStasisAPIError {
                _ = try await bodyAPI.status()
            }
            #expect(
                parsedError
                    == .server(
                        status: testCase.status,
                        code: "server_code",
                        message: "server message",
                        details: nil
                    )
            )

            let genericMock = MockHTTPClient { request in
                (Data("not-json".utf8), apiHTTPResponse(request.url!, status: testCase.status))
            }
            let genericAPI = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: genericMock)
            let genericError = await captureStasisAPIError {
                _ = try await genericAPI.status()
            }
            guard let genericError, case .server(let status, let code, let message, let details) = genericError else {
                Issue.record("Expected generic server error for \(testCase.status)")
                continue
            }
            #expect(status == testCase.status)
            #expect(code == testCase.code)
            #expect(!message.isEmpty)
            #expect(details == nil)
        }
    }

    @Test func createSessionEncodesCapabilitiesAndDecodesSecret() async throws {
        let secret = Data((0..<32).map { UInt8($0 * 3 & 0xff) })
        let secretString = Base64URL.encode(secret)
        let mock = MockHTTPClient { request in
            (Data(sessionCreatedJSON(secret: secretString).utf8), apiHTTPResponse(request.url!, status: 201))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)

        let created = try await api.createSession(
            instanceID: apiInstanceID,
            package: "org.fdroid.fdroid"
        )
        #expect(created.id == apiSessionID)
        #expect(created.instance_id == apiInstanceID)
        #expect(created.package == "org.fdroid.fdroid")
        #expect(created.state == .preparing)
        #expect(created.secret == secret)
        #expect(created.signal_url == "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal")
        #expect(created.udp_port == 40000)
        #expect(created.params?.width == 720)

        let request = try #require(mock.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(
            request.url?.path
                == "/v1/instances/\(apiInstanceID.uuidString)/apps/org.fdroid.fdroid/sessions"
        )
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(request.httpBody)
        let sessionRequest = try StasisCoding.makeDecoder().decode(SessionRequest.self, from: body)
        #expect(sessionRequest == SessionRequest(capabilities: .free))
    }

    @Test func createSessionCustomCapabilitiesEncodeOrientation() async throws {
        let secretString = Base64URL.encode(Data(repeating: 0x11, count: 32))
        let mock = MockHTTPClient { request in
            (Data(sessionCreatedJSON(secret: secretString).utf8), apiHTTPResponse(request.url!, status: 201))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)
        let capabilities = SessionCapabilities(
            max_width: 1080,
            max_height: 2400,
            max_fps: 60,
            video_codecs: ["h264", "hevc"],
            audio_codecs: ["aac"],
            max_bitrate_kbps: 8000,
            orientation: "portrait"
        )
        _ = try await api.createSession(
            instanceID: apiInstanceID,
            package: "com.example.app",
            capabilities: capabilities
        )
        let request = try #require(mock.requests.first)
        let body = try #require(request.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let caps = try #require(object["capabilities"] as? [String: Any])
        #expect(caps["max_width"] as? Int == 1080)
        #expect(caps["max_height"] as? Int == 2400)
        #expect(caps["max_fps"] as? Int == 60)
        #expect(caps["video_codecs"] as? [String] == ["h264", "hevc"])
        #expect(caps["audio_codecs"] as? [String] == ["aac"])
        #expect(caps["max_bitrate_kbps"] as? Int == 8000)
        #expect(caps["orientation"] as? String == "portrait")
    }

    @Test func createSessionRejectsInvalidSecretPayloads() async {
        let validSecret = Data(repeating: 0x42, count: 32)
        let validString = Base64URL.encode(validSecret)
        let invalidSecrets: [String?] = [
            validString + "=",
            Base64URL.encode(Data(repeating: 0x42, count: 31)),
            Base64URL.encode(Data(repeating: 0x42, count: 33)),
            validSecret.base64EncodedString(),
            nil,
        ]
        for secret in invalidSecrets {
            let details = secret.map { "secret=\($0)" } ?? "missing secret"
            let mock = MockHTTPClient { request in
                (Data(sessionCreatedJSON(secret: secret).utf8), apiHTTPResponse(request.url!, status: 201))
            }
            let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)
            let error = await captureStasisAPIError {
                _ = try await api.createSession(instanceID: apiInstanceID, package: "org.fdroid.fdroid")
            }
            #expect(error == .invalidSessionSecret, "Case: \(details)")
        }
    }

    @Test func sessionDecodeAndDelete204() async throws {
        let mock = MockHTTPClient { request in
            if request.httpMethod == "DELETE" {
                return (Data(), apiHTTPResponse(request.url!, status: 204))
            }
            return (Data(sessionResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)

        let session = try await api.session(id: apiSessionID)
        #expect(session.id == apiSessionID)
        #expect(session.instance_id == apiInstanceID)
        #expect(session.state == .suspended)
        #expect(session.reason == "udp_inactivity")
        #expect(session.params?.video_bitrate_kbps == 3000)

        try await api.deleteSession(id: apiSessionID)

        #expect(mock.requests.count == 2)
        let getRequest = mock.requests[0]
        #expect(getRequest.httpMethod == "GET")
        #expect(getRequest.url?.path == "/v1/sessions/\(apiSessionID.uuidString.lowercased())")
        #expect(getRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")

        let deleteRequest = mock.requests[1]
        #expect(deleteRequest.httpMethod == "DELETE")
        #expect(deleteRequest.url?.path == "/v1/sessions/\(apiSessionID.uuidString.lowercased())")
        #expect(deleteRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
    }

    @Test func deleteSession404ThrowsParsedError() async {
        let mock = MockHTTPClient { request in
            (
                Data(#"{"code":"not_found","message":"not found"}"#.utf8),
                apiHTTPResponse(request.url!, status: 404)
            )
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)
        let error = await captureStasisAPIError {
            try await api.deleteSession(id: apiSessionID)
        }
        #expect(error == .server(status: 404, code: "not_found", message: "not found", details: nil))
    }

    @Test func uploadInstallStreamsMultipartAndReturns202Install() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stasis-api-upload-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let apk = dir.appendingPathComponent("base.apk")
        try Data("apk-base".utf8).write(to: apk)
        let obb = dir.appendingPathComponent("main.obb")
        try Data("obb-main".utf8).write(to: obb)

        let capture = BodyCapture()
        let mock = MockHTTPClient { request in
            if let stream = request.httpBodyStream {
                capture.set(readBodyStream(stream))
            }
            return (Data(validatingInstallJSON.utf8), apiHTTPResponse(request.url!, status: 202))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)

        let install = try await api.uploadInstall(
            instanceID: apiInstanceID,
            files: [apk],
            obb: [obb],
            progress: { _, _ in }
        )
        #expect(install.id == apiInstallID)
        #expect(install.state == .validating)

        let request = try #require(mock.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/v1/instances/\(apiInstanceID.uuidString)/apps")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
        let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        let contentLength = try #require(request.value(forHTTPHeaderField: "Content-Length"))
        #expect(Int(contentLength) == capture.value.count)
        let bodyText = String(decoding: capture.value, as: UTF8.self)
        #expect(bodyText.hasPrefix("--\(boundary)\r\n"))
        #expect(bodyText.contains("Content-Disposition: form-data; name=\"files\"; filename=\"base.apk\""))
        #expect(bodyText.contains("Content-Disposition: form-data; name=\"obb\"; filename=\"main.obb\""))
        #expect(bodyText.contains("apk-base"))
        #expect(bodyText.contains("obb-main"))
        #expect(bodyText.hasSuffix("--\(boundary)--\r\n"))
    }

    @Test func uploadInstallValidatesLocallyBeforeRequest() async {
        let mock = MockHTTPClient { request in
            (Data(validatingInstallJSON.utf8), apiHTTPResponse(request.url!, status: 202))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)
        let error = await captureStasisAPIError {
            _ = try await api.uploadInstall(instanceID: apiInstanceID, files: [], obb: [])
        }
        #expect(error == .invalidUpload)
        #expect(mock.requests.isEmpty)
    }

    @Test func uploadInstallSurfacesServer422Message() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stasis-api-upload-422-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let apk = dir.appendingPathComponent("base.apk")
        try Data("apk".utf8).write(to: apk)

        let mock = MockHTTPClient { request in
            (
                Data(#"{"code":"invalid_upload","message":"invalid APK"}"#.utf8),
                apiHTTPResponse(request.url!, status: 422)
            )
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)
        let error = await captureStasisAPIError {
            _ = try await api.uploadInstall(instanceID: apiInstanceID, files: [apk])
        }
        #expect(
            error
                == .server(status: 422, code: "invalid_upload", message: "invalid APK", details: nil)
        )
        #expect(mock.requests.count == 1)
    }

    @Test func installPollDecodesFailedStateWithError() async throws {
        let mock = MockHTTPClient { request in
            (Data(failedInstallJSON.utf8), apiHTTPResponse(request.url!, status: 200))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)

        let install = try await api.install(instanceID: apiInstanceID, installID: apiInstallID)
        #expect(install.id == apiInstallID)
        #expect(install.instance_id == apiInstanceID)
        #expect(install.state == .failed)
        #expect(install.package == "org.fdroid.fdroid")
        #expect(install.label == "F-Droid")
        #expect(install.error == ErrorBody(code: "invalid_upload", message: "invalid APK", details: nil))

        let request = try #require(mock.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(
            request.url?.path
                == "/v1/instances/\(apiInstanceID.uuidString)/app-installs/\(apiInstallID.uuidString)"
        )
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
    }

    @Test func allEndpointsSetBearerAuthorizationAndNeverLeakTokenInURL() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stasis-api-all-endpoints-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let apk = dir.appendingPathComponent("base.apk")
        try Data("apk".utf8).write(to: apk)
        let secretString = Base64URL.encode(Data(repeating: 0x22, count: 32))
        let instancePath = "/v1/instances/\(apiInstanceID.uuidString)"
        let mock = MockHTTPClient { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if method == "DELETE" {
                return (Data(), apiHTTPResponse(request.url!, status: 204))
            }
            if path == "/v1/status" {
                return (Data(statusResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
            }
            if path == "/v1/instances" {
                return (Data(instancesResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
            }
            if path == instancePath {
                return (Data(instanceResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
            }
            if path.hasSuffix("/app-installs/\(apiInstallID.uuidString)") {
                return (Data(failedInstallJSON.utf8), apiHTTPResponse(request.url!, status: 200))
            }
            if path.hasSuffix("/icon") {
                return (Data([0x89, 0x50, 0x4E, 0x47]), apiHTTPResponse(request.url!, status: 200))
            }
            if path.hasSuffix("/sessions") && method == "POST" {
                return (Data(sessionCreatedJSON(secret: secretString).utf8), apiHTTPResponse(request.url!, status: 201))
            }
            if path.hasPrefix("/v1/sessions/") {
                return (Data(sessionResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
            }
            if path.hasSuffix("/apps") && method == "POST" {
                return (Data(validatingInstallJSON.utf8), apiHTTPResponse(request.url!, status: 202))
            }
            if path.hasSuffix("/apps") {
                return (Data(appsResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
            }
            return (Data(appResponseJSON.utf8), apiHTTPResponse(request.url!, status: 200))
        }
        let api = StasisAPI(profile: makeAPIProfile(), token: apiToken, client: mock)

        _ = try await api.status()
        _ = try await api.instances()
        _ = try await api.instance(id: apiInstanceID)
        _ = try await api.apps(instanceID: apiInstanceID)
        _ = try await api.app(instanceID: apiInstanceID, package: "org.fdroid.fdroid")
        _ = try await api.appIcon(instanceID: apiInstanceID, package: "org.fdroid.fdroid")
        _ = try await api.createSession(instanceID: apiInstanceID, package: "org.fdroid.fdroid")
        _ = try await api.session(id: apiSessionID)
        try await api.deleteSession(id: apiSessionID)
        _ = try await api.uploadInstall(instanceID: apiInstanceID, files: [apk])
        _ = try await api.install(instanceID: apiInstanceID, installID: apiInstallID)

        #expect(mock.requests.count == 11)
        for request in mock.requests {
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiToken)")
            let urlString = request.url?.absoluteString ?? ""
            #expect(!urlString.contains(apiToken))
        }
    }
}
