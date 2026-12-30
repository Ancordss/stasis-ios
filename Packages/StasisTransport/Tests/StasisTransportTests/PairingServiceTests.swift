import Foundation
import Testing
@testable import StasisTransport

private let testFingerprint = "4f2b6a0c9d1e8f7a6b5c4d3e2f1a0b9c8d7e6f5a4b3c2d1e0f9a8b7c6d5e4f3a"
private let otherFingerprint = "0000000000000000000000000000000000000000000000000000000000000000"
private let defaultInstanceID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

private func makeStatus() -> ServerStatus {
    ServerStatus(
        version: "0.1.0",
        tls_fingerprint: testFingerprint,
        udp_port: 40000,
        default_instance_id: defaultInstanceID,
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

private func statusJSON(fingerprint: String? = testFingerprint) -> String {
    let fingerprintField = fingerprint.map { "\"tls_fingerprint\": \"\($0)\"," } ?? ""
    return """
    {
      "version": "0.1.0",
      \(fingerprintField)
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
}

private func okStatusResponse(_ json: String = statusJSON()) -> PairingHTTPResponse {
    PairingHTTPResponse(statusCode: 200, data: Data(json.utf8))
}

private func errorResponse(
    status: Int,
    code: String,
    message: String,
    details: String? = nil
) -> PairingHTTPResponse {
    let detailsField = details.map { ",\"details\":\($0)" } ?? ""
    let json = "{\"code\":\"\(code)\",\"message\":\"\(message)\"\(detailsField)}"
    return PairingHTTPResponse(statusCode: status, data: Data(json.utf8))
}

private final class FakeSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [UUID: String] = [:]
    private var deleted: [UUID] = []

    func saveToken(_ token: String, profileID: UUID) throws {
        lock.lock()
        tokens[profileID] = token
        lock.unlock()
    }

    func token(profileID: UUID) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return tokens[profileID]
    }

    func deleteToken(profileID: UUID) throws {
        lock.lock()
        tokens.removeValue(forKey: profileID)
        deleted.append(profileID)
        lock.unlock()
    }

    var storedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return tokens.count
    }

    var deletedProfileIDs: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return deleted
    }
}

private final class FakeProfileStore: ServerProfileStore, @unchecked Sendable {
    private let lock = NSLock()
    private var active: ServerProfile?
    private var statuses: [UUID: ServerStatus] = [:]
    private var removedStatusIDs: [UUID] = []

    func saveActiveProfile(_ profile: ServerProfile) {
        lock.lock()
        active = profile
        lock.unlock()
    }

    func activeProfile() -> ServerProfile? {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func clearActiveProfile() {
        lock.lock()
        active = nil
        lock.unlock()
    }

    func saveStatus(_ status: ServerStatus, for profileID: UUID) {
        lock.lock()
        statuses[profileID] = status
        lock.unlock()
    }

    func status(for profileID: UUID) -> ServerStatus? {
        lock.lock()
        defer { lock.unlock() }
        return statuses[profileID]
    }

    func removeStatus(for profileID: UUID) {
        lock.lock()
        statuses.removeValue(forKey: profileID)
        removedStatusIDs.append(profileID)
        lock.unlock()
    }

    var statusCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return statuses.count
    }

    var removedStatuses: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return removedStatusIDs
    }
}

private final class MockPairingTransport: PairingTransport, @unchecked Sendable {
    struct StatusCall: Equatable, Sendable {
        let baseURL: URL
        let token: String
        let fingerprint: String
    }

    struct ExchangeCall: Equatable, Sendable {
        let baseURL: URL
        let code: String
        let fingerprint: String
    }

    private let lock = NSLock()
    private var probeResult: Result<ProbeHTTPResult, Error>
    private var statusResult: Result<PairingHTTPResponse, Error>
    private var exchangeResult: Result<PairingHTTPResponse, Error>
    private var probeCallsStorage: [URL] = []
    private var statusCallsStorage: [StatusCall] = []
    private var exchangeCallsStorage: [ExchangeCall] = []

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    init(
        probeResult: Result<ProbeHTTPResult, Error> = .failure(APIError.notConnected),
        statusResult: Result<PairingHTTPResponse, Error> = .failure(APIError.notConnected),
        exchangeResult: Result<PairingHTTPResponse, Error> = .failure(APIError.notConnected)
    ) {
        self.probeResult = probeResult
        self.statusResult = statusResult
        self.exchangeResult = exchangeResult
    }

    func setProbeResult(_ result: Result<ProbeHTTPResult, Error>) {
        lock.lock()
        probeResult = result
        lock.unlock()
    }

    func setStatusResult(_ result: Result<PairingHTTPResponse, Error>) {
        lock.lock()
        statusResult = result
        lock.unlock()
    }

    func setExchangeResult(_ result: Result<PairingHTTPResponse, Error>) {
        lock.lock()
        exchangeResult = result
        lock.unlock()
    }

    func probeHealth(baseURL: URL) async throws -> ProbeHTTPResult {
        let result: Result<ProbeHTTPResult, Error> = locked {
            probeCallsStorage.append(baseURL)
            return probeResult
        }
        return try result.get()
    }

    func fetchStatus(
        baseURL: URL,
        token: String,
        confirmedFingerprintHex: String
    ) async throws -> PairingHTTPResponse {
        let result: Result<PairingHTTPResponse, Error> = locked {
            statusCallsStorage.append(StatusCall(baseURL: baseURL, token: token, fingerprint: confirmedFingerprintHex))
            return statusResult
        }
        return try result.get()
    }

    func exchangePairingCode(
        baseURL: URL,
        code: String,
        confirmedFingerprintHex: String
    ) async throws -> PairingHTTPResponse {
        let result: Result<PairingHTTPResponse, Error> = locked {
            exchangeCallsStorage.append(ExchangeCall(baseURL: baseURL, code: code, fingerprint: confirmedFingerprintHex))
            return exchangeResult
        }
        return try result.get()
    }

    var probeCalls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return probeCallsStorage
    }

    var statusCalls: [StatusCall] {
        lock.lock()
        defer { lock.unlock() }
        return statusCallsStorage
    }

    var exchangeCalls: [ExchangeCall] {
        lock.lock()
        defer { lock.unlock() }
        return exchangeCallsStorage
    }
}

private func captureAPIError(_ operation: () async throws -> Void) async -> APIError? {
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

@Suite("PairingService")
struct PairingServiceTests {
    @Test func probeNormalizesURLReturnsLowercaseFingerprintAndPersistsNothing() async throws {
        let probe = ProbeHTTPResult(
            response: PairingHTTPResponse(statusCode: 200, data: Data(#"{"status":"ok"}"#.utf8)),
            observedFingerprintHex: "  \(testFingerprint.uppercased())  "
        )
        let transport = MockPairingTransport(probeResult: .success(probe))
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let result = try await service.probe(baseURL: URL(string: "https://Example.com:8443/")!)

        #expect(result == PairingProbe(observedFingerprintHex: testFingerprint))
        #expect(transport.probeCalls.map(\.absoluteString) == ["https://Example.com:8443"])
        #expect(transport.statusCalls.isEmpty)
        #expect(profiles.activeProfile() == nil)
        #expect(profiles.statusCount == 0)
        #expect(secrets.storedCount == 0)
    }

    @Test func probeRejectsInvalidBaseURLsWithoutCallingTransport() async {
        let transport = MockPairingTransport()
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let httpError = await captureAPIError {
            _ = try await service.probe(baseURL: URL(string: "http://example.com")!)
        }
        #expect(httpError == .other(message: "The base URL must use HTTPS"))

        let ftpError = await captureAPIError {
            _ = try await service.probe(baseURL: URL(string: "ftp://example.com")!)
        }
        #expect(ftpError == .other(message: "The base URL must use HTTPS"))

        let credentialsError = await captureAPIError {
            _ = try await service.probe(baseURL: URL(string: "https://user:pass@example.com")!)
        }
        #expect(credentialsError == .other(message: "The base URL must not include credentials"))

        let queryError = await captureAPIError {
            _ = try await service.probe(baseURL: URL(string: "https://example.com/?x=1")!)
        }
        #expect(queryError == .other(message: "The base URL must not include a query or fragment"))

        #expect(transport.probeCalls.isEmpty)
        #expect(profiles.activeProfile() == nil)
        #expect(secrets.storedCount == 0)
    }

    @Test func probeMapsTransportErrorsAndCancellation() async {
        let transport = MockPairingTransport(probeResult: .failure(URLError(.notConnectedToInternet)))
        let service = PairingService(
            transport: transport,
            profileStore: FakeProfileStore(),
            secretStore: FakeSecretStore()
        )
        let networkError = await captureAPIError {
            _ = try await service.probe(baseURL: URL(string: "https://example.com")!)
        }
        #expect(networkError == .notConnected)

        transport.setProbeResult(.failure(CancellationError()))
        let cancelled = await captureAPIError {
            _ = try await service.probe(baseURL: URL(string: "https://example.com")!)
        }
        #expect(cancelled == .cancelled)
    }

    @Test func probeNon200ReturnsServerError() async {
        let transport = MockPairingTransport(
            probeResult: .success(
                ProbeHTTPResult(
                    response: PairingHTTPResponse(statusCode: 500, data: Data("no json".utf8)),
                    observedFingerprintHex: testFingerprint
                )
            )
        )
        let service = PairingService(
            transport: transport,
            profileStore: FakeProfileStore(),
            secretStore: FakeSecretStore()
        )
        let error = await captureAPIError {
            _ = try await service.probe(baseURL: URL(string: "https://example.com")!)
        }
        guard let error, case .server(let status, let code, _, let details) = error else {
            Issue.record("Expected server error, got \(String(describing: error))")
            return
        }
        #expect(status == 500)
        #expect(code == "http_500")
        #expect(details == nil)
    }

    @Test func completePairingSuccessPersistsAllAndUsesDefaultName() async throws {
        let transport = MockPairingTransport(statusResult: .success(okStatusResponse()))
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let result = try await service.completePairing(
            baseURL: URL(string: "https://example.com:8443/")!,
            token: "  secret-token  ",
            confirmedFingerprintHex: "  \(testFingerprint.uppercased())  "
        )

        let expectedStatus = makeStatus()
        #expect(result.status == expectedStatus)
        #expect(result.profile.name == "example.com:8443")
        #expect(result.profile.baseURL.absoluteString == "https://example.com:8443")
        #expect(result.profile.tlsFingerprint == testFingerprint)
        #expect(result.profile.tlsFingerprint.range(of: testFingerprint.uppercased()) == nil)
        #expect(profiles.activeProfile() == result.profile)
        #expect(profiles.statusCount == 1)
        #expect(try secrets.token(profileID: result.profile.id) == "secret-token")
        #expect(service.cachedStatus(for: result.profile.id) == expectedStatus)
        #expect(service.cachedStatus(for: result.profile) == expectedStatus)
        #expect(service.activeProfile == result.profile)
        #expect(try service.token(for: result.profile.id) == "secret-token")

        let calls = transport.statusCalls
        #expect(calls.count == 1)
        #expect(calls[0].baseURL.absoluteString == "https://example.com:8443")
        #expect(calls[0].token == "secret-token")
        #expect(calls[0].fingerprint == testFingerprint)
        #expect(transport.probeCalls.isEmpty)
    }

    @Test func completePairingUsesEditableNameAndHostDefaults() async throws {
        let transport = MockPairingTransport(statusResult: .success(okStatusResponse()))
        let service = PairingService(
            transport: transport,
            profileStore: FakeProfileStore(),
            secretStore: FakeSecretStore()
        )

        let named = try await service.completePairing(
            baseURL: URL(string: "https://example.com:443/")!,
            token: "tok",
            confirmedFingerprintHex: testFingerprint,
            name: "  Mi Server  "
        )
        #expect(named.profile.name == "Mi Server")
        #expect(named.profile.baseURL.absoluteString == "https://example.com")

        let withoutName = try await service.completePairing(
            baseURL: URL(string: "https://example.com")!,
            token: "tok",
            confirmedFingerprintHex: testFingerprint
        )
        #expect(withoutName.profile.name == "example.com")

        let blankName = try await service.completePairing(
            baseURL: URL(string: "https://example.com:8443")!,
            token: "tok",
            confirmedFingerprintHex: testFingerprint,
            name: "   "
        )
        #expect(blankName.profile.name == "example.com:8443")
    }

    @Test func completePairing401ParsesErrorAndPersistsNothing() async {
        let transport = MockPairingTransport(
            statusResult: .success(
                errorResponse(status: 401, code: "unauthorized", message: "missing or invalid bearer token")
            )
        )
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let error = await captureAPIError {
            _ = try await service.completePairing(
                baseURL: URL(string: "https://example.com")!,
                token: "bad",
                confirmedFingerprintHex: testFingerprint
            )
        }
        #expect(
            error == .server(
                status: 401,
                code: "unauthorized",
                message: "missing or invalid bearer token",
                details: nil
            )
        )
        #expect(profiles.activeProfile() == nil)
        #expect(profiles.statusCount == 0)
        #expect(secrets.storedCount == 0)
    }

    @Test func completePairing401GenericWhenBodyIsNotJSON() async {
        let transport = MockPairingTransport(
            statusResult: .success(PairingHTTPResponse(statusCode: 401, data: Data()))
        )
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let error = await captureAPIError {
            _ = try await service.completePairing(
                baseURL: URL(string: "https://example.com")!,
                token: "bad",
                confirmedFingerprintHex: testFingerprint
            )
        }
        #expect(
            error == .server(
                status: 401,
                code: "unauthorized",
                message: "missing or invalid bearer token",
                details: nil
            )
        )
        #expect(profiles.activeProfile() == nil)
        #expect(secrets.storedCount == 0)
    }

    @Test func completePairingPinMismatchPersistsNothing() async {
        let transport = MockPairingTransport(statusResult: .failure(APIError.tlsPinMismatch))
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let error = await captureAPIError {
            _ = try await service.completePairing(
                baseURL: URL(string: "https://example.com")!,
                token: "tok",
                confirmedFingerprintHex: testFingerprint
            )
        }
        #expect(error == .tlsPinMismatch)
        #expect(profiles.activeProfile() == nil)
        #expect(profiles.statusCount == 0)
        #expect(secrets.storedCount == 0)
    }

    @Test func completePairingCancellationPersistsNothing() async {
        let transport = MockPairingTransport(statusResult: .failure(CancellationError()))
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let cancelled = await captureAPIError {
            _ = try await service.completePairing(
                baseURL: URL(string: "https://example.com")!,
                token: "tok",
                confirmedFingerprintHex: testFingerprint
            )
        }
        #expect(cancelled == .cancelled)

        transport.setStatusResult(.failure(APIError.cancelled))
        let cancelledAgain = await captureAPIError {
            _ = try await service.completePairing(
                baseURL: URL(string: "https://example.com")!,
                token: "tok",
                confirmedFingerprintHex: testFingerprint
            )
            _ = otherFingerprint
        }
        #expect(cancelledAgain == .cancelled)
        #expect(profiles.activeProfile() == nil)
        #expect(profiles.statusCount == 0)
        #expect(secrets.storedCount == 0)
    }

    @Test func completePairingInvalidStatusJSONPersistsNothing() async {
        let transport = MockPairingTransport(
            statusResult: .success(PairingHTTPResponse(statusCode: 200, data: Data("not-json".utf8)))
        )
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let error = await captureAPIError {
            _ = try await service.completePairing(
                baseURL: URL(string: "https://example.com")!,
                token: "tok",
                confirmedFingerprintHex: testFingerprint
            )
        }
        #expect(error == .invalidResponse)
        #expect(profiles.activeProfile() == nil)
        #expect(profiles.statusCount == 0)
        #expect(secrets.storedCount == 0)
    }

    @Test func completePairingConflictParsesDetailsAndPersistsNothing() async {
        let transport = MockPairingTransport(
            statusResult: .success(
                errorResponse(
                    status: 409,
                    code: "session_already_exists",
                    message: "session already exists",
                    details: #"{"session_id":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"}"#
                )
            )
        )
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)

        let error = await captureAPIError {
            _ = try await service.completePairing(
                baseURL: URL(string: "https://example.com")!,
                token: "tok",
                confirmedFingerprintHex: testFingerprint
            )
        }
        #expect(
            error == .server(
                status: 409,
                code: "session_already_exists",
                message: "session already exists",
                details: .object(["session_id": .string("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")])
            )
        )
        #expect(profiles.activeProfile() == nil)
        #expect(secrets.storedCount == 0)
    }

    @Test func signOutClearsTokenProfileAndCachedStatus() async throws {
        let transport = MockPairingTransport(statusResult: .success(okStatusResponse()))
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)
        let result = try await service.completePairing(
            baseURL: URL(string: "https://example.com")!,
            token: "tok",
            confirmedFingerprintHex: testFingerprint
        )
        let id = result.profile.id
        #expect(try secrets.token(profileID: id) == "tok")

        service.signOut()

        #expect(try secrets.token(profileID: id) == nil)
        #expect(secrets.deletedProfileIDs == [id])
        #expect(profiles.activeProfile() == nil)
        #expect(profiles.status(for: id) == nil)
        #expect(profiles.removedStatuses == [id])
        #expect(service.cachedStatus(for: id) == nil)
    }

    @Test func cachedStatusForUnknownProfileIsNil() {
        let service = PairingService(
            transport: MockPairingTransport(),
            profileStore: FakeProfileStore(),
            secretStore: FakeSecretStore()
        )
        #expect(service.cachedStatus(for: UUID()) == nil)
        #expect(service.activeProfile == nil)
    }

    @Test func serverProfileNormalizesHTTPSBaseURLs() throws {
        let root = try ServerProfile.normalizeBaseURL(URL(string: "https://example.com/")!)
        #expect(root.absoluteString == "https://example.com")
        #expect(root.path == "")

        let port = try ServerProfile.normalizeBaseURL(URL(string: "https://example.com:8443/")!)
        #expect(port.absoluteString == "https://example.com:8443")
        #expect(port.host == "example.com")
        #expect(port.port == 8443)

        let defaultPort = try ServerProfile.normalizeBaseURL(URL(string: "https://example.com:443/")!)
        #expect(defaultPort.absoluteString == "https://example.com")
        #expect(defaultPort.port == nil)

        let path = try ServerProfile.normalizeBaseURL(URL(string: "https://example.com/stasis///")!)
        #expect(path.absoluteString == "https://example.com/stasis")
        #expect(path.path == "/stasis")
    }

    @Test func serverProfileRejectsInvalidBaseURLs() {
        #expect(throws: APIError.other(message: "The base URL must use HTTPS")) {
            _ = try ServerProfile.normalizeBaseURL(URL(string: "http://example.com")!)
        }
        #expect(throws: APIError.other(message: "The base URL must use HTTPS")) {
            _ = try ServerProfile.normalizeBaseURL(URL(string: "ftp://example.com")!)
        }
        #expect(throws: APIError.other(message: "The base URL must not include credentials")) {
            _ = try ServerProfile.normalizeBaseURL(URL(string: "https://user:pass@example.com")!)
        }
        #expect(throws: APIError.other(message: "The base URL must not include a query or fragment")) {
            _ = try ServerProfile.normalizeBaseURL(URL(string: "https://example.com/?x=1")!)
        }
        #expect(throws: APIError.other(message: "The base URL must not include a query or fragment")) {
            _ = try ServerProfile.normalizeBaseURL(URL(string: "https://example.com/#frag")!)
        }
    }

    @Test func defaultNameUsesHostAndNonDefaultPort() {
        #expect(ServerProfile.defaultName(for: URL(string: "https://example.com")!) == "example.com")
        #expect(ServerProfile.defaultName(for: URL(string: "https://example.com:443")!) == "example.com")
        #expect(ServerProfile.defaultName(for: URL(string: "https://example.com:8443")!) == "example.com:8443")
        #expect(ServerProfile.defaultName(for: URL(string: "https://[::1]:8443")!) == "[::1]:8443")
    }

    @Test func userDefaultsProfileStoreRoundTripsAndIsolatesByProfileID() throws {
        let suiteName = "stasis.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsServerProfileStore(defaults: defaults, keyPrefix: "stasis.test.")

        #expect(store.activeProfile() == nil)

        let profile = ServerProfile(
            id: UUID(),
            name: "Mi Server",
            baseURL: URL(string: "https://example.com:8443")!,
            tlsFingerprint: testFingerprint
        )
        store.saveActiveProfile(profile)
        #expect(store.activeProfile() == profile)
        store.clearActiveProfile()
        #expect(store.activeProfile() == nil)

        let firstID = UUID()
        let secondID = UUID()
        let status = makeStatus()
        store.saveStatus(status, for: firstID)
        store.saveStatus(makeStatusWithoutFingerprint(), for: secondID)
        #expect(store.status(for: firstID) == status)
        #expect(store.status(for: secondID) == makeStatusWithoutFingerprint())
        #expect(store.status(for: UUID()) == nil)

        store.removeStatus(for: firstID)
        #expect(store.status(for: firstID) == nil)
        #expect(store.status(for: secondID) == makeStatusWithoutFingerprint())
    }

    @Test func tlsFingerprintKnownSHA256AndConstantTimeCompare() {
        let der = Data([0x30, 0x82, 0x01, 0x0a, 0x02, 0x03, 0x01, 0x00, 0x05, 0x30, 0x00])
        #expect(TLSFingerprint.hex(data: der) == "b58caf2ec7695b7ca4b5475c3e63c95c5e0447a710b8646f33d5cbe3782c7d4c")
        #expect(TLSFingerprint.hex(data: Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(TLSFingerprint.hex(data: Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let hex = TLSFingerprint.hex(data: der)
        #expect(hex.count == 64)
        #expect(hex == hex.lowercased())

        #expect(TLSFingerprint.constantTimeEquals(testFingerprint, testFingerprint))
        #expect(TLSFingerprint.constantTimeEquals("", ""))
        #expect(!TLSFingerprint.constantTimeEquals(testFingerprint, otherFingerprint))
        #expect(!TLSFingerprint.constantTimeEquals(testFingerprint, testFingerprint.dropLast().description))
        #expect(!TLSFingerprint.constantTimeEquals(testFingerprint, testFingerprint.uppercased()))
        #expect(!TLSFingerprint.constantTimeEquals("", "a"))
        let oneCharDiff = String(testFingerprint.dropLast()) + (testFingerprint.hasSuffix("a") ? "b" : "a")
        #expect(!TLSFingerprint.constantTimeEquals(testFingerprint, oneCharDiff))
    }

    @Test func pinnedSessionTrustDecisionUsesInjectedProvider() {
        let pin = testFingerprint
        let matching = PinnedURLSession(pinnedFingerprintHex: pin, leafFingerprintProvider: { _ in pin })
        #expect(matching.verifyServerTrust(nil))

        let mismatching = PinnedURLSession(pinnedFingerprintHex: pin, leafFingerprintProvider: { _ in otherFingerprint })
        #expect(!mismatching.verifyServerTrust(nil))

        let unavailable = PinnedURLSession(pinnedFingerprintHex: pin, leafFingerprintProvider: { _ in nil })
        #expect(!unavailable.verifyServerTrust(nil))

        let uppercasePin = PinnedURLSession(pinnedFingerprintHex: pin.uppercased(), leafFingerprintProvider: { _ in pin })
        #expect(uppercasePin.verifyServerTrust(nil))

        let empty = PinnedURLSession(pinnedFingerprintHex: "", leafFingerprintProvider: { _ in "" })
        #expect(!empty.verifyServerTrust(nil))

        let emptyObserved = PinnedURLSession(pinnedFingerprintHex: pin, leafFingerprintProvider: { _ in "" })
        #expect(!emptyObserved.verifyServerTrust(nil))
    }

    @Test func pinnedSessionRejectsHTTPRedirects() {
        final class Capture: @unchecked Sendable {
            var called = false
            var request: URLRequest?
        }
        let delegate = PinnedURLSession(pinnedFingerprintHex: testFingerprint)
        let configuration = URLSessionConfiguration.ephemeral
        let session = delegate.makeURLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let original = URL(string: "https://example.com/v1/status")!
        let task = session.dataTask(with: URLRequest(url: original))
        let response = HTTPURLResponse(
            url: original,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": "https://evil.example/"]
        )!
        let newRequest = URLRequest(url: URL(string: "https://evil.example/")!)
        let capture = Capture()
        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: newRequest
        ) { request in
            capture.called = true
            capture.request = request
        }
        #expect(capture.called)
        #expect(capture.request == nil)
    }

    @Test func pairFromQRSystemTrustedExchangesCodeAndPersists() async throws {
        let transport = MockPairingTransport(
            probeResult: .success(
                ProbeHTTPResult(
                    response: PairingHTTPResponse(statusCode: 200, data: Data(#"{"status":"ok"}"#.utf8)),
                    observedFingerprintHex: testFingerprint,
                    isSystemTrusted: true
                )
            ),
            statusResult: .success(okStatusResponse()),
            exchangeResult: .success(okExchangeResponse("qr-token"))
        )
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)
        let payload = PairingQRPayload(
            baseURL: URL(string: "https://stasis.example.com")!,
            code: "one-time-code-1234",
            pin: otherFingerprint,
            name: "Home"
        )

        let result = try await service.pairFromQR(payload)

        let expectedPin = PinnedURLSession.systemCATrustPin(observedFingerprintHex: testFingerprint)
        #expect(result.profile.tlsFingerprint == expectedPin)
        #expect(result.profile.name == "Home")
        #expect(try secrets.token(profileID: result.profile.id) == "qr-token")
        #expect(profiles.activeProfile() == result.profile)
        #expect(transport.exchangeCalls.count == 1)
        #expect(transport.exchangeCalls[0].code == "one-time-code-1234")
        #expect(transport.exchangeCalls[0].fingerprint == expectedPin)
        #expect(transport.statusCalls.count == 1)
        #expect(transport.statusCalls[0].token == "qr-token")
    }

    @Test func pairFromQRSelfSignedRequiresMatchingPin() async throws {
        let probe = ProbeHTTPResult(
            response: PairingHTTPResponse(statusCode: 200, data: Data(#"{"status":"ok"}"#.utf8)),
            observedFingerprintHex: testFingerprint,
            isSystemTrusted: false
        )
        let transport = MockPairingTransport(
            probeResult: .success(probe),
            statusResult: .success(okStatusResponse()),
            exchangeResult: .success(okExchangeResponse("self-token"))
        )
        let service = PairingService(
            transport: transport,
            profileStore: FakeProfileStore(),
            secretStore: FakeSecretStore()
        )
        let matching = PairingQRPayload(
            baseURL: URL(string: "https://stasis.example.com:8443")!,
            code: "one-time-code-1234",
            pin: testFingerprint
        )
        _ = try await service.pairFromQR(matching)
        #expect(transport.exchangeCalls[0].fingerprint == testFingerprint)

        transport.setExchangeResult(.failure(APIError.notConnected))
        let mismatching = PairingQRPayload(
            baseURL: URL(string: "https://stasis.example.com:8443")!,
            code: "one-time-code-1234",
            pin: otherFingerprint
        )
        let error = await captureAPIError {
            _ = try await service.pairFromQR(mismatching)
        }
        #expect(error == .tlsPinMismatch)
        #expect(transport.exchangeCalls.count == 1)
    }

    @Test func pairFromQRExchangeFailurePersistsNothing() async {
        let transport = MockPairingTransport(
            probeResult: .success(
                ProbeHTTPResult(
                    response: PairingHTTPResponse(statusCode: 200, data: Data(#"{"status":"ok"}"#.utf8)),
                    observedFingerprintHex: testFingerprint,
                    isSystemTrusted: true
                )
            ),
            statusResult: .success(okStatusResponse()),
            exchangeResult: .success(
                errorResponse(status: 401, code: "invalid_pairing_code", message: "pairing code is invalid or expired")
            )
        )
        let profiles = FakeProfileStore()
        let secrets = FakeSecretStore()
        let service = PairingService(transport: transport, profileStore: profiles, secretStore: secrets)
        let payload = PairingQRPayload(
            baseURL: URL(string: "https://example.com")!,
            code: "expired-code-1234"
        )

        let error = await captureAPIError {
            _ = try await service.pairFromQR(payload)
        }
        #expect(
            error == .server(
                status: 401,
                code: "invalid_pairing_code",
                message: "pairing code is invalid or expired",
                details: nil
            )
        )
        #expect(profiles.activeProfile() == nil)
        #expect(secrets.storedCount == 0)
        #expect(transport.statusCalls.isEmpty)
    }

    @Test func pairFromQRMissingPinForUntrustedCertFailsBeforeExchange() async {
        let transport = MockPairingTransport(
            probeResult: .success(
                ProbeHTTPResult(
                    response: PairingHTTPResponse(statusCode: 200, data: Data(#"{"status":"ok"}"#.utf8)),
                    observedFingerprintHex: testFingerprint,
                    isSystemTrusted: false
                )
            )
        )
        let service = PairingService(
            transport: transport,
            profileStore: FakeProfileStore(),
            secretStore: FakeSecretStore()
        )
        let payload = PairingQRPayload(
            baseURL: URL(string: "https://example.com")!,
            code: "one-time-code-1234"
        )
        let error = await captureAPIError {
            _ = try await service.pairFromQR(payload)
        }
        #expect(error == .tlsPinMismatch)
        #expect(transport.exchangeCalls.isEmpty)
    }
}

private func okExchangeResponse(_ token: String) -> PairingHTTPResponse {
    PairingHTTPResponse(statusCode: 200, data: Data("{\"token\":\"\(token)\"}".utf8))
}

private func makeStatusWithoutFingerprint() -> ServerStatus {
    ServerStatus(
        version: "0.1.0",
        tls_fingerprint: nil,
        udp_port: 40001,
        default_instance_id: defaultInstanceID,
        limits: Limits(
            max_concurrent_sessions: 1,
            session_grace_seconds: 30,
            inactivity_timeout_seconds: 5,
            idle_pause_after_seconds: 300,
            idle_stop_after_seconds: 3600,
            max_upload_bytes: 1024
        )
    )
}
