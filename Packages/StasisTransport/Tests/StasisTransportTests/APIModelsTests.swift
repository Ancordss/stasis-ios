import Foundation
import StasisProtocol
import Testing
@testable import StasisTransport

private let fixedInstanceID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
private let fixedSessionID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
private let fixedAppInstallID = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!

private func decodeModel<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try StasisCoding.makeDecoder().decode(type, from: Data(json.utf8))
}

private func sessionCreatedJSON(secret: String) -> String {
    """
    {
      "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
      "instance_id": "11111111-2222-3333-4444-555555555555",
      "package": "org.fdroid.fdroid",
      "state": "preparing",
      "signal_url": "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal",
      "udp_port": 40000,
      "params": {"width": 720, "height": 1600, "dpi": 320, "fps": 30, "video_codec": "h264", "video_bitrate_kbps": 3000, "audio_codec": "aac"},
      "created_at": "2026-12-29T10:00:00Z",
      "session_secret": "\(secret)"
    }
    """
}

@Suite("APIModels")
struct APIModelsTests {
    @Test func serverStatusDecodingIncludesOptionalFingerprint() throws {
        let json = """
        {
          "version": "0.1.0",
          "tls_fingerprint": "4f2b6a0c9d1e8f7a6b5c4d3e2f1a0b9c8d7e6f5a4b3c2d1e0f9a8b7c6d5e4f3a",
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
        let status = try decodeModel(ServerStatus.self, json)
        #expect(status.version == "0.1.0")
        #expect(status.tls_fingerprint == "4f2b6a0c9d1e8f7a6b5c4d3e2f1a0b9c8d7e6f5a4b3c2d1e0f9a8b7c6d5e4f3a")
        #expect(status.udp_port == 40000)
        #expect(status.default_instance_id == fixedInstanceID)
        #expect(
            status.limits == Limits(
                max_concurrent_sessions: 1,
                session_grace_seconds: 60,
                inactivity_timeout_seconds: 5,
                idle_pause_after_seconds: 300,
                idle_stop_after_seconds: 3600,
                max_upload_bytes: 4_294_967_296
            )
        )

        let data = try StasisCoding.makeEncoder().encode(status)
        let roundTrip = try StasisCoding.makeDecoder().decode(ServerStatus.self, from: data)
        #expect(roundTrip == status)
    }

    @Test func serverStatusWithoutFingerprint() throws {
        let json = """
        {
          "version": "0.1.0",
          "udp_port": 40000,
          "default_instance_id": "11111111-2222-3333-4444-555555555555",
          "limits": {
            "max_concurrent_sessions": 1,
            "session_grace_seconds": 60,
            "inactivity_timeout_seconds": 5,
            "idle_pause_after_seconds": 300,
            "idle_stop_after_seconds": 3600,
            "max_upload_bytes": 1024
          }
        }
        """
        let status = try decodeModel(ServerStatus.self, json)
        #expect(status.tls_fingerprint == nil)
    }

    @Test func enumsHaveSpecRawValues() {
        #expect(InstanceState.allCases.map(\.rawValue) == ["stopped", "starting", "running", "paused", "stopping"])
        #expect(AppInstallState.allCases.map(\.rawValue) == ["validating", "installing", "installed", "failed"])
        #expect(SessionState.allCases.map(\.rawValue) == ["preparing", "active", "suspended", "closed"])
    }

    @Test func datesDecodeRFC3339NanoAndEncodeStandard() throws {
        let json = """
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
              "name": "Other",
              "state": "paused",
              "is_default": false,
              "created_at": "2026-12-29T10:00:00Z"
            }
          ]
        }
        """
        let list = try decodeModel(InstanceListProbe.self, json)
        #expect(list.instances.count == 2)
        let fractional = list.instances[0].created_at.timeIntervalSince1970
        #expect(abs(fractional - 1_798_538_400.123456789) < 0.00001)
        #expect(list.instances[1].created_at.timeIntervalSince1970 == 1_798_538_400)
        #expect(list.instances[0].state == .running)
        #expect(list.instances[0].is_default)
        #expect(list.instances[1].state == .paused)

        let date = Date(timeIntervalSince1970: 1_798_538_400)
        let instance = Instance(
            id: fixedInstanceID,
            name: "Default",
            state: .running,
            is_default: true,
            created_at: date
        )
        let encoded = try StasisCoding.makeEncoder().encode(instance)
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["created_at"] as? String == "2026-12-29T10:00:00Z")
        #expect(object["is_default"] as? Bool == true)
        let decoded = try StasisCoding.makeDecoder().decode(Instance.self, from: encoded)
        #expect(decoded == instance)
    }

    @Test func appDecodesIconURLRelativeAndOptionalSize() throws {
        let json = """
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
              "installed_at": "2026-12-29T10:00:00.5Z"
            },
            {
              "instance_id": "11111111-2222-3333-4444-555555555555",
              "package": "com.example.app",
              "label": "Example",
              "version_code": 1,
              "version_name": "1.0",
              "icon_url": "/v1/instances/11111111-2222-3333-4444-555555555555/apps/com.example.app/icon",
              "installed_at": "2026-12-29T10:00:00+02:00"
            }
          ]
        }
        """
        let list = try decodeModel(AppListProbe.self, json)
        #expect(list.apps.count == 2)
        #expect(list.apps[0].icon_url == "/v1/instances/11111111-2222-3333-4444-555555555555/apps/org.fdroid.fdroid/icon")
        #expect(list.apps[0].size_bytes == 12_345_678)
        #expect(list.apps[1].size_bytes == nil)
        #expect(abs(list.apps[0].installed_at.timeIntervalSince1970 - 1_798_538_400.5) < 0.001)
        #expect(list.apps[1].installed_at.timeIntervalSince1970 == 1_798_531_200)
    }

    @Test func invalidDateIsRejectedByDecoder() {
        let json = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "name": "Default",
          "state": "running",
          "is_default": true,
          "created_at": "not-a-date"
        }
        """
        #expect(throws: DecodingError.self) {
            try StasisCoding.makeDecoder().decode(Instance.self, from: Data(json.utf8))
        }
    }

    @Test func appInstallDecodesOptionalFieldsAndError() throws {
        let validatingJSON = """
        {
          "id": "99999999-8888-7777-6666-555555555555",
          "instance_id": "11111111-2222-3333-4444-555555555555",
          "state": "validating",
          "created_at": "2026-12-29T10:00:00.1Z",
          "updated_at": "2026-12-29T10:00:01.2Z"
        }
        """
        let validating = try decodeModel(AppInstall.self, validatingJSON)
        #expect(validating.id == fixedAppInstallID)
        #expect(validating.state == .validating)
        #expect(validating.package == nil)
        #expect(validating.label == nil)
        #expect(validating.error == nil)

        let failedJSON = """
        {
          "id": "99999999-8888-7777-6666-555555555555",
          "instance_id": "11111111-2222-3333-4444-555555555555",
          "state": "failed",
          "package": "org.fdroid.fdroid",
          "label": "F-Droid",
          "error": {"code": "invalid_upload", "message": "invalid APK"},
          "created_at": "2026-12-29T10:00:00.1Z",
          "updated_at": "2026-12-29T10:00:01.2Z"
        }
        """
        let failed = try decodeModel(AppInstall.self, failedJSON)
        #expect(failed.state == .failed)
        #expect(failed.package == "org.fdroid.fdroid")
        #expect(failed.label == "F-Droid")
        #expect(failed.error == ErrorBody(code: "invalid_upload", message: "invalid APK", details: nil))
    }

    @Test func sessionParamsDecodesAndSessionOptionals() throws {
        let json = """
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
        let session = try decodeModel(Session.self, json)
        #expect(session.id == fixedSessionID)
        #expect(session.instance_id == fixedInstanceID)
        #expect(session.state == .suspended)
        #expect(session.signal_url == "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal")
        #expect(session.udp_port == 40000)
        #expect(session.reason == "udp_inactivity")
        #expect(
            session.params == SessionParams(
                width: 720,
                height: 1600,
                dpi: 320,
                fps: 30,
                video_codec: "h264",
                video_bitrate_kbps: 3000,
                audio_codec: "aac"
            )
        )

        let minimalJSON = """
        {
          "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
          "instance_id": "11111111-2222-3333-4444-555555555555",
          "package": "org.fdroid.fdroid",
          "state": "preparing",
          "signal_url": "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal",
          "udp_port": 40000,
          "created_at": "2026-12-29T10:00:00Z"
        }
        """
        let minimal = try decodeModel(Session.self, minimalJSON)
        #expect(minimal.params == nil)
        #expect(minimal.reason == nil)
    }

    @Test func sessionCapabilitiesFreeAndRequestEncoding() throws {
        let free = SessionCapabilities.free
        #expect(free.max_width == 720)
        #expect(free.max_height == 1600)
        #expect(free.max_fps == 30)
        #expect(free.video_codecs == ["h264"])
        #expect(free.audio_codecs == ["aac"])
        #expect(free.max_bitrate_kbps == 6000)
        #expect(free.orientation == nil)

        let data = try StasisCoding.makeEncoder().encode(SessionRequest())
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let capabilities = try #require(object["capabilities"] as? [String: Any])
        #expect(capabilities["max_width"] as? Int == 720)
        #expect(capabilities["max_height"] as? Int == 1600)
        #expect(capabilities["max_fps"] as? Int == 30)
        #expect(capabilities["video_codecs"] as? [String] == ["h264"])
        #expect(capabilities["audio_codecs"] as? [String] == ["aac"])
        #expect(capabilities["max_bitrate_kbps"] as? Int == 6000)
        #expect(capabilities["orientation"] == nil)
    }

    @Test func jsonValueDecodesNestedAndRoundTripsInErrorBody() throws {
        let json = """
        {
          "code": "session_already_exists",
          "message": "session already exists",
          "details": {
            "session_id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
            "nested": {"n": 1, "ok": true},
            "list": ["x", null]
          }
        }
        """
        let body = try decodeModel(ErrorBody.self, json)
        #expect(body.code == "session_already_exists")
        #expect(body.message == "session already exists")
        #expect(body.details?["session_id"]?.stringValue == "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        #expect(body.details?["nested"]?["n"] == .number(1))
        #expect(body.details?["nested"]?["ok"] == .bool(true))
        #expect(body.details?["list"] == .array([.string("x"), .null]))

        let encoded = try StasisCoding.makeEncoder().encode(body)
        let decoded = try StasisCoding.makeDecoder().decode(ErrorBody.self, from: encoded)
        #expect(decoded == body)

        let noDetails = try decodeModel(ErrorBody.self, #"{"code":"not_found","message":"not found"}"#)
        #expect(noDetails.details == nil)
    }

    @Test func base64URLDecodingRules() throws {
        let bytes = Data((0..<32).map { UInt8($0) })
        let encoded = Base64URL.encode(bytes)
        #expect(encoded.count == 43)
        #expect(!encoded.contains("="))
        #expect(!encoded.contains("+"))
        #expect(!encoded.contains("/"))
        #expect(Base64URL.decode(encoded) == bytes)

        let highBytes = Data([0xfb, 0xff])
        let urlEncoded = Base64URL.encode(highBytes)
        #expect(urlEncoded == "-_8")
        #expect(Base64URL.decode(urlEncoded) == highBytes)

        #expect(Base64URL.decode(encoded + "=") == nil)
        #expect(Base64URL.decode("+/8=") == nil)
        #expect(Base64URL.decode("A") == nil)
        #expect(Base64URL.decode("AB") == nil)
        #expect(Base64URL.decode("") == Data())
    }

    @Test func sessionCreatedDecodesValid32ByteSecret() throws {
        let secret = Data((0..<32).map { UInt8($0 * 7) })
        let encoded = Base64URL.encode(secret)
        let created = try decodeModel(SessionCreated.self, sessionCreatedJSON(secret: encoded))
        #expect(created.secret == secret)
        #expect(created.secret.count == 32)
        #expect(created.id == fixedSessionID)
        #expect(created.instance_id == fixedInstanceID)
        #expect(created.package == "org.fdroid.fdroid")
        #expect(created.state == .preparing)
        #expect(created.signal_url == "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal")
        #expect(created.udp_port == 40000)
        #expect(created.params?.width == 720)

        let reEncoded = try StasisCoding.makeEncoder().encode(created)
        let object = try #require(try JSONSerialization.jsonObject(with: reEncoded) as? [String: Any])
        let encodedSecret = try #require(object["session_secret"] as? String)
        #expect(encodedSecret == encoded)
        #expect(!encodedSecret.contains("="))
        let roundTrip = try StasisCoding.makeDecoder().decode(SessionCreated.self, from: reEncoded)
        #expect(roundTrip == created)
    }

    @Test func sessionCreatedRejectsPaddedSecret() {
        let secret = Data(repeating: 0x5a, count: 32)
        let padded = Base64URL.encode(secret) + "="
        #expect(throws: ProtocolError.authFailed) {
            _ = try decodeModel(SessionCreated.self, sessionCreatedJSON(secret: padded))
        }
    }

    @Test func sessionCreatedRejectsStandardBase64Alphabet() {
        let secret = Data((0..<32).map { UInt8(255 - $0) })
        let standard = secret.base64EncodedString()
        #expect(standard.contains("="))
        #expect(throws: ProtocolError.authFailed) {
            _ = try decodeModel(SessionCreated.self, sessionCreatedJSON(secret: standard))
        }
    }

    @Test func sessionCreatedRejectsWrongSecretLength() {
        let short = Base64URL.encode(Data(repeating: 0x01, count: 31))
        #expect(throws: ProtocolError.authFailed) {
            _ = try decodeModel(SessionCreated.self, sessionCreatedJSON(secret: short))
        }
        let long = Base64URL.encode(Data(repeating: 0x01, count: 33))
        #expect(throws: ProtocolError.authFailed) {
            _ = try decodeModel(SessionCreated.self, sessionCreatedJSON(secret: long))
        }
    }

    @Test func sessionCreatedRejectsMissingOrNonStringSecret() {
        let missing = """
        {
          "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
          "instance_id": "11111111-2222-3333-4444-555555555555",
          "package": "org.fdroid.fdroid",
          "state": "preparing",
          "signal_url": "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal",
          "udp_port": 40000,
          "created_at": "2026-12-29T10:00:00Z"
        }
        """
        #expect(throws: ProtocolError.authFailed) {
            _ = try decodeModel(SessionCreated.self, missing)
        }
        let nonString = """
        {
          "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
          "instance_id": "11111111-2222-3333-4444-555555555555",
          "package": "org.fdroid.fdroid",
          "state": "preparing",
          "signal_url": "/v1/sessions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/signal",
          "udp_port": 40000,
          "created_at": "2026-12-29T10:00:00Z",
          "session_secret": 123
        }
        """
        #expect(throws: ProtocolError.authFailed) {
            _ = try decodeModel(SessionCreated.self, nonString)
        }
    }
}

private struct InstanceListProbe: Decodable {
    let instances: [Instance]
}

private struct AppListProbe: Decodable {
    let apps: [App]
}

private extension InstanceState {
    static let allCases: [InstanceState] = [.stopped, .starting, .running, .paused, .stopping]
}

private extension AppInstallState {
    static let allCases: [AppInstallState] = [.validating, .installing, .installed, .failed]
}

private extension SessionState {
    static let allCases: [SessionState] = [.preparing, .active, .suspended, .closed]
}
