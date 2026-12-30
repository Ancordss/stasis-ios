import CryptoKit
import Foundation
import StasisProtocol

public enum SessionPhase: Equatable, Sendable {
    case idle
    case creating
    case preparing
    case connectingMedia
    case active(SessionParams)
    case suspended(reason: String?)
    case reconnecting(attempt: Int)
    case closed(reason: String?)
    case failed(code: String, message: String)
}

/// Owns the control-plane state machine for one App Session: REST session
/// lifecycle, WSS signaling, UDP handshake/crypto/timers, feedback, and input
/// transport. It does not create decoders or renderers.
public actor SessionCoordinator {
    // MARK: Public streams and observable state

    public nonisolated let phaseStream: AsyncStream<SessionPhase>
    public nonisolated let videoFrames: AsyncStream<EncodedFrame>
    public nonisolated let audioPackets: AsyncStream<AudioPacket>
    public nonisolated let statsStream: AsyncStream<StatsSnapshot>

    public private(set) var phase: SessionPhase = .idle
    public private(set) var lastSignalError: SessionCoordinatorSignalError?

    // MARK: Dependencies

    private let profile: ServerProfile
    private let api: any SessionCoordinatorAPI
    private let signalFactory: any SessionCoordinatorSignalFactory
    private let datagramFactory: any SessionCoordinatorDatagramFactory
    private let clock: any SessionCoordinatorClock
    private let inputDelivery: InputDelivery
    private let statsCollector: StatsCollector
    private var assembler: VideoFrameAssembler
    private let cachedStatus: ServerStatus?
    private let automaticRuntime: Bool
    private let nonceGenerator: @Sendable () -> Data

    private nonisolated let phaseContinuation: AsyncStream<SessionPhase>.Continuation
    private nonisolated let videoContinuation: AsyncStream<EncodedFrame>.Continuation
    private nonisolated let audioContinuation: AsyncStream<AudioPacket>.Continuation
    private nonisolated let statsContinuation: AsyncStream<StatsSnapshot>.Continuation

    // MARK: Session identity

    private var currentApp: App?
    private var sessionID: UUID?
    private var sessionIDBytes: SessionID?
    private var sessionSecret: Data?
    private var signalURL: URL?
    private var udpPort: UInt16?
    private var udpHost: String?
    private var sessionParams: SessionParams?

    // MARK: Connection state

    private var signalChannel: (any SignalChannel)?
    private var signalConsumerTask: Task<Void, Never>?
    private var signalOpen = false
    private var connectGeneration: UInt64 = 0

    private var datagramTransport: (any DatagramTransport)?
    private var datagramConsumerTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?

    private var serverConfirmedState: SessionState?
    private var isBackgrounded = false
    private var resumeInProgress = false
    private var pendingResumeOnOpen = false
    private var suspendedAt: TimeInterval?

    // MARK: Handshake / crypto / timers

    private var keys: SessionKeys?
    private var nextC2SInputSeq: UInt64 = 0
    private var nextC2SFeedbackSeq: UInt64 = 0
    private var replayVideo = ReplayWindow()
    private var replayAudio = ReplayWindow()
    private var replayFeedback = ReplayWindow()

    private var accepted = false
    private var handshakeActive = false
    private var awaitingAccept = false
    private var lastClientNonce: Data?
    private var handshakeStartedAt: TimeInterval?
    private var nextHelloAt: TimeInterval?
    private var consecutiveAuthFailures = 0
    private var awaitingKeyframe = false

    private var lastValidDatagramAt: TimeInterval?
    private var nextKeepaliveAt: TimeInterval?
    private var nextStatsAt: TimeInterval?

    private var reconnectAttempts = 0
    private var nextSignalReconnectAt: TimeInterval?
    private var pingOutstandingSince: TimeInterval?
    private var nextPingAt: TimeInterval?
    private var pingID = 0

    private var reopenAttempts = 0
    private let maxReopenAttempts = 2

    private var inputSentAt: [UInt32: TimeInterval] = [:]
    private var inputSendFailures = 0
    private var feedbackSendFailures = 0

    private struct LossGroupKey: Hashable, Sendable {
        let frameID: UInt32
        let groupID: UInt16
    }

    private struct LossGroup: Sendable {
        var expected: UInt64
        var received: Set<UInt16>
    }

    private var lossGroups: [LossGroupKey: LossGroup] = [:]

    // Timing constants (seconds)
    private static let helloInterval: TimeInterval = 1.0
    private static let handshakeTimeout: TimeInterval = 5.0
    private static let keepaliveInterval: TimeInterval = 1.0
    private static let statsInterval: TimeInterval = 0.5
    private static let wssPingInterval: TimeInterval = 10.0
    private static let pongTimeout: TimeInterval = 5.0
    private static let authFailureThreshold = 3
    private static let reconnectBackoff: [TimeInterval] = [0.5, 1.0, 2.0, 4.0]

    // MARK: Init

    public init(
        profile: ServerProfile,
        token: String,
        api: (any SessionCoordinatorAPI)? = nil,
        signalFactory: (any SessionCoordinatorSignalFactory)? = nil,
        datagramFactory: (any SessionCoordinatorDatagramFactory)? = nil,
        clock: (any SessionCoordinatorClock)? = nil,
        inputDelivery: InputDelivery = InputDelivery(),
        statsCollector: StatsCollector = StatsCollector(),
        assembler: VideoFrameAssembler = VideoFrameAssembler(),
        cachedStatus: ServerStatus? = nil,
        automaticRuntime: Bool = true,
        nonceGenerator: (@Sendable () -> Data)? = nil
    ) {
        self.profile = profile
        self.api = api ?? StasisAPI(profile: profile, token: token)
        self.signalFactory = signalFactory ?? SessionCoordinatorPinnedSignalFactory(profile: profile, token: token)
        self.datagramFactory = datagramFactory ?? SessionCoordinatorUDPFactory()
        self.clock = clock ?? SessionCoordinatorSystemClock()
        self.inputDelivery = inputDelivery
        self.statsCollector = statsCollector
        self.assembler = assembler
        self.cachedStatus = cachedStatus
        self.automaticRuntime = automaticRuntime
        self.nonceGenerator = nonceGenerator ?? {
            var generator = SystemRandomNumberGenerator()
            return Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) })
        }

        var pCont: AsyncStream<SessionPhase>.Continuation!
        self.phaseStream = AsyncStream { pCont = $0 }
        self.phaseContinuation = pCont

        var vCont: AsyncStream<EncodedFrame>.Continuation!
        self.videoFrames = AsyncStream { vCont = $0 }
        self.videoContinuation = vCont

        var aCont: AsyncStream<AudioPacket>.Continuation!
        self.audioPackets = AsyncStream { aCont = $0 }
        self.audioContinuation = aCont

        var sCont: AsyncStream<StatsSnapshot>.Continuation!
        self.statsStream = AsyncStream { sCont = $0 }
        self.statsContinuation = sCont
    }

    // MARK: Test/diagnostic accessors

    /// Internal diagnostic hooks used by deterministic tests.
    internal var sessionSecretForTesting: Data? { sessionSecret }
    internal var sessionIdentifierForTesting: UUID? { sessionID }
    internal var serverConfirmedStateForTesting: SessionState? { serverConfirmedState }
    internal var reopenAttemptsForTesting: Int { reopenAttempts }

    /// Public boolean for UI/tests that only need to know whether a secret is retained.
    public var hasStoredSessionSecret: Bool { sessionSecret != nil }

    // MARK: Public lifecycle

    public func open(app: App) async {
        let now = clock.now()
        reopenAttempts = 0
        currentApp = app
        isBackgrounded = false
        resumeInProgress = false
        pendingResumeOnOpen = false
        suspendedAt = nil
        setPhase(.creating)

        do {
            let created = try await api.createSession(
                instanceID: app.instance_id,
                package: app.package,
                capabilities: .free
            )
            await applyCreatedSession(created, now: clock.now())
        } catch let error as APIError {
            if case .server(let status, let code, let message, let details) = error,
               status == 409,
               code == "session_already_exists" {
                await handleSessionAlreadyExists(details: details, app: app, now: clock.now())
                _ = message
            } else {
                await fail(with: error)
            }
        } catch {
            await fail(code: "error", message: error.localizedDescription)
        }
        _ = now
    }

    public func close() async {
        let id = sessionID
        if let id {
            _ = await deleteSessionBestEffort(id: id)
        }
        closeWithReason("closed_by_client")
    }

    public func suspendForBackground() async {
        let now = clock.now()
        guard !isTerminal else { return }
        isBackgrounded = true

        let confirmed = serverConfirmedState
        var maySendSuspend = false
        switch phase {
        case .active, .suspended, .reconnecting:
            maySendSuspend = true
        default:
            maySendSuspend = false
        }
        if maySendSuspend, signalOpen, confirmed == .active || confirmed == .suspended {
            if let channel = signalChannel {
                try? await channel.send(.suspend)
            }
        }

        let wasActive: Bool
        if case .active = phase { wasActive = true } else { wasActive = false }

        stopMediaRuntimeForSuspend()
        nextPingAt = nil
        pingOutstandingSince = nil
        resumeInProgress = false

        if wasActive {
            suspendedAt = now
            setPhase(.suspended(reason: "client_suspend"))
        } else if case .suspended = phase {
            if suspendedAt == nil { suspendedAt = now }
        }
    }

    /// Foreground resync / automatic resume. Reconnects WSS if needed and
    /// reconciles with the authoritative Server state within the conservative
    /// grace window.
    public func resumeFromBackground() async {
        let now = clock.now()
        isBackgrounded = false
        guard !isTerminal, phase != .creating, phase != .idle else { return }
        if signalOpen {
            nextPingAt = now + Self.wssPingInterval
            pingOutstandingSince = nil
        }

        switch phase {
        case .suspended:
            if serverConfirmedState == .preparing, signalOpen {
                stopMediaRuntimeForSuspend()
                resumeInProgress = false
                setPhase(.preparing)
                return
            }
            if withinGrace(now: now) {
                await beginResumeHandshake(now: now)
            } else {
                await queryServerStateForResync(now: now)
            }
        case .active, .connectingMedia, .reconnecting:
            switch serverConfirmedState {
            case .some(.preparing):
                stopMediaRuntimeForSuspend()
                resumeInProgress = false
                setPhase(.preparing)
                if !signalOpen { _ = await connectSignalAttempt(now: now) }
            case .some(.suspended):
                if withinGrace(now: now) {
                    await beginResumeHandshake(now: now)
                } else {
                    await queryServerStateForResync(now: now)
                }
            case .some(.active):
                await beginResumeHandshake(now: now)
            case .some(.closed):
                closeWithReason(nil)
            case .none:
                await beginResumeHandshake(now: now)
            }
        case .preparing:
            switch serverConfirmedState {
            case .some(.active):
                await beginResumeHandshake(now: now)
            case .some(.suspended):
                if withinGrace(now: now) {
                    await beginResumeHandshake(now: now)
                } else {
                    await queryServerStateForResync(now: now)
                }
            case .some(.closed):
                closeWithReason(nil)
            case .some(.preparing), .none:
                if !signalOpen { _ = await connectSignalAttempt(now: now) }
                setPhase(.preparing)
            }
        case .idle, .creating, .closed, .failed:
            break
        }
    }

    /// Manual resume (UI "Resume" button). Attempts resumption immediately
    /// even outside the conservative local grace estimate; the Server remains
    /// authoritative and may answer with `closed`.
    public func resumeSession() async {
        let now = clock.now()
        guard !isTerminal, sessionSecret != nil, sessionID != nil else { return }
        isBackgrounded = false
        if case .suspended = phase {
            if serverConfirmedState == .preparing, signalOpen {
                stopMediaRuntimeForSuspend()
                resumeInProgress = false
                setPhase(.preparing)
                return
            }
            await beginResumeHandshake(now: now)
        } else {
            await resumeFromBackground()
        }
    }

    public func reopenSession() async {
        guard let app = currentApp else {
            await fail(code: "no_session", message: "No session to reopen")
            return
        }
        guard reopenAttempts < maxReopenAttempts else {
            teardownRuntime(zeroizeSecret: true, cancelTimerLoop: true)
            currentApp = nil
            setPhase(.failed(code: "video_config_missing", message: "Missing video config"))
            return
        }
        reopenAttempts += 1

        let oldID = sessionID
        teardownRuntime(zeroizeSecret: true, cancelTimerLoop: false)

        if let oldID {
            if let error = await deleteSessionBestEffort(id: oldID) {
                await fail(with: error)
                return
            }
        }

        setPhase(.creating)
        do {
            let created = try await api.createSession(
                instanceID: app.instance_id,
                package: app.package,
                capabilities: .free
            )
            await applyCreatedSession(created, now: clock.now())
        } catch let error as APIError {
            await fail(with: error)
        } catch {
            await fail(code: "error", message: error.localizedDescription)
        }
    }

    public func requestKeyframe() async {
        guard keys != nil else { return }
        awaitingKeyframe = true
        await sendFeedback(FeedbackMessage(kind: .pli, frameID: 0), now: clock.now())
    }

    // MARK: Stats reporting

    public func recordDecode(micros: UInt64) {
        statsCollector.recordDecode(micros: micros, now: clock.now())
    }

    public func recordPresentedFrame() {
        statsCollector.recordPresentedFrame(now: clock.now())
    }

    /// Returns a non-mutating diagnostic snapshot for the in-app debug HUD.
    public func debugSnapshot(now: TimeInterval? = nil) -> SessionDebugSnapshot {
        let current = now ?? clock.now()
        return SessionDebugSnapshot(
            pendingInputEvents: inputDelivery.pendingEventCount,
            timedOutInputEvents: inputDelivery.timedOutEventCount,
            inputSendFailures: inputSendFailures,
            feedbackSendFailures: feedbackSendFailures,
            reconnectAttempts: reconnectAttempts,
            awaitingKeyframe: awaitingKeyframe,
            accepted: accepted,
            lastValidDatagramAge: lastValidDatagramAt.map { max(0, current - $0) }
        )
    }

    // MARK: Input pass-throughs

    public func touch(
        kind: InputKind,
        pointerID: UInt8,
        x: UInt16,
        y: UInt16,
        pressure: UInt16
    ) async {
        guard !isTerminal, !isBackgrounded else { return }
        let now = clock.now()
        let events = inputDelivery.touch(
            kind: kind,
            pointerID: pointerID,
            x: x,
            y: y,
            pressure: pressure,
            now: now
        )
        await sendInputEvents(events, now: now)
    }

    public func key(keycode: UInt32, down: Bool, repeat repeatCount: UInt16 = 0) async {
        guard !isTerminal, !isBackgrounded else { return }
        let now = clock.now()
        let events = inputDelivery.key(keycode: keycode, down: down, repeat: repeatCount, now: now)
        await sendInputEvents(events, now: now)
    }

    public func text(_ text: String) async {
        guard !isTerminal, !isBackgrounded else { return }
        let now = clock.now()
        let events = inputDelivery.text(text, now: now)
        await sendInputEvents(events, now: now)
    }

    public func scroll(x: UInt16, y: UInt16, dx: Int16, dy: Int16) async {
        guard !isTerminal, !isBackgrounded else { return }
        let now = clock.now()
        let events = inputDelivery.scroll(x: x, y: y, dx: dx, dy: dy, now: now)
        await sendInputEvents(events, now: now)
    }

    public func cancelAllInput() async {
        guard !isTerminal, !isBackgrounded else { return }
        let now = clock.now()
        let events = inputDelivery.cancelAll(now: now)
        await sendInputEvents(events, now: now)
    }

    // MARK: Deterministic event hooks

    public func handleSignalEvent(_ event: SignalEvent) async {
        await handleSignalEvent(event, now: clock.now())
    }

    public func handleSignalEvent(_ event: SignalEvent, now: TimeInterval) async {
        switch event {
        case .state(let state, let params, let reason):
            await handleState(state, params: params, reason: reason, now: now)
        case .error(let code, let message):
            if code == "invalid_state" { return }
            lastSignalError = SessionCoordinatorSignalError(code: code, message: message)
        case .pong(let id):
            if id == pingID { pingOutstandingSince = nil }
        case .disconnected:
            await handleSignalLoss(now: now, callDisconnect: false)
        }
    }

    public func handleDatagram(_ datagram: Data) async {
        await handleDatagram(datagram, now: clock.now())
    }

    public func handleDatagram(_ datagram: Data, now: TimeInterval) async {
        guard let header = try? DatagramHeader(decoding: datagram),
              let sid = sessionIDBytes,
              header.sessionID == sid
        else { return }

        if header.channel == .handshake {
            guard header.seq == 0,
                  !accepted,
                  awaitingAccept,
                  let secret = sessionSecret,
                  let clientNonce = lastClientNonce
            else { return }
            let payload = Data(datagram[UDPConstants.headerSize...])
            guard let serverNonce = try? Handshake.verifyAccept(
                payload,
                secret: secret,
                sessionID: sid,
                clientNonce: clientNonce
            ) else { return }
            guard let newKeys = try? SessionKeys.derive(
                secret: secret,
                clientNonce: clientNonce,
                serverNonce: serverNonce
            ) else { return }
            await handleValidAccept(keys: newKeys, now: now)
            return
        }

        guard let activeKeys = keys else { return }

        switch header.channel {
        case .video:
            guard let plaintext = decrypt(
                datagram,
                expected: .video,
                key: activeKeys.s2cVideo,
                replay: &replayVideo
            ) else {
                await maybeRestartOnAuthFailures(now: now)
                return
            }
            markValidDatagram(now: now)
            await processVideoDatagram(plaintext, now: now)
        case .audio:
            guard let plaintext = decrypt(
                datagram,
                expected: .audio,
                key: activeKeys.s2cAudio,
                replay: &replayAudio
            ) else {
                await maybeRestartOnAuthFailures(now: now)
                return
            }
            markValidDatagram(now: now)
            if let packet = try? AudioPacket(decoding: plaintext) {
                audioContinuation.yield(packet)
            }
        case .feedback:
            guard let plaintext = decrypt(
                datagram,
                expected: .feedback,
                key: activeKeys.s2cFeedback,
                replay: &replayFeedback
            ) else {
                await maybeRestartOnAuthFailures(now: now)
                return
            }
            markValidDatagram(now: now)
            processFeedback(plaintext, now: now)
        case .handshake, .input:
            return
        }
    }

    public func handleTick(now: TimeInterval) async {
        guard !isBackgrounded, !isTerminal else { return }

        // 1. Watchdog while active.
        if case .active = phase, let last = lastValidDatagramAt {
            if now - last + 1e-9 >= inactivityTimeout {
                await triggerWatchdog(now: now)
            }
        }

        // 2. HELLO loop / 5 s handshake timeout.
        if awaitingAccept {
            if let started = handshakeStartedAt,
               now - started + 1e-9 >= Self.handshakeTimeout {
                await restartHandshakeAfterTimeout(now: now)
            } else if let due = nextHelloAt, now + 1e-9 >= due {
                await sendHello(now: now)
            }
        }

        // 3. KEEPALIVE / STATS while active.
        if case .active = phase, keys != nil {
            if let due = nextKeepaliveAt, now + 1e-9 >= due {
                await sendFeedback(FeedbackMessage(kind: .keepalive), now: now)
                nextKeepaliveAt = now + Self.keepaliveInterval
            }
            if let due = nextStatsAt, now + 1e-9 >= due {
                let snapshot = statsCollector.snapshot(now: now)
                statsContinuation.yield(snapshot)
                await sendFeedback(
                    FeedbackMessage(
                        kind: .stats,
                        rttUS: snapshot.rttUS,
                        decodeUS: snapshot.decodeUS,
                        lossPermille: snapshot.lossPermille,
                        fpsX100: snapshot.fpsX100
                    ),
                    now: now
                )
                nextStatsAt = now + Self.statsInterval
            }
        }

        // 4. Input retries/coalescing and video assembly deadlines.
        if keys != nil {
            let inputEvents = inputDelivery.handleTick(now: now)
            if !inputEvents.isEmpty {
                await sendInputEvents(inputEvents, now: now)
            }
            let assemblyEvents = assembler.poll(now: now)
            if !assemblyEvents.isEmpty {
                await processAssemblyEvents(assemblyEvents, now: now)
            }
        }

        // 5. WSS app-level ping/pong and reconnect backoff.
        if signalOpen {
            if let sentAt = pingOutstandingSince {
                if now - sentAt + 1e-9 >= Self.pongTimeout {
                    await handleSignalLoss(now: now, callDisconnect: true)
                }
            } else if let due = nextPingAt, now + 1e-9 >= due {
                await sendPing(now: now)
            }
        } else if let due = nextSignalReconnectAt,
                  now + 1e-9 >= due,
                  sessionID != nil {
            await connectSignalAttempt(now: now)
        }
    }

    // MARK: Open / 409 / creation helpers

    private func handleSessionAlreadyExists(
        details: JSONValue?,
        app: App,
        now: TimeInterval
    ) async {
        guard let idString = details?["session_id"]?.stringValue,
              let existingID = UUID(uuidString: idString)
        else {
            await fail(code: "session_already_exists", message: "An active session already exists for this App")
            return
        }

        var shouldResume = false
        do {
            let existing = try await api.session(id: existingID)
            if existing.state == .suspended,
               existing.id == sessionID,
               sessionSecretForTesting?.count == 32 {
                await applyResumedExisting(existing, secret: sessionSecretForTesting!, now: clock.now())
                shouldResume = true
            }
        } catch let error as APIError {
            if case .server(let status, _, _, _) = error, status == 404 {
                // Existing session vanished; fall through to DELETE + retry.
            } else {
                await fail(with: error)
                return
            }
        } catch {
            await fail(code: "error", message: error.localizedDescription)
            return
        }

        if shouldResume { return }

        if let deleteError = await deleteSessionBestEffort(id: existingID) {
            await fail(with: deleteError)
            return
        }

        do {
            let created = try await api.createSession(
                instanceID: app.instance_id,
                package: app.package,
                capabilities: .free
            )
            await applyCreatedSession(created, now: clock.now())
        } catch let error as APIError {
            if case .server(let status, let code, let message, _) = error,
               status == 409,
               code == "session_already_exists" {
                await fail(code: code, message: message)
            } else {
                await fail(with: error)
            }
        } catch {
            await fail(code: "error", message: error.localizedDescription)
        }
        _ = now
    }

    private func applyCreatedSession(_ created: SessionCreated, now: TimeInterval) async {
        guard let port = normalizedPort(created.udp_port) ?? normalizedPort(cachedStatus?.udp_port) else {
            await fail(code: "invalid_session", message: "The Server returned an invalid UDP port")
            return
        }
        guard let url = resolveSignalURL(created.signal_url) else {
            await fail(code: "invalid_session", message: "The Server returned an invalid signal URL")
            return
        }

        prepareForNewSessionTransport()
        zeroizeSecretData()

        sessionID = created.id
        sessionIDBytes = SessionID(uuid: created.id)
        sessionSecret = created.secret
        udpPort = port
        udpHost = normalizedUDPHost(created.udp_host)
        signalURL = url
        sessionParams = created.params
        serverConfirmedState = nil
        suspendedAt = nil
        resumeInProgress = false
        pendingResumeOnOpen = false

        assembler.reset()
        statsCollector.reset()
        lossGroups.removeAll()
        awaitingKeyframe = false
        setPhase(.preparing)
        startAutomaticTimerIfNeeded()
        await connectSignalAttempt(now: now)
    }

    private func applyResumedExisting(_ existing: Session, secret: Data, now: TimeInterval) async {
        guard let port = normalizedPort(existing.udp_port) ?? normalizedPort(cachedStatus?.udp_port),
              let url = resolveSignalURL(existing.signal_url)
        else {
            await fail(code: "invalid_session", message: "The existing session has no valid endpoint")
            return
        }
        prepareForNewSessionTransport()
        sessionID = existing.id
        sessionIDBytes = SessionID(uuid: existing.id)
        sessionSecret = secret
        udpPort = port
        udpHost = normalizedUDPHost(existing.udp_host)
        signalURL = url
        sessionParams = existing.params
        serverConfirmedState = .suspended
        suspendedAt = nil
        resumeInProgress = true
        pendingResumeOnOpen = true
        assembler.reset()
        statsCollector.reset()
        lossGroups.removeAll()
        awaitingKeyframe = false
        setPhase(.preparing)
        startAutomaticTimerIfNeeded()
        await connectSignalAttempt(now: now)
    }

    private func prepareForNewSessionTransport() {
        signalConsumerTask?.cancel()
        signalConsumerTask = nil
        signalChannel?.disconnect()
        signalChannel = nil
        signalOpen = false
        connectGeneration &+= 1
        datagramConsumerTask?.cancel()
        datagramConsumerTask = nil
        datagramTransport?.cancel()
        datagramTransport = nil
        clearHandshakeAndKeys()
        stopKeepaliveStatsTimers()
        nextSignalReconnectAt = nil
        reconnectAttempts = 0
        pingOutstandingSince = nil
        nextPingAt = nil
        pingID = 0
        lastValidDatagramAt = nil
        inputSentAt.removeAll()
        inputSendFailures = 0
        feedbackSendFailures = 0
    }

    private func handleServerActive(now: TimeInterval) async {
        guard !isBackgrounded else { return }
        if accepted, sessionParams != nil {
            await maybeEnterActive(now: now)
            return
        }
        switch phase {
        case .preparing, .suspended, .reconnecting, .connectingMedia:
            let wasSuspended: Bool
            if case .suspended = phase { wasSuspended = true } else { wasSuspended = false }
            let fresh = wasSuspended || !(handshakeActive || awaitingAccept || accepted)
            await startConnectingMedia(now: now, freshHandshake: fresh)
            await maybeEnterActive(now: now)
        case .active:
            await maybeEnterActive(now: now)
        case .idle, .creating, .closed, .failed:
            break
        }
    }

    private func handleServerSuspended(reason: String?, now: TimeInterval) async {
        if !isBackgrounded, resumeInProgress {
            if withinGrace(now: now) {
                await startConnectingMedia(now: now, freshHandshake: false)
            } else {
                resumeInProgress = false
                stopMediaRuntimeForSuspend()
                if case .suspended = phase {
                    if suspendedAt == nil { suspendedAt = now }
                } else {
                    suspendedAt = suspendedAt ?? now
                    setPhase(.suspended(reason: reason))
                }
                await queryServerStateForResync(now: now)
            }
            return
        }

        stopMediaRuntimeForSuspend()
        resumeInProgress = false
        if case .suspended = phase {
            if suspendedAt == nil { suspendedAt = now }
        } else {
            suspendedAt = now
            setPhase(.suspended(reason: reason))
        }
    }

    // MARK: State machine

    private func handleState(_ state: SessionState, params: SessionParams?, reason: String?, now: TimeInterval) async {
        switch phase {
        case .closed, .failed, .idle, .creating:
            return
        default:
            break
        }
        if let params { sessionParams = params }
        serverConfirmedState = state

        switch state {
        case .preparing:
            stopMediaRuntimeForSuspend()
            resumeInProgress = false
            suspendedAt = nil
            setPhase(.preparing)
        case .active:
            await handleServerActive(now: now)
        case .suspended:
            await handleServerSuspended(reason: reason, now: now)
        case .closed:
            closeWithReason(reason)
        }
    }

    private func startConnectingMedia(now: TimeInterval, freshHandshake: Bool) async {
        guard !isBackgrounded,
              sessionID != nil,
              sessionSecret != nil,
              udpPort != nil
        else { return }
        resumeInProgress = true
        if phase != .connectingMedia {
            setPhase(.connectingMedia)
        }
        guard ensureDatagramTransport() else { return }
        if freshHandshake || (!handshakeActive && !awaitingAccept && !accepted) {
            await startFreshHandshake(now: now)
        }
        await maybeEnterActive(now: now)
    }

    private func beginResumeHandshake(now: TimeInterval) async {
        guard !isBackgrounded,
              sessionID != nil,
              sessionSecret != nil,
              udpPort != nil
        else { return }
        resumeInProgress = true
        reconnectAttempts = 0
        setPhase(.reconnecting(attempt: 1))
        // iOS can kill the WebSocket while backgrounded without notifying
        // URLSession, leaving `signalOpen == true` on a dead socket. Always
        // replace the signal connection before resuming so Server state
        // events (suspended → active) arrive on a fresh WSS.
        if signalChannel != nil || signalOpen || signalConsumerTask != nil {
            signalConsumerTask?.cancel()
            signalConsumerTask = nil
            signalChannel?.disconnect()
            signalChannel = nil
            signalOpen = false
            connectGeneration &+= 1
        }
        let opened = await connectSignalAttempt(now: now)
        guard ensureDatagramTransport() else { return }
        await startFreshHandshake(now: now)
        if opened {
            setPhase(.connectingMedia)
        }
        await maybeEnterActive(now: now)
    }

    private func maybeEnterActive(now: TimeInterval) async {
        guard !isBackgrounded,
              accepted,
              let currentKeys = keys,
              currentKeys.s2cVideo.bitCount > 0,
              serverConfirmedState == .active,
              let params = sessionParams,
              !isTerminal,
              phase != .creating
        else { return }
        if case .active(let current) = phase, current == params { return }
        setPhase(.active(params))
        resumeInProgress = false
        pendingResumeOnOpen = false
        suspendedAt = nil
        lastValidDatagramAt = now
        if nextKeepaliveAt == nil { nextKeepaliveAt = now + Self.keepaliveInterval }
        if nextStatsAt == nil { nextStatsAt = now + Self.statsInterval }
    }

    private func triggerWatchdog(now: TimeInterval) async {
        guard case .active = phase else { return }
        stopKeepaliveStatsTimers()
        resumeInProgress = true
        let attempt = max(1, reconnectAttempts)
        setPhase(.reconnecting(attempt: attempt))
        clearHandshakeAndKeys()
        guard ensureDatagramTransport() else { return }
        await startFreshHandshake(now: now)
        if !signalOpen {
            reconnectAttempts += 1
            nextSignalReconnectAt = now + backoffDelay(attempt: reconnectAttempts)
            setPhase(.reconnecting(attempt: reconnectAttempts))
        }
    }

    // MARK: WSS connection

    @discardableResult
    private func connectSignalAttempt(now: TimeInterval) async -> Bool {
        guard !isBackgrounded, !isTerminal, let sid = sessionID, let url = signalURL else {
            return false
        }
        let channel = signalFactory.makeChannel(sessionID: sid, signalURL: url)
        signalConsumerTask?.cancel()
        signalConsumerTask = nil
        signalChannel = channel
        connectGeneration &+= 1
        let generation = connectGeneration

        if automaticRuntime {
            signalConsumerTask = Task { [weak self] in
                for await event in channel.events {
                    if Task.isCancelled { break }
                    await self?.handleSignalEvent(event)
                }
                if !Task.isCancelled {
                    await self?.handleAutomaticSignalEnd(generation: generation)
                }
            }
        }

        do {
            try await channel.connect()
            guard generation == connectGeneration else {
                channel.disconnect()
                return false
            }
            signalOpen = true
            reconnectAttempts = 0
            nextSignalReconnectAt = nil
            pingOutstandingSince = nil
            nextPingAt = now + Self.wssPingInterval
            return true
        } catch {
            guard generation == connectGeneration else { return false }
            signalOpen = false
            signalConsumerTask?.cancel()
            signalConsumerTask = nil
            channel.disconnect()
            signalChannel = nil
            reconnectAttempts += 1
            nextSignalReconnectAt = now + backoffDelay(attempt: reconnectAttempts)
            if case .reconnecting = phase {
                setPhase(.reconnecting(attempt: reconnectAttempts))
            }
            return false
        }
    }

    private func handleAutomaticSignalEnd(generation: UInt64) async {
        guard generation == connectGeneration, signalOpen, !isTerminal else { return }
        await handleSignalLoss(now: clock.now(), callDisconnect: false)
    }

    private func handleSignalLoss(now: TimeInterval, callDisconnect: Bool) async {
        if !signalOpen && signalChannel == nil {
            return
        }
        if callDisconnect {
            signalChannel?.disconnect()
        }
        signalConsumerTask?.cancel()
        signalConsumerTask = nil
        signalChannel = nil
        connectGeneration &+= 1
        signalOpen = false
        pingOutstandingSince = nil
        nextPingAt = nil

        guard !isTerminal, sessionID != nil else { return }

        if isBackgrounded {
            serverConfirmedState = nil
            nextSignalReconnectAt = nil
            return
        }

        serverConfirmedState = nil
        switch phase {
        case .preparing, .suspended:
            reconnectAttempts += 1
            nextSignalReconnectAt = now + backoffDelay(attempt: reconnectAttempts)
            return
        case .idle, .creating, .closed, .failed:
            return
        default:
            break
        }

        resumeInProgress = true
        stopKeepaliveStatsTimers()
        reconnectAttempts += 1
        nextSignalReconnectAt = now + backoffDelay(attempt: reconnectAttempts)
        setPhase(.reconnecting(attempt: reconnectAttempts))
        clearHandshakeAndKeys()
        guard ensureDatagramTransport() else { return }
        await startFreshHandshake(now: now)
    }

    private func sendPing(now: TimeInterval) async {
        guard signalOpen, let channel = signalChannel else { return }
        pingID += 1
        do {
            try await channel.send(.ping(id: pingID))
            pingOutstandingSince = now
            nextPingAt = now + Self.wssPingInterval
        } catch {
            await handleSignalLoss(now: now, callDisconnect: false)
        }
    }

    // MARK: UDP handshake

    private func normalizedUDPHost(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private func ensureDatagramTransport() -> Bool {
        let host = udpHost ?? profile.baseURL.host ?? ""
        guard let port = udpPort, !host.isEmpty else {
            return false
        }
        if datagramTransport == nil {
            let transport = datagramFactory.makeTransport(host: host, port: port)
            datagramTransport = transport
            if automaticRuntime {
                datagramConsumerTask?.cancel()
                datagramConsumerTask = Task { [weak self] in
                    for await datagram in transport.receive() {
                        if Task.isCancelled { break }
                        await self?.handleDatagram(datagram)
                    }
                }
            }
        }
        return true
    }

    private func startFreshHandshake(now: TimeInterval) async {
        guard !isBackgrounded, sessionSecret != nil, sessionIDBytes != nil else { return }
        clearHandshakeAndKeys()
        stopKeepaliveStatsTimers()
        guard ensureDatagramTransport() else { return }
        await sendHello(now: now)
    }

    private func sendHello(now: TimeInterval) async {
        guard !isBackgrounded,
              let secret = sessionSecret,
              let sid = sessionIDBytes,
              ensureDatagramTransport(),
              let transport = datagramTransport
        else { return }
        let nonce = nonceGenerator()
        guard nonce.count == 16 else { return }

        do {
            let payload = try Handshake.helloPayload(secret: secret, sessionID: sid, clientNonce: nonce)
            let header = DatagramHeader(
                channel: .handshake,
                flags: 0,
                sessionID: sid,
                seq: 0,
                payloadLength: UInt16(payload.count)
            )
            var datagram = header.encoded()
            datagram.append(payload)
            lastClientNonce = nonce
            awaitingAccept = true
            handshakeActive = true
            if handshakeStartedAt == nil { handshakeStartedAt = now }
            nextHelloAt = now + Self.helloInterval
            try await transport.send(datagram)
        } catch {
            nextHelloAt = now + Self.helloInterval
        }
    }

    private func restartHandshakeAfterTimeout(now: TimeInterval) async {
        guard awaitingAccept else { return }
        clearHandshakeAndKeys()
        stopKeepaliveStatsTimers()
        guard ensureDatagramTransport() else { return }
        await startFreshHandshake(now: now)
    }

    private func maybeRestartOnAuthFailures(now: TimeInterval) async {
        guard consecutiveAuthFailures >= Self.authFailureThreshold,
              keys != nil,
              !isBackgrounded
        else { return }
        await restartHandshakeAfterAuthFailures(now: now)
    }

    private func restartHandshakeAfterAuthFailures(now: TimeInterval) async {
        guard keys != nil else { return }
        stopKeepaliveStatsTimers()
        if case .active = phase {
            resumeInProgress = true
            setPhase(.reconnecting(attempt: max(1, reconnectAttempts)))
        }
        clearHandshakeAndKeys()
        guard ensureDatagramTransport() else { return }
        await startFreshHandshake(now: now)
    }

    private func handleValidAccept(keys newKeys: SessionKeys, now: TimeInterval) async {
        keys = newKeys
        accepted = true
        handshakeActive = false
        awaitingAccept = false
        nextHelloAt = nil
        handshakeStartedAt = nil
        consecutiveAuthFailures = 0
        nextC2SInputSeq = 1
        nextC2SFeedbackSeq = 1
        replayVideo = ReplayWindow()
        replayAudio = ReplayWindow()
        replayFeedback = ReplayWindow()
        lastValidDatagramAt = now
        inputSentAt.removeAll()

        assembler.reset()
        statsCollector.reset()
        lossGroups.removeAll()
        awaitingKeyframe = false

        if !isBackgrounded {
            nextKeepaliveAt = now + Self.keepaliveInterval
            nextStatsAt = now + Self.statsInterval
        }

        let cancels = inputDelivery.handleNewPeer(activePointers: [])
        if !cancels.isEmpty {
            await sendInputEvents(cancels, now: now)
        }
        await maybeEnterActive(now: now)
    }

    private func clearHandshakeAndKeys() {
        keys = nil
        nextC2SInputSeq = 0
        nextC2SFeedbackSeq = 1
        replayVideo = ReplayWindow()
        replayAudio = ReplayWindow()
        replayFeedback = ReplayWindow()
        accepted = false
        handshakeActive = false
        awaitingAccept = false
        lastClientNonce = nil
        nextHelloAt = nil
        handshakeStartedAt = nil
        consecutiveAuthFailures = 0
    }

    private func decrypt(
        _ datagram: Data,
        expected: Channel,
        key: SymmetricKey,
        replay: inout ReplayWindow
    ) -> Data? {
        do {
            let (header, plaintext) = try PacketCipher.open(datagram, key: key)
            guard header.channel == expected, header.sessionID == sessionIDBytes else { return nil }
            guard replay.allow(seq: header.seq) else { return nil }
            return plaintext
        } catch let error as ProtocolError {
            if error == .authFailed {
                consecutiveAuthFailures += 1
            }
            return nil
        } catch {
            return nil
        }
    }

    private func markValidDatagram(now: TimeInterval) {
        lastValidDatagramAt = now
        consecutiveAuthFailures = 0
    }

    // MARK: Datagram payload processing

    private func processVideoDatagram(_ plaintext: Data, now: TimeInterval) async {
        guard let shard = try? VideoShard(decoding: plaintext) else { return }
        trackLoss(shard)
        let events = assembler.add(shard, now: now)
        await processAssemblyEvents(events, now: now)
    }

    private func processAssemblyEvents(_ events: [AssemblyEvent], now: TimeInterval) async {
        for event in events {
            switch event {
            case .frame(let frame):
                finalizeLoss(frameID: frame.frameID, now: now)
                if frame.keyframe {
                    awaitingKeyframe = false
                    videoContinuation.yield(frame)
                } else if awaitingKeyframe && !frame.config {
                    continue
                } else {
                    videoContinuation.yield(frame)
                }
            case .incomplete(let frameID, let missing, let nackAttempts):
                if nackAttempts >= 2 {
                    finalizeLoss(frameID: frameID, now: now)
                    awaitingKeyframe = true
                    await sendFeedback(FeedbackMessage(kind: .pli, frameID: frameID), now: now)
                } else if assembler.markNackSent(frameID: frameID) {
                    let capped = Array(missing.prefix(UDPConstants.maxNacks))
                    await sendFeedback(
                        FeedbackMessage(kind: .nack, frameID: frameID, nacks: capped),
                        now: now
                    )
                }
            }
        }
    }

    private func processFeedback(_ plaintext: Data, now: TimeInterval) {
        guard let message = try? FeedbackMessage(decoding: plaintext) else { return }
        switch message.kind {
        case .inputAck:
            inputDelivery.handleAck(inputID: message.inputID)
            if let sentAt = inputSentAt.removeValue(forKey: message.inputID) {
                let elapsed = max(0, now - sentAt)
                let microsDouble = min(elapsed * 1_000_000, Double(UInt32.max))
                statsCollector.recordInputRTT(micros: UInt32(microsDouble), now: now)
            }
        default:
            break
        }
    }

    private func trackLoss(_ shard: VideoShard) {
        let key = LossGroupKey(frameID: shard.frameID, groupID: shard.groupID)
        let expected = UInt64(shard.groupDataShards) + UInt64(shard.groupParityShards)
        var group = lossGroups[key] ?? LossGroup(expected: expected, received: [])
        group.expected = max(group.expected, expected)
        group.received.insert(shard.shardIndex)
        lossGroups[key] = group
    }

    private func finalizeLoss(frameID: UInt32, now: TimeInterval) {
        let matching = lossGroups.keys.filter { $0.frameID == frameID }
        for key in matching {
            guard let group = lossGroups.removeValue(forKey: key) else { continue }
            let received = min(UInt64(group.received.count), group.expected)
            statsCollector.recordShardLoss(expected: group.expected, received: received, now: now)
        }
    }

    // MARK: Sending c2s channels

    private func sendInputEvents(_ events: [InputEvent], now: TimeInterval) async {
        guard !events.isEmpty,
              !isBackgrounded,
              let activeKeys = keys,
              let sid = sessionIDBytes,
              let transport = datagramTransport
        else { return }

        for event in events {
            do {
                let payload = try event.encoded()
                guard nextC2SInputSeq >= 1 else { continue }
                let seq = nextC2SInputSeq
                nextC2SInputSeq += 1
                let datagram = try PacketCipher.seal(
                    channel: .input,
                    flags: 0,
                    sessionID: sid,
                    seq: seq,
                    plaintext: payload,
                    key: activeKeys.c2sInput
                )
                try await transport.send(datagram)
                if isDiscrete(event.kind), inputSentAt[event.inputID] == nil {
                    if inputSentAt.count >= 1024 { inputSentAt.removeAll() }
                    inputSentAt[event.inputID] = now
                }
            } catch {
                inputSendFailures += 1
                continue
            }
        }
    }

    private func isDiscrete(_ kind: InputKind) -> Bool {
        switch kind {
        case .touchDown, .touchUp, .touchCancel, .key, .text:
            return true
        case .touchMove, .scroll, .clipboard:
            return false
        }
    }

    private func sendFeedback(_ message: FeedbackMessage, now: TimeInterval) async {
        guard let activeKeys = keys,
              let sid = sessionIDBytes,
              let transport = datagramTransport
        else { return }
        do {
            let payload = try message.encoded()
            guard nextC2SFeedbackSeq >= 1 else { return }
            let seq = nextC2SFeedbackSeq
            nextC2SFeedbackSeq += 1
            let datagram = try PacketCipher.seal(
                channel: .feedback,
                flags: 0,
                sessionID: sid,
                seq: seq,
                plaintext: payload,
                key: activeKeys.c2sFeedback
            )
            try await transport.send(datagram)
        } catch {
            feedbackSendFailures += 1
            return
        }
        _ = now
    }

    // MARK: Grace / resync / teardown

    private func withinGrace(now: TimeInterval) -> Bool {
        guard let suspendedAt else { return true }
        let graceSeconds = cachedStatus.map { TimeInterval($0.limits.session_grace_seconds) } ?? 60
        return now - suspendedAt < graceSeconds
    }

    private var inactivityTimeout: TimeInterval {
        cachedStatus.map { TimeInterval($0.limits.inactivity_timeout_seconds) } ?? 5
    }

    private func queryServerStateForResync(now: TimeInterval) async {
        guard let id = sessionID else { return }
        do {
            let session = try await api.session(id: id)
            guard sessionID == id else { return }
            if let params = session.params { sessionParams = params }
            serverConfirmedState = session.state
            switch session.state {
            case .closed:
                closeWithReason(session.reason)
            case .preparing:
                stopMediaRuntimeForSuspend()
                resumeInProgress = false
                setPhase(.preparing)
            case .active:
                await beginResumeHandshake(now: now)
            case .suspended:
                stopMediaRuntimeForSuspend()
                resumeInProgress = false
                if case .suspended = phase {
                    if suspendedAt == nil { suspendedAt = now }
                } else {
                    suspendedAt = now
                    setPhase(.suspended(reason: session.reason))
                }
            }
        } catch let error as APIError {
            if case .server(let status, _, _, _) = error, status == 404 {
                closeWithReason("not_found")
            } else if case .suspended = phase {
                // Remain suspended; the Server stays authoritative.
            } else {
                setPhase(.suspended(reason: nil))
            }
        } catch {
            // Network error: keep current phase; server remains authoritative.
        }
    }

    private func stopMediaRuntimeForSuspend() {
        stopKeepaliveStatsTimers()
        datagramConsumerTask?.cancel()
        datagramConsumerTask = nil
        datagramTransport?.cancel()
        datagramTransport = nil
        clearHandshakeAndKeys()
        assembler.reset()
        lossGroups.removeAll()
        awaitingKeyframe = false
    }

    private func stopKeepaliveStatsTimers() {
        nextKeepaliveAt = nil
        nextStatsAt = nil
    }

    private func closeWithReason(_ reason: String?) {
        teardownRuntime(zeroizeSecret: true, cancelTimerLoop: true)
        currentApp = nil
        setPhase(.closed(reason: reason))
    }

    private func teardownRuntime(zeroizeSecret shouldZeroize: Bool, cancelTimerLoop: Bool) {
        signalConsumerTask?.cancel()
        signalConsumerTask = nil
        signalChannel?.disconnect()
        signalChannel = nil
        signalOpen = false
        connectGeneration &+= 1

        datagramConsumerTask?.cancel()
        datagramConsumerTask = nil
        datagramTransport?.cancel()
        datagramTransport = nil

        if cancelTimerLoop {
            timerTask?.cancel()
            timerTask = nil
        }

        clearHandshakeAndKeys()
        stopKeepaliveStatsTimers()
        assembler.reset()
        statsCollector.reset()
        lossGroups.removeAll()
        awaitingKeyframe = false
        lastValidDatagramAt = nil
        inputSentAt.removeAll()

        serverConfirmedState = nil
        sessionParams = nil
        suspendedAt = nil
        isBackgrounded = false
        resumeInProgress = false
        pendingResumeOnOpen = false
        nextSignalReconnectAt = nil
        reconnectAttempts = 0
        pingOutstandingSince = nil
        nextPingAt = nil
        pingID = 0

        if shouldZeroize { zeroizeSecretData() }
        sessionID = nil
        sessionIDBytes = nil
        signalURL = nil
        udpPort = nil
        udpHost = nil
    }

    private func zeroizeSecretData() {
        if var secret = sessionSecret, !secret.isEmpty {
            secret.resetBytes(in: 0..<secret.count)
            sessionSecret = secret
        }
        sessionSecret = nil
    }

    private func fail(with error: APIError) async {
        let info = SessionCoordinatorSignalError.from(error)
        await fail(code: info.code, message: info.message)
    }

    private func fail(code: String, message: String) async {
        teardownRuntime(zeroizeSecret: true, cancelTimerLoop: true)
        currentApp = nil
        setPhase(.failed(code: code, message: message))
    }

    private func deleteSessionBestEffort(id: UUID) async -> APIError? {
        do {
            try await api.deleteSession(id: id)
            return nil
        } catch let error as APIError {
            if case .server(let status, _, _, _) = error, status == 404 {
                return nil
            }
            return error
        } catch {
            return .other(message: error.localizedDescription)
        }
    }

    private func setPhase(_ newPhase: SessionPhase) {
        guard phase != newPhase else { return }
        phase = newPhase
        phaseContinuation.yield(newPhase)
    }

    private func backoffDelay(attempt: Int) -> TimeInterval {
        let index = min(max(attempt - 1, 0), Self.reconnectBackoff.count - 1)
        return Self.reconnectBackoff[index]
    }

    private var isTerminal: Bool {
        switch phase {
        case .idle, .closed, .failed:
            return true
        default:
            return false
        }
    }

    private func normalizedPort(_ value: Int?) -> UInt16? {
        guard let value, value > 0, value <= Int(UInt16.max) else { return nil }
        return UInt16(value)
    }

    private func resolveSignalURL(_ raw: String) -> URL? {
        if let absolute = URL(string: raw), absolute.scheme != nil, absolute.host != nil {
            return absolute
        }
        return URL(string: raw, relativeTo: profile.baseURL)?.absoluteURL
    }

    private func startAutomaticTimerIfNeeded() {
        guard automaticRuntime, timerTask == nil else { return }
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000)
                if Task.isCancelled { break }
                await self?.tickFromTimer()
            }
        }
    }

    private func tickFromTimer() async {
        await handleTick(now: clock.now())
    }
}
