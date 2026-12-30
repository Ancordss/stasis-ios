import Foundation

public struct PairingHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let data: Data

    public init(statusCode: Int, data: Data) {
        self.statusCode = statusCode
        self.data = data
    }
}

public struct ProbeHTTPResult: Equatable, Sendable {
    public let response: PairingHTTPResponse
    public let observedFingerprintHex: String
    /// True when the presented certificate chain is trusted by the system for
    /// this hostname (public CA); the UI then stores a CA-validation profile
    /// instead of pinning the rotating leaf certificate.
    public let isSystemTrusted: Bool

    public init(
        response: PairingHTTPResponse,
        observedFingerprintHex: String,
        isSystemTrusted: Bool = false
    ) {
        self.response = response
        self.observedFingerprintHex = observedFingerprintHex
        self.isSystemTrusted = isSystemTrusted
    }
}

/// Injectable transport for the pairing flow (TOFU probe and pin verification).
public protocol PairingTransport: Sendable {
    func probeHealth(baseURL: URL) async throws -> ProbeHTTPResult
    func fetchStatus(baseURL: URL, token: String, confirmedFingerprintHex: String) async throws -> PairingHTTPResponse
    func exchangePairingCode(baseURL: URL, code: String, confirmedFingerprintHex: String) async throws -> PairingHTTPResponse
}

public struct URLSessionPairingTransport: PairingTransport {
    public typealias TOFUSessionFactory = @Sendable () -> TOFUSession
    public typealias PinnedSessionFactory = @Sendable (String) -> URLSession

    private let makeTOFUSession: TOFUSessionFactory
    private let makePinnedSession: PinnedSessionFactory

    public init(
        makeTOFUSession: @escaping TOFUSessionFactory = { TOFUSession() },
        makePinnedSession: @escaping PinnedSessionFactory = { PinnedURLSession.makeSession(pinnedFingerprintHex: $0) }
    ) {
        self.makeTOFUSession = makeTOFUSession
        self.makePinnedSession = makePinnedSession
    }

    public func probeHealth(baseURL: URL) async throws -> ProbeHTTPResult {
        let tofu = makeTOFUSession()
        defer { tofu.invalidate() }
        var request = URLRequest(url: try pairingEndpoint(baseURL: baseURL, path: "/healthz"))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await tofu.session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }
            guard let observed = tofu.observedFingerprintHex, !observed.isEmpty else {
                throw APIError.invalidResponse
            }
            return ProbeHTTPResult(
                response: PairingHTTPResponse(statusCode: http.statusCode, data: data),
                observedFingerprintHex: observed,
                isSystemTrusted: tofu.isSystemTrusted
            )
        } catch {
            throw APIError.transport(error)
        }
    }

    public func fetchStatus(
        baseURL: URL,
        token: String,
        confirmedFingerprintHex: String
    ) async throws -> PairingHTTPResponse {
        let client = URLSessionHTTPClient(session: makePinnedSession(confirmedFingerprintHex))
        var request = URLRequest(url: try pairingEndpoint(baseURL: baseURL, path: "/v1/status"))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await client.request(request)
            return PairingHTTPResponse(statusCode: response.statusCode, data: data)
        } catch {
            throw APIError.transport(error)
        }
    }

    public func exchangePairingCode(
        baseURL: URL,
        code: String,
        confirmedFingerprintHex: String
    ) async throws -> PairingHTTPResponse {
        let client = URLSessionHTTPClient(session: makePinnedSession(confirmedFingerprintHex))
        var request = URLRequest(url: try pairingEndpoint(baseURL: baseURL, path: "/v1/pairing-codes/exchange"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": code])
        do {
            let (data, response) = try await client.request(request)
            return PairingHTTPResponse(statusCode: response.statusCode, data: data)
        } catch {
            throw APIError.transport(error)
        }
    }
}

private func pairingEndpoint(baseURL: URL, path: String) throws -> URL {
    var base = baseURL.absoluteString
    while base.hasSuffix("/") {
        base.removeLast()
    }
    guard let url = URL(string: base + path) else {
        throw APIError.other(message: "The base URL is invalid")
    }
    return url
}

public final class PairingService: Sendable {
    private let transport: any PairingTransport
    private let profileStore: any ServerProfileStore
    private let secretStore: any SecretStore

    public init(
        transport: any PairingTransport = URLSessionPairingTransport(),
        profileStore: any ServerProfileStore = UserDefaultsServerProfileStore(),
        secretStore: any SecretStore = KeychainSecretStore()
    ) {
        self.transport = transport
        self.profileStore = profileStore
        self.secretStore = secretStore
    }

    public var activeProfile: ServerProfile? {
        profileStore.activeProfile()
    }

    public func token(for profileID: UUID) throws -> String? {
        try secretStore.token(profileID: profileID)
    }

    /// `GET /healthz` without a token over an ephemeral TOFU session. Persists nothing.
    public func probe(baseURL: URL) async throws -> PairingProbe {
        let normalized: URL
        do {
            normalized = try ServerProfile.normalizeBaseURL(baseURL)
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.other(message: error.localizedDescription)
        }
        if Task.isCancelled {
            throw APIError.cancelled
        }
        let result: ProbeHTTPResult
        do {
            result = try await transport.probeHealth(baseURL: normalized)
        } catch {
            throw APIError.transport(error)
        }
        if Task.isCancelled {
            throw APIError.cancelled
        }
        guard result.response.statusCode == 200 else {
            throw APIError.fromResponse(status: result.response.statusCode, data: result.response.data)
        }
        let fingerprint = result.observedFingerprintHex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !fingerprint.isEmpty else {
            throw APIError.invalidResponse
        }
        return PairingProbe(
            observedFingerprintHex: fingerprint,
            isSystemTrusted: result.isSystemTrusted
        )
    }

    /// Verifies `GET /v1/status` with bearer over a pinned session and only then persists
    /// profile + pin (UserDefaults), token (Keychain), and cached `ServerStatus`.
    public func completePairing(
        baseURL: URL,
        token: String,
        confirmedFingerprintHex: String,
        name: String? = nil
    ) async throws -> PairingResult {
        let normalized: URL
        do {
            normalized = try ServerProfile.normalizeBaseURL(baseURL)
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.other(message: error.localizedDescription)
        }
        let fingerprint = confirmedFingerprintHex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !fingerprint.isEmpty else {
            throw APIError.tlsPinMismatch
        }
        let bearer = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if Task.isCancelled {
            throw APIError.cancelled
        }

        let response: PairingHTTPResponse
        do {
            response = try await transport.fetchStatus(
                baseURL: normalized,
                token: bearer,
                confirmedFingerprintHex: fingerprint
            )
        } catch {
            throw APIError.transport(error)
        }
        if Task.isCancelled {
            throw APIError.cancelled
        }
        guard response.statusCode == 200 else {
            throw APIError.fromResponse(status: response.statusCode, data: response.data)
        }

        let status: ServerStatus
        do {
            status = try StasisCoding.makeDecoder().decode(ServerStatus.self, from: response.data)
        } catch {
            throw APIError.invalidResponse
        }

        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let profileName = trimmedName.isEmpty ? ServerProfile.defaultName(for: normalized) : trimmedName
        let profile = ServerProfile(
            id: UUID(),
            name: profileName,
            baseURL: normalized,
            tlsFingerprint: fingerprint
        )

        do {
            try secretStore.saveToken(bearer, profileID: profile.id)
        } catch {
            throw APIError.other(message: "Could not save the token to Keychain")
        }
        profileStore.saveActiveProfile(profile)
        profileStore.saveStatus(status, for: profile.id)
        return PairingResult(profile: profile, status: status)
    }

    /// Pairs by scanning a QR generated by `POST /v1/pairing-codes`.
    /// Persists nothing if the certificate, code, or `/v1/status` fails.
    public func pairFromQR(_ payload: PairingQRPayload) async throws -> PairingResult {
        let normalized: URL
        do {
            normalized = try ServerProfile.normalizeBaseURL(payload.baseURL)
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.other(message: error.localizedDescription)
        }
        if Task.isCancelled { throw APIError.cancelled }

        let probe = try await probe(baseURL: normalized)
        let confirmedPin: String
        if probe.isSystemTrusted {
            confirmedPin = PinnedURLSession.systemCATrustPin(
                observedFingerprintHex: probe.observedFingerprintHex
            )
        } else {
            guard let pin = payload.pin, TLSFingerprint.constantTimeEquals(pin, probe.observedFingerprintHex) else {
                throw APIError.tlsPinMismatch
            }
            confirmedPin = pin
        }
        if Task.isCancelled { throw APIError.cancelled }

        let exchangeResponse: PairingHTTPResponse
        do {
            exchangeResponse = try await transport.exchangePairingCode(
                baseURL: normalized,
                code: payload.code,
                confirmedFingerprintHex: confirmedPin
            )
        } catch {
            throw APIError.transport(error)
        }
        if Task.isCancelled { throw APIError.cancelled }
        guard exchangeResponse.statusCode == 200 else {
            throw APIError.fromResponse(status: exchangeResponse.statusCode, data: exchangeResponse.data)
        }
        let exchange: PairingExchangeBody
        do {
            exchange = try StasisCoding.makeDecoder().decode(PairingExchangeBody.self, from: exchangeResponse.data)
        } catch {
            throw APIError.invalidResponse
        }
        let token = exchange.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw APIError.invalidResponse
        }

        return try await completePairing(
            baseURL: normalized,
            token: token,
            confirmedFingerprintHex: confirmedPin,
            name: payload.name
        )
    }

    public func cachedStatus(for profileID: UUID) -> ServerStatus? {
        profileStore.status(for: profileID)
    }

    public func cachedStatus(for profile: ServerProfile) -> ServerStatus? {
        profileStore.status(for: profile.id)
    }

    /// Deletes the Keychain token, active profile, and cached status.
    public func signOut() {
        if let active = profileStore.activeProfile() {
            try? secretStore.deleteToken(profileID: active.id)
            profileStore.removeStatus(for: active.id)
        }
        profileStore.clearActiveProfile()
    }
}

private struct PairingExchangeBody: Decodable {
    let token: String
}
