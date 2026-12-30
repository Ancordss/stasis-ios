import CryptoKit
import Foundation
import Testing
import StasisProtocol
@testable import StasisTransport

// MARK: - Deterministic fakes

private final class TestClock: SessionCoordinatorClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ value: TimeInterval = 0) {
        self.value = value
    }

    func now() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: TimeInterval) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

private final class FakeAPI: SessionCoordinatorAPI, @unchecked Sendable {
    struct CreateCall: Equatable {
        let instanceID: UUID
        let package: String
        let capabilities: SessionCapabilities
    }

    var createResults: [Result<SessionCreated, APIError>] = []
    var sessionResults: [UUID: Result<Session, APIError>] = [:]
    var deleteErrors: [UUID: APIError] = [:]
    var statusResult: Result<ServerStatus, APIError> = .failure(.other(message: "unused"))
    private(set) var createCalls: [CreateCall] = []
    private(set) var sessionCalls: [UUID] = []
    private(set) var deleteCalls: [UUID] = []

    func createSession(
        instanceID: UUID,
        package: String,
        capabilities: SessionCapabilities
    ) async throws -> SessionCreated {
        createCalls.append(CreateCall(instanceID: instanceID, package: package, capabilities: capabilities))
        guard !createResults.isEmpty else {
            throw APIError.other(message: "unexpected createSession")
        }
        return try createResults.removeFirst().get()
    }

    func session(id: UUID) async throws -> Session {
        sessionCalls.append(id)
        guard let result = sessionResults[id] else {
            throw APIError.server(status: 404, code: "not_found", message: "not found", details: nil)
        }
        return try result.get()
    }

    func deleteSession(id: UUID) async throws {
        deleteCalls.append(id)
        if let error = deleteErrors[id] {
            throw error
        }
    }

    func status() async throws -> ServerStatus {
        try statusResult.get()
    }
}

private final class FakeSignalChannel: SignalChannel, @unchecked Sendable {
    let events: AsyncStream<SignalEvent>
    private let continuation: AsyncStream<SignalEvent>.Continuation

    var connectFailuresRemaining: Int
    var connectCalls = 0
    var sent: [SignalOutbound] = []
    var disconnectCalls = 0
    var sendError: Error?

    init(connectFailuresRemaining: Int = 0) {
        self.connectFailuresRemaining = connectFailuresRemaining
        var cont: AsyncStream<SignalEvent>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    func yield(_ event: SignalEvent) {
        continuation.yield(event)
    }

    func connect() async throws {
        connectCalls += 1
        if connectFailuresRemaining > 0 {
            connectFailuresRemaining -= 1
            throw APIError.notConnected
        }
    }

    func send(_ outbound: SignalOutbound) async throws {
        if let sendError { throw sendError }
        sent.append(outbound)
    }

    func disconnect() {
        disconnectCalls += 1
    }
}

private final class FakeSignalFactory: SessionCoordinatorSignalFactory, @unchecked Sendable {
    var failurePlan: [Int] = []
    var defaultConnectFailures = 0
    private(set) var channels: [FakeSignalChannel] = []
    private(set) var requestedSessionIDs: [UUID] = []
    private(set) var requestedURLs: [URL] = []

    func makeChannel(sessionID: UUID, signalURL: URL) -> any SignalChannel {
        requestedSessionIDs.append(sessionID)
        requestedURLs.append(signalURL)
        let failures = failurePlan.isEmpty ? defaultConnectFailures : failurePlan.removeFirst()
        let channel = FakeSignalChannel(connectFailuresRemaining: failures)
        channels.append(channel)
        return channel
    }
}

private final class FakeDatagramTransport: DatagramTransport, @unchecked Sendable {
    private let continuation: AsyncStream<Data>.Continuation
    let datagrams: AsyncStream<Data>

    private(set) var sent: [Data] = []
    private(set) var cancelCalls = 0
    var sendError: Error?

    init() {
        var cont: AsyncStream<Data>.Continuation!
        self.datagrams = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    func send(_ datagram: Data) async throws {
        if let sendError { throw sendError }
        sent.append(datagram)
    }

    func receive() -> AsyncStream<Data> {
        datagrams
    }

    func cancel() {
        cancelCalls += 1
        continuation.finish()
    }
}

private final class FakeDatagramFactory: SessionCoordinatorDatagramFactory, @unchecked Sendable {
    private(set) var transports: [FakeDatagramTransport] = []
    private(set) var endpoints: [(host: String, port: UInt16)] = []

    func makeTransport(host: String, port: UInt16) -> any DatagramTransport {
        endpoints.append((host, port))
        let transport = FakeDatagramTransport()
        transports.append(transport)
        return transport
    }
}

// MARK: - Shared fixtures/helpers

private let testSessionUUID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
private let testInstanceUUID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
private let testSecret = Data((0..<32).map { UInt8($0) })
private let testSecret2 = Data((0..<32).map { UInt8(100 + $0) })
private let testSecret3 = Data((0..<32).map { UInt8(150 + $0) })
private let testFingerprint = String(repeating: "ab", count: 32)

private let testParams = SessionParams(
    width: 720,
    height: 1600,
    dpi: 320,
    fps: 30,
    video_codec: "h264",
    video_bitrate_kbps: 3000,
    audio_codec: "aac"
)

private func testStatus(
    grace: Int = 60,
    inactivity: Int = 5
) -> ServerStatus {
    ServerStatus(
        version: "0.1.0",
        tls_fingerprint: testFingerprint,
        udp_port: 40000,
        default_instance_id: testInstanceUUID,
        limits: Limits(
            max_concurrent_sessions: 1,
            session_grace_seconds: grace,
            inactivity_timeout_seconds: inactivity,
            idle_pause_after_seconds: 300,
            idle_stop_after_seconds: 3600,
            max_upload_bytes: 4_294_967_296
        )
    )
}

private func makeProfile() -> ServerProfile {
    ServerProfile(
        id: UUID(uuidString: "33333333-2222-1111-0000-AAAAAAAAAAAA")!,
        name: "Test Server",
        baseURL: URL(string: "https://server.example:8443")!,
        tlsFingerprint: testFingerprint
    )
}

private func makeApp() -> App {
    App(
        instance_id: testInstanceUUID,
        package: "com.example.app",
        label: "Example",
        version_code: 1,
        version_name: "1.0",
        icon_url: "/icon",
        installed_at: Date(timeIntervalSince1970: 0)
    )
}

private func makeCreated(
    id: UUID = testSessionUUID,
    secret: Data = testSecret,
    state: SessionState = .preparing,
    params: SessionParams? = nil
) -> SessionCreated {
    SessionCreated(
        id: id,
        instance_id: testInstanceUUID,
        package: "com.example.app",
        state: state,
        signal_url: "/v1/sessions/\(id.uuidString)/signal",
        udp_port: 40000,
        params: params,
        reason: nil,
        created_at: Date(timeIntervalSince1970: 0),
        secret: secret
    )
}

private func makeSession(
    id: UUID = testSessionUUID,
    state: SessionState,
    reason: String? = nil,
    params: SessionParams? = testParams
) -> Session {
    Session(
        id: id,
        instance_id: testInstanceUUID,
        package: "com.example.app",
        state: state,
        signal_url: "/v1/sessions/\(id.uuidString)/signal",
        udp_port: 40000,
        params: params,
        reason: reason,
        created_at: Date(timeIntervalSince1970: 0)
    )
}

private struct Harness {
    let coordinator: SessionCoordinator
    let api: FakeAPI
    let signals: FakeSignalFactory
    let udp: FakeDatagramFactory
    let clock: TestClock
    let profile: ServerProfile
    let app: App
    let status: ServerStatus

    func makeAccept(clientNonce: Data, serverNonce: Data = Data(repeating: 0xAA, count: 16)) -> Data {
        let sid = SessionID(uuid: testSessionUUID)
        let message = Data(Handshake.acceptInfo.utf8) + sid.bytes + clientNonce + serverNonce
        let mac = Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: testSecret)))
        var payload = Data([HandshakeType.accept.rawValue])
        payload.append(serverNonce)
        payload.append(mac)
        let header = DatagramHeader(
            channel: .handshake,
            flags: 0,
            sessionID: sid,
            seq: 0,
            payloadLength: UInt16(payload.count)
        )
        var datagram = header.encoded()
        datagram.append(payload)
        return datagram
    }

    func makeAccept(
        clientNonce: Data,
        serverNonce: Data,
        secret: Data,
        sessionID: UUID = testSessionUUID
    ) -> Data {
        let sid = SessionID(uuid: sessionID)
        let message = Data(Handshake.acceptInfo.utf8) + sid.bytes + clientNonce + serverNonce
        let mac = Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: secret)))
        var payload = Data([HandshakeType.accept.rawValue])
        payload.append(serverNonce)
        payload.append(mac)
        let header = DatagramHeader(
            channel: .handshake,
            flags: 0,
            sessionID: sid,
            seq: 0,
            payloadLength: UInt16(payload.count)
        )
        var datagram = header.encoded()
        datagram.append(payload)
        return datagram
    }

    func lastTransport() throws -> FakeDatagramTransport {
        try #require(udp.transports.last)
    }

    func helloNonces(on transport: FakeDatagramTransport) throws -> [Data] {
        var nonces: [Data] = []
        for datagram in transport.sent {
            guard let header = try? DatagramHeader(decoding: datagram), header.channel == .handshake else { continue }
            let bytes = [UInt8](datagram)
            guard bytes.count >= UDPConstants.headerSize + UDPConstants.handshakePayloadSize,
                  bytes[UDPConstants.headerSize] == HandshakeType.hello.rawValue
            else { continue }
            nonces.append(Data(bytes[(UDPConstants.headerSize + 1)..<(UDPConstants.headerSize + 17)]))
        }
        return nonces
    }

    func lastHelloNonce(on transport: FakeDatagramTransport) throws -> Data {
        try #require(try helloNonces(on: transport).last)
    }

    func decryptSent(
        channel: Channel,
        key: SymmetricKey,
        on transport: FakeDatagramTransport,
        from index: Int = 0
    ) throws -> [(header: DatagramHeader, plaintext: Data)] {
        var result: [(header: DatagramHeader, plaintext: Data)] = []
        for datagram in transport.sent.dropFirst(index) {
            guard let header = try? DatagramHeader(decoding: datagram), header.channel == channel else { continue }
            let opened = try PacketCipher.open(datagram, key: key)
            result.append(opened)
        }
        return result
    }

    func openToPreparing() async throws {
        api.createResults.append(.success(makeCreated()))
        await coordinator.open(app: app)
        await coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 0)
    }

    @discardableResult
    func reachActive(
        now: TimeInterval = 0,
        serverNonce: Data = Data(repeating: 0xAA, count: 16)
    ) async throws -> (keys: SessionKeys, transport: FakeDatagramTransport, nonce: Data) {
        api.createResults.append(.success(makeCreated()))
        await coordinator.open(app: app)
        await coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: now)
        let transport = try lastTransport()
        let nonce = try lastHelloNonce(on: transport)
        let accept = makeAccept(clientNonce: nonce, serverNonce: serverNonce)
        await coordinator.handleDatagram(accept, now: now)
        let keys = try SessionKeys.derive(secret: testSecret, clientNonce: nonce, serverNonce: serverNonce)
        return (keys, transport, nonce)
    }
}

private func makeHarness(
    automaticRuntime: Bool = false,
    status: ServerStatus = testStatus(),
    secret: Data = testSecret
) -> Harness {
    let api = FakeAPI()
    let signals = FakeSignalFactory()
    let udp = FakeDatagramFactory()
    let clock = TestClock(0)
    let profile = makeProfile()
    let coordinator = SessionCoordinator(
        profile: profile,
        token: "token",
        api: api,
        signalFactory: signals,
        datagramFactory: udp,
        clock: clock,
        cachedStatus: status,
        automaticRuntime: automaticRuntime
    )
    _ = secret
    return Harness(
        coordinator: coordinator,
        api: api,
        signals: signals,
        udp: udp,
        clock: clock,
        profile: profile,
        app: makeApp(),
        status: status
    )
}

private func videoShard(
    frameID: UInt32,
    ptsMicros: Int64 = 1_000_000,
    keyframe: Bool = true,
    config: Bool = false,
    groupID: UInt16 = 0,
    shardIndex: UInt16 = 0,
    k: UInt16,
    r: UInt16 = 0,
    frameSize: UInt32,
    bytes: Data
) -> VideoShard {
    var padded = Data(count: UDPConstants.videoShardSize)
    let prefix = bytes.prefix(UDPConstants.videoShardSize)
    padded.replaceSubrange(0..<prefix.count, with: prefix)
    return VideoShard(
        frameID: frameID,
        ptsMicros: ptsMicros,
        keyframe: keyframe,
        config: config,
        parity: shardIndex >= k,
        groupID: groupID,
        shardIndex: shardIndex,
        groupDataShards: k,
        groupParityShards: r,
        frameSize: frameSize,
        data: padded
    )
}

private func seal(
    channel: Channel,
    seq: UInt64,
    plaintext: Data,
    key: SymmetricKey
) throws -> Data {
    try PacketCipher.seal(
        channel: channel,
        flags: 0,
        sessionID: SessionID(uuid: testSessionUUID),
        seq: seq,
        plaintext: plaintext,
        key: key
    )
}

private func getPhase(_ coordinator: SessionCoordinator) async -> SessionPhase {
    await coordinator.phase
}

// MARK: - Tests

@Suite("SessionCoordinator")
struct SessionCoordinatorTests {
    @Test func prepareToActiveHandshakeAndPhaseStream() async throws {
        let h = makeHarness()
        var phaseIterator = h.coordinator.phaseStream.makeAsyncIterator()

        h.api.createResults.append(.success(makeCreated()))
        await h.coordinator.open(app: h.app)

        #expect(await getPhase(h.coordinator) == .preparing)
        #expect(h.signals.channels.count == 1)
        #expect(h.signals.channels[0].connectCalls == 1)
        #expect(h.signals.requestedSessionIDs == [testSessionUUID])
        #expect(h.signals.requestedURLs.first?.absoluteString == "https://server.example:8443/v1/sessions/\(testSessionUUID.uuidString)/signal")
        #expect(await h.coordinator.sessionSecretForTesting == testSecret)

        await h.coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 0)
        #expect(await getPhase(h.coordinator) == .connectingMedia)
        #expect(h.udp.endpoints.count == 1)
        #expect(h.udp.endpoints[0].host == "server.example")
        #expect(h.udp.endpoints[0].port == 40000)

        let transport = try h.lastTransport()
        let nonce = try h.lastHelloNonce(on: transport)
        #expect(nonce.count == 16)

        let accept = h.makeAccept(clientNonce: nonce)
        await h.coordinator.handleDatagram(accept, now: 0)
        #expect(await getPhase(h.coordinator) == .active(testParams))
        #expect(await h.coordinator.hasStoredSessionSecret)

        let first = await phaseIterator.next()
        let second = await phaseIterator.next()
        let third = await phaseIterator.next()
        let fourth = await phaseIterator.next()
        #expect(first == .creating)
        #expect(second == .preparing)
        #expect(third == .connectingMedia)
        #expect(fourth == .active(testParams))
    }

    @Test func freshHelloNoncesAndStaleAcceptIgnored() async throws {
        let h = makeHarness()
        h.api.createResults.append(.success(makeCreated()))
        await h.coordinator.open(app: h.app)
        await h.coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 0)

        let transport = try h.lastTransport()
        let firstNonce = try h.lastHelloNonce(on: transport)

        await h.coordinator.handleTick(now: 1.0)
        let nonces = try h.helloNonces(on: transport)
        #expect(nonces.count == 2)
        #expect(nonces[0] == firstNonce)
        #expect(nonces[1] != nonces[0])

        let staleAccept = h.makeAccept(clientNonce: nonces[0])
        await h.coordinator.handleDatagram(staleAccept, now: 1.0)
        #expect(await getPhase(h.coordinator) == .connectingMedia)

        let currentAccept = h.makeAccept(clientNonce: nonces[1])
        await h.coordinator.handleDatagram(currentAccept, now: 1.0)
        #expect(await getPhase(h.coordinator) == .active(testParams))
    }

    @Test func acceptResetsAssemblerStatsAndInputDelivery() async throws {
        let h = makeHarness()
        let initial = try await h.reachActive(now: 0)
        let keys = initial.keys
        let transport = initial.transport

        // Deliver frame 1 in the first epoch.
        let shard1 = videoShard(frameID: 1, k: 1, frameSize: 4, bytes: Data([1, 2, 3, 4]))
        let frame1 = try seal(channel: .video, seq: 1, plaintext: try shard1.encoded(), key: keys.s2cVideo)
        await h.coordinator.handleDatagram(frame1, now: 0)
        var videoIterator = h.coordinator.videoFrames.makeAsyncIterator()
        let firstFrame = try #require(await videoIterator.next())
        #expect(firstFrame.frameID == 1)
        #expect(firstFrame.data == Data([1, 2, 3, 4]))

        // Register an active pointer so handleNewPeer emits a TOUCH_CANCEL.
        h.clock.set(0)
        await h.coordinator.touch(kind: .touchDown, pointerID: 0, x: 10, y: 20, pressure: 30)
        let firstInput = try h.decryptSent(channel: .input, key: keys.c2sInput, on: transport)
        let downEvent = try InputEvent(decoding: firstInput[0].plaintext)
        #expect(downEvent.kind == .touchDown)
        #expect(downEvent.inputID == 1)

        // Watchdog restarts the handshake with a fresh HELLO.
        h.clock.set(6)
        await h.coordinator.handleTick(now: 6)
        #expect(await getPhase(h.coordinator) == .reconnecting(attempt: 1))
        let secondNonce = try h.lastHelloNonce(on: transport)
        #expect(secondNonce != initial.nonce)

        let sentBeforeSecondAccept = transport.sent.count
        let accept2 = h.makeAccept(clientNonce: secondNonce)
        await h.coordinator.handleDatagram(accept2, now: 6)
        #expect(await getPhase(h.coordinator) == .active(testParams))

        // A new ACCEPT lets frame_id restart at 1.
        let keys2 = try SessionKeys.derive(
            secret: testSecret,
            clientNonce: secondNonce,
            serverNonce: Data(repeating: 0xAA, count: 16)
        )
        let shardAgain = videoShard(frameID: 1, k: 1, frameSize: 3, bytes: Data([9, 8, 7]))
        let frameAgain = try seal(channel: .video, seq: 1, plaintext: try shardAgain.encoded(), key: keys2.s2cVideo)
        await h.coordinator.handleDatagram(frameAgain, now: 6)
        let secondFrame = try #require(await videoIterator.next())
        #expect(secondFrame.frameID == 1)
        #expect(secondFrame.data == Data([9, 8, 7]))

        // InputDelivery emitted a fresh TOUCH_CANCEL with a new input_id.
        let allInputs = try h.decryptSent(
            channel: .input,
            key: keys2.c2sInput,
            on: transport,
            from: sentBeforeSecondAccept
        )
        let cancelEvent = try InputEvent(decoding: allInputs.last!.plaintext)
        #expect(cancelEvent.kind == .touchCancel)
        #expect(cancelEvent.pointerID == 0)
        #expect(cancelEvent.inputID == 2)
    }

    @Test func suspendResumeWithInitialSuspendedSendsHelloAndBecomesActive() async throws {
        let h = makeHarness()
        let initial = try await h.reachActive(now: 0)

        await h.coordinator.suspendForBackground()
        #expect(await getPhase(h.coordinator) == .suspended(reason: "client_suspend"))
        #expect(h.signals.channels[0].sent == [.suspend])
        #expect(initial.transport.cancelCalls >= 1)
        #expect(await h.coordinator.sessionSecretForTesting == testSecret)

        await h.coordinator.handleSignalEvent(.disconnected, now: 0)
        h.clock.set(0.2)
        await h.coordinator.resumeFromBackground()

        #expect(h.signals.channels.count == 2)
        #expect(h.signals.channels[1].connectCalls == 1)
        #expect(await getPhase(h.coordinator) == .connectingMedia)

        let transport2 = try h.lastTransport()
        let resumedNonce = try h.lastHelloNonce(on: transport2)
        #expect(resumedNonce != initial.nonce)

        // WSS initial state suspended must not park the handshake.
        await h.coordinator.handleSignalEvent(.state(.suspended, nil, reason: nil), now: 0.2)
        #expect(await getPhase(h.coordinator) == .connectingMedia)
        #expect(try h.helloNonces(on: transport2).count == 1)

        let accept = h.makeAccept(clientNonce: resumedNonce)
        await h.coordinator.handleDatagram(accept, now: 0.2)
        #expect(await getPhase(h.coordinator) == .connectingMedia)

        await h.coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 0.2)
        #expect(await getPhase(h.coordinator) == .active(testParams))
        #expect(h.signals.channels[1].sent == [])
    }

    @Test func resumeReplacesStaleOpenSignalSocketAndBecomesActive() async throws {
        let h = makeHarness()
        let initial = try await h.reachActive(now: 0)

        await h.coordinator.suspendForBackground()
        #expect(await getPhase(h.coordinator) == .suspended(reason: "client_suspend"))

        // Simulate iOS killing the backgrounded WebSocket without a
        // `disconnected` event: the old channel still reports open.
        h.clock.set(0.2)
        await h.coordinator.resumeFromBackground()

        #expect(h.signals.channels.count == 2)
        #expect(h.signals.channels[0].disconnectCalls >= 1)
        #expect(h.signals.channels[1].connectCalls == 1)
        #expect(await getPhase(h.coordinator) == .connectingMedia)

        let transport2 = try h.lastTransport()
        let resumedNonce = try h.lastHelloNonce(on: transport2)
        #expect(resumedNonce != initial.nonce)

        let accept = h.makeAccept(clientNonce: resumedNonce)
        await h.coordinator.handleDatagram(accept, now: 0.2)
        await h.coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 0.2)
        #expect(await getPhase(h.coordinator) == .active(testParams))
        #expect(h.signals.channels[1].sent == [])
    }

    @Test func backgroundSuspendOnlyWhenServerConfirmedActiveOrSuspended() async throws {
        // preparing: never sends suspend
        let preparingHarness = makeHarness()
        preparingHarness.api.createResults.append(.success(makeCreated()))
        await preparingHarness.coordinator.open(app: preparingHarness.app)
        await preparingHarness.coordinator.suspendForBackground()
        #expect(preparingHarness.signals.channels[0].sent.isEmpty)
        #expect(await getPhase(preparingHarness.coordinator) == .preparing)

        // connectingMedia: never sends suspend
        let connectingHarness = makeHarness()
        connectingHarness.api.createResults.append(.success(makeCreated()))
        await connectingHarness.coordinator.open(app: connectingHarness.app)
        await connectingHarness.coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 0)
        #expect(await getPhase(connectingHarness.coordinator) == .connectingMedia)
        await connectingHarness.coordinator.suspendForBackground()
        #expect(connectingHarness.signals.channels[0].sent.isEmpty)
        #expect(connectingHarness.udp.transports.first?.cancelCalls == 1)

        // active: sends suspend once, stops media, keeps secret
        let activeHarness = makeHarness()
        let active = try await activeHarness.reachActive(now: 0)
        await activeHarness.coordinator.suspendForBackground()
        #expect(activeHarness.signals.channels[0].sent == [.suspend])
        #expect(await getPhase(activeHarness.coordinator) == .suspended(reason: "client_suspend"))
        #expect(activeHarness.udp.transports.last?.cancelCalls == 1)
        #expect(await activeHarness.coordinator.sessionSecretForTesting == testSecret)
        _ = active
    }

    @Test func watchdogTriggersReconnectingAndFreshHello() async throws {
        let h = makeHarness()
        let active = try await h.reachActive(now: 0)
        let transport = active.transport
        let beforeCount = try h.helloNonces(on: transport).count

        // No UDP datagrams arrive for the default 5 s inactivity timeout.
        await h.coordinator.handleTick(now: 4.9)
        #expect(await getPhase(h.coordinator) == .active(testParams))

        await h.coordinator.handleTick(now: 5.0)
        #expect(await getPhase(h.coordinator) == .reconnecting(attempt: 1))
        let after = try h.helloNonces(on: transport)
        #expect(after.count == beforeCount + 1)
        #expect(after.last != active.nonce)
    }

    @Test func helloTimeoutRestartsHandshakeWithFreshNonce() async throws {
        let h = makeHarness()
        h.api.createResults.append(.success(makeCreated()))
        await h.coordinator.open(app: h.app)
        await h.coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 0)
        let transport = try h.lastTransport()
        let firstNonce = try h.lastHelloNonce(on: transport)

        await h.coordinator.handleTick(now: 1.0)
        let nonces = try h.helloNonces(on: transport)
        #expect(nonces.count == 2)

        // 5 s without any valid ACCEPT restarts the handshake with a new nonce.
        await h.coordinator.handleTick(now: 5.1)
        let afterTimeout = try h.helloNonces(on: transport)
        #expect(afterTimeout.count == 3)
        #expect(afterTimeout.last != nonces.last)
        #expect(afterTimeout.last != firstNonce)

        let accept = h.makeAccept(clientNonce: afterTimeout.last!)
        await h.coordinator.handleDatagram(accept, now: 5.2)
        #expect(await getPhase(h.coordinator) == .active(testParams))
    }

    @Test func wssReconnectBackoff() async throws {
        let h = makeHarness()
        _ = try await h.reachActive(now: 0)
        let firstChannel = try #require(h.signals.channels.first)

        await h.coordinator.handleSignalEvent(.disconnected, now: 0)
        #expect(await getPhase(h.coordinator) == .reconnecting(attempt: 1))
        #expect(h.signals.channels.count == 1)

        // First reconnect after 0.5 s.
        await h.coordinator.handleTick(now: 0.25)
        #expect(h.signals.channels.count == 1)
        await h.coordinator.handleTick(now: 0.5)
        #expect(h.signals.channels.count == 2)
        #expect(h.signals.channels[1].connectCalls == 1)
        _ = firstChannel

        // Lose the new socket; first reconnect attempt fails => next after 1 s.
        await h.coordinator.handleSignalEvent(.disconnected, now: 1.0)
        #expect(await getPhase(h.coordinator) == .reconnecting(attempt: 1))
        h.signals.failurePlan.append(1)
        await h.coordinator.handleTick(now: 1.5)
        #expect(h.signals.channels.count == 3)
        #expect(await getPhase(h.coordinator) == .reconnecting(attempt: 2))

        await h.coordinator.handleTick(now: 2.4)
        #expect(h.signals.channels.count == 3)
        await h.coordinator.handleTick(now: 2.5)
        #expect(h.signals.channels.count == 4)
        #expect(h.signals.channels[3].connectCalls == 1)

        // A successful reconnect resets the backoff on the next loss.
        await h.coordinator.handleSignalEvent(.disconnected, now: 3.0)
        #expect(await getPhase(h.coordinator) == .reconnecting(attempt: 1))
        await h.coordinator.handleTick(now: 3.5)
        #expect(h.signals.channels.count == 5)
    }

    @Test func serverClosedIsAuthoritativeAndZeroizesSecret() async throws {
        let h = makeHarness()
        _ = try await h.reachActive(now: 0)
        let channel = try #require(h.signals.channels.first)
        let transport = try h.lastTransport()

        await h.coordinator.handleSignalEvent(.state(.closed, nil, reason: nil), now: 0)
        #expect(await getPhase(h.coordinator) == .closed(reason: nil))
        #expect(await h.coordinator.sessionSecretForTesting == nil)
        #expect(!(await h.coordinator.hasStoredSessionSecret))
        #expect(channel.disconnectCalls >= 1)
        #expect(transport.cancelCalls >= 1)
        #expect(h.api.deleteCalls.isEmpty)

        // Later state events cannot resurrect a closed session.
        await h.coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 1)
        #expect(await getPhase(h.coordinator) == .closed(reason: nil))
    }

    @Test func closeDeletesSessionAndClosesOn204And404() async throws {
        let h = makeHarness()
        _ = try await h.reachActive(now: 0)
        let transport = try h.lastTransport()

        await h.coordinator.close()
        #expect(h.api.deleteCalls == [testSessionUUID])
        #expect(await getPhase(h.coordinator) == .closed(reason: "closed_by_client"))
        #expect(await h.coordinator.sessionSecretForTesting == nil)
        #expect(transport.cancelCalls >= 1)

        let h404 = makeHarness()
        _ = try await h404.reachActive(now: 0)
        h404.api.deleteErrors[testSessionUUID] = .server(
            status: 404,
            code: "not_found",
            message: "not found",
            details: nil
        )
        await h404.coordinator.close()
        #expect(h404.api.deleteCalls == [testSessionUUID])
        #expect(await getPhase(h404.coordinator) == .closed(reason: "closed_by_client"))
    }

    @Test func sessionAlreadyExistsResumesRetainedSecret() async throws {
        let h = makeHarness()
        _ = try await h.reachActive(now: 0)
        let firstChannel = try #require(h.signals.channels.first)

        let details: JSONValue = .object(["session_id": .string(testSessionUUID.uuidString)])
        h.api.createResults.append(
            .failure(.server(status: 409, code: "session_already_exists", message: "already exists", details: details))
        )
        h.api.sessionResults[testSessionUUID] = .success(makeSession(state: .suspended))

        await h.coordinator.open(app: h.app)

        #expect(h.api.sessionCalls == [testSessionUUID])
        #expect(h.api.deleteCalls.isEmpty)
        #expect(await getPhase(h.coordinator) == .preparing)
        #expect(await h.coordinator.sessionSecretForTesting == testSecret)
        #expect(h.signals.channels.count == 2)
        #expect(firstChannel.disconnectCalls >= 1)

        // Initial WSS state suspended triggers resumption HELLO immediately.
        await h.coordinator.handleSignalEvent(.state(.suspended, nil, reason: nil), now: 0)
        #expect(await getPhase(h.coordinator) == .connectingMedia)
        let transport = try h.lastTransport()
        #expect(try h.helloNonces(on: transport).count == 1)
        let nonce = try h.lastHelloNonce(on: transport)
        await h.coordinator.handleDatagram(h.makeAccept(clientNonce: nonce), now: 0)
        #expect(await getPhase(h.coordinator) == .connectingMedia)
        await h.coordinator.handleSignalEvent(.state(.active, testParams, reason: nil), now: 0)
        #expect(await getPhase(h.coordinator) == .active(testParams))
    }

    @Test func sessionAlreadyExistsDeletesAndRetriesOnceThenFails() async throws {
        let h = makeHarness()
        let details: JSONValue = .object(["session_id": .string(testSessionUUID.uuidString)])
        h.api.createResults.append(
            .failure(.server(status: 409, code: "session_already_exists", message: "already exists", details: details))
        )
        h.api.sessionResults[testSessionUUID] = .success(makeSession(state: .active))
        h.api.createResults.append(.success(makeCreated(id: UUID(), secret: testSecret2)))

        await h.coordinator.open(app: h.app)

        #expect(h.api.sessionCalls == [testSessionUUID])
        #expect(h.api.deleteCalls == [testSessionUUID])
        #expect(h.api.createCalls.count == 2)
        #expect(await getPhase(h.coordinator) == .preparing)
        #expect(await h.coordinator.sessionSecretForTesting == testSecret2)

        // Second 409 after DELETE fails terminally.
        let h2 = makeHarness()
        h2.api.createResults.append(
            .failure(.server(status: 409, code: "session_already_exists", message: "already exists", details: details))
        )
        h2.api.sessionResults[testSessionUUID] = .success(makeSession(state: .active))
        h2.api.createResults.append(
            .failure(.server(status: 409, code: "session_already_exists", message: "still exists", details: details))
        )
        await h2.coordinator.open(app: h2.app)
        #expect(await getPhase(h2.coordinator) == .failed(code: "session_already_exists", message: "still exists"))
        #expect(h2.api.createCalls.count == 2)
        #expect(await h2.coordinator.sessionSecretForTesting == nil)
    }

    @Test func reopenSessionUpToTwoThenTerminalFailure() async throws {
        let h = makeHarness()
        let initial = try await h.reachActive(now: 0)
        _ = initial

        let id2 = UUID(uuidString: "BBBBBBBB-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let id3 = UUID(uuidString: "CCCCCCCC-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        h.api.createResults.append(.success(makeCreated(id: id2, secret: testSecret2)))
        h.api.createResults.append(.success(makeCreated(id: id3, secret: testSecret3)))

        await h.coordinator.reopenSession()
        #expect(h.api.deleteCalls == [testSessionUUID])
        #expect(h.api.createCalls.count == 2)
        #expect(await getPhase(h.coordinator) == .preparing)
        #expect(await h.coordinator.sessionSecretForTesting == testSecret2)

        await h.coordinator.reopenSession()
        #expect(h.api.deleteCalls == [testSessionUUID, id2])
        #expect(h.api.createCalls.count == 3)
        #expect(await getPhase(h.coordinator) == .preparing)
        #expect(await h.coordinator.sessionSecretForTesting == testSecret3)

        await h.coordinator.reopenSession()
        #expect(await getPhase(h.coordinator) == .failed(code: "video_config_missing", message: "Missing video config"))
        #expect(h.api.createCalls.count == 3)
        #expect(h.api.deleteCalls.count == 2)
        #expect(await h.coordinator.sessionSecretForTesting == nil)
    }

    @Test func inputPassThroughRetriesAndEncodedSendAckAndRtt() async throws {
        let h = makeHarness()
        let active = try await h.reachActive(now: 0)
        let keys = active.keys
        let transport = active.transport
        h.clock.set(0)

        await h.coordinator.touch(kind: .touchDown, pointerID: 1, x: 100, y: 200, pressure: 300)
        var inputs = try h.decryptSent(channel: .input, key: keys.c2sInput, on: transport)
        #expect(inputs.count == 1)
        let firstEvent = try InputEvent(decoding: inputs[0].plaintext)
        #expect(firstEvent.inputID == 1)
        #expect(firstEvent.kind == .touchDown)
        #expect(firstEvent.pointerID == 1)
        #expect(firstEvent.xNorm == 100)
        #expect(firstEvent.yNorm == 200)
        #expect(firstEvent.pressure == 300)

        // Retry after 30 ms reuses same input_id/payload with a new outer seq.
        await h.coordinator.handleTick(now: 0.03)
        inputs = try h.decryptSent(channel: .input, key: keys.c2sInput, on: transport)
        #expect(inputs.count == 2)
        #expect(try InputEvent(decoding: inputs[1].plaintext) == firstEvent)
        #expect(inputs[1].header.seq > inputs[0].header.seq)

        // INPUT_ACK via s2c feedback stops retries and records RTT.
        let ackPlaintext = try FeedbackMessage(kind: .inputAck, inputID: 1).encoded()
        let ackDatagram = try seal(channel: .feedback, seq: 1, plaintext: ackPlaintext, key: keys.s2cFeedback)
        await h.coordinator.handleDatagram(ackDatagram, now: 0.04)

        await h.coordinator.handleTick(now: 0.06)
        #expect(try h.decryptSent(channel: .input, key: keys.c2sInput, on: transport).count == 2)

        // The next STATS reports the measured input RTT.
        await h.coordinator.handleTick(now: 0.5)
        let feedbacks = try h.decryptSent(channel: .feedback, key: keys.c2sFeedback, on: transport)
        let statsMessage = try #require(feedbacks.first { (try? FeedbackMessage(decoding: $0.plaintext).kind) == .stats })
        let decodedStats = try FeedbackMessage(decoding: statsMessage.plaintext)
        #expect(decodedStats.rttUS == 40_000)
    }

    @Test func keepaliveAndStatsTimersAndStatsStream() async throws {
        let h = makeHarness()
        let active = try await h.reachActive(now: 0)
        let keys = active.keys
        let transport = active.transport
        var statsIterator = h.coordinator.statsStream.makeAsyncIterator()

        h.clock.set(0)
        await h.coordinator.recordDecode(micros: 1000)
        await h.coordinator.recordPresentedFrame()

        await h.coordinator.handleTick(now: 0.5)
        let snapshot = try #require(await statsIterator.next())
        #expect(snapshot.decodeUS == 1000)
        #expect(snapshot.fpsX100 == 100)
        #expect(snapshot.lossPermille == 0)

        var feedbacks = try h.decryptSent(channel: .feedback, key: keys.c2sFeedback, on: transport)
        var messages = try feedbacks.map { try FeedbackMessage(decoding: $0.plaintext) }
        #expect(messages.map(\.kind) == [.stats])
        #expect(messages[0].decodeUS == 1000)
        #expect(messages[0].fpsX100 == 100)

        // At 1.0 s both KEEPALIVE and STATS are due.
        await h.coordinator.handleTick(now: 1.0)
        feedbacks = try h.decryptSent(channel: .feedback, key: keys.c2sFeedback, on: transport)
        messages = try feedbacks.map { try FeedbackMessage(decoding: $0.plaintext) }
        #expect(messages.map(\.kind) == [.stats, .keepalive, .stats])
    }

    @Test func videoFramesNackAndPliHandling() async throws {
        let h = makeHarness()
        let active = try await h.reachActive(now: 0)
        let keys = active.keys
        let transport = active.transport
        var videoIterator = h.coordinator.videoFrames.makeAsyncIterator()

        // Complete single-shard keyframe.
        let completeShard = videoShard(frameID: 1, keyframe: true, k: 1, frameSize: 4, bytes: Data([1, 2, 3, 4]))
        let completeDatagram = try seal(
            channel: .video,
            seq: 1,
            plaintext: try completeShard.encoded(),
            key: keys.s2cVideo
        )
        await h.coordinator.handleDatagram(completeDatagram, now: 0)
        let frame = try #require(await videoIterator.next())
        #expect(frame.frameID == 1)
        #expect(frame.keyframe)
        #expect(frame.data == Data([1, 2, 3, 4]))

        // Incomplete frame: 2 data shards expected, only shard 0 received.
        let partial = videoShard(frameID: 2, keyframe: false, k: 2, r: 0, frameSize: 1500, bytes: Data(repeating: 7, count: 1024))
        let partialDatagram = try seal(
            channel: .video,
            seq: 2,
            plaintext: try partial.encoded(),
            key: keys.s2cVideo
        )
        await h.coordinator.handleDatagram(partialDatagram, now: 0)

        await h.coordinator.handleTick(now: 0.05)
        await h.coordinator.handleTick(now: 0.10)
        await h.coordinator.handleTick(now: 0.15)

        let feedbacks = try h.decryptSent(channel: .feedback, key: keys.c2sFeedback, on: transport)
        let messages = try feedbacks.map { try FeedbackMessage(decoding: $0.plaintext) }
        #expect(messages.count == 3)
        #expect(messages[0].kind == .nack)
        #expect(messages[0].frameID == 2)
        #expect(messages[0].nacks == [NackEntry(groupID: 0, shardIndex: 1)])
        #expect(messages[1].kind == .nack)
        #expect(messages[1].frameID == 2)
        #expect(messages[2].kind == .pli)
        #expect(messages[2].frameID == 2)

        // Public requestKeyframe sends PLI(0).
        await h.coordinator.requestKeyframe()
        let afterPli = try h.decryptSent(channel: .feedback, key: keys.c2sFeedback, on: transport)
        let lastMessage = try FeedbackMessage(decoding: afterPli.last!.plaintext)
        #expect(lastMessage.kind == .pli)
        #expect(lastMessage.frameID == 0)

        // Loss tracking recorded the missing shard into STATS.
        await h.coordinator.handleTick(now: 0.5)
        let afterStats = try h.decryptSent(channel: .feedback, key: keys.c2sFeedback, on: transport)
        let stats = try FeedbackMessage(decoding: afterStats.last!.plaintext)
        #expect(stats.kind == .stats)
        #expect(stats.lossPermille == 333)
    }

    @Test func unknownSignalEventAndWssErrorDoNotCloseSession() async throws {
        let h = makeHarness()
        _ = try await h.reachActive(now: 0)

        await h.coordinator.handleSignalEvent(.error(code: "invalid_state", message: "bad state"), now: 0)
        #expect(await h.coordinator.lastSignalError == nil)
        await h.coordinator.handleSignalEvent(.error(code: "other_error", message: "boom"), now: 0)
        #expect(await h.coordinator.lastSignalError == SessionCoordinatorSignalError(code: "other_error", message: "boom"))
        #expect(await getPhase(h.coordinator) == .active(testParams))
    }

    @Test func foregroundResyncOutsideGraceQueriesServerAndHonorsClosedReason() async throws {
        let h = makeHarness(status: testStatus(grace: 10, inactivity: 5))
        _ = try await h.reachActive(now: 0)
        h.clock.set(0)
        await h.coordinator.suspendForBackground()
        #expect(await getPhase(h.coordinator) == .suspended(reason: "client_suspend"))

        // 11 seconds after suspension => outside local conservative grace.
        h.clock.set(11)
        h.api.sessionResults[testSessionUUID] = .success(makeSession(state: .closed, reason: "grace_expired"))
        await h.coordinator.resumeFromBackground()

        #expect(h.api.sessionCalls == [testSessionUUID])
        #expect(await getPhase(h.coordinator) == .closed(reason: "grace_expired"))
        #expect(await h.coordinator.sessionSecretForTesting == nil)
    }
}
