import Foundation
import Observation
import StasisMedia
import StasisPlayback
import StasisProtocol
import StasisTransport

/// App Session screen controller: connects `SessionCoordinator` with
/// `PlaybackController`, exposes observable state to SwiftUI, and routes
/// user input.
@MainActor
@Observable
final class SessionController {
    let app: StasisTransport.App
    let profile: ServerProfile
    let status: ServerStatus
    let api: StasisAPI

    private(set) var phase: SessionPhase = .idle
    private(set) var noticeMessage: String?
    private(set) var overlayVisible = false
    private(set) var keyboardVisible = false
    private(set) var renderer: MetalVideoRenderer?
    private(set) var suspendedAt: Date?

    // MARK: - Debug mode

    private(set) var debugEnabled = UserDefaults.standard.bool(forKey: "stasis.debugEnabled")
    private(set) var debugStats = StatsSnapshot(rttUS: 0, decodeUS: 0, lossPermille: 0, fpsX100: 0)
    private(set) var debugSnapshot = SessionDebugSnapshot(
        pendingInputEvents: 0,
        timedOutInputEvents: 0,
        inputSendFailures: 0,
        feedbackSendFailures: 0,
        reconnectAttempts: 0,
        awaitingKeyframe: false,
        accepted: false,
        lastValidDatagramAge: nil
    )
    private(set) var debugInputQueueDepth = 0
    private(set) var debugInputQueueMax = 0
    private(set) var debugAudioEnabled = true
    private(set) var debugRenderPending = 0
    private(set) var debugRenderProcessed = 0
    private(set) var debugRenderDropped = 0
    private(set) var debugRenderEnqueued = 0
    private(set) var debugActiveSeconds: Double = 0

    @ObservationIgnored private let token: String?
    @ObservationIgnored private var coordinator: SessionCoordinator
    @ObservationIgnored private var playback: PlaybackController
    @ObservationIgnored private var phaseTask: Task<Void, Never>?
    @ObservationIgnored private var playbackEventTask: Task<Void, Never>?
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private var debugTask: Task<Void, Never>?
    @ObservationIgnored private var overlayHideTask: Task<Void, Never>?
    @ObservationIgnored private var noticeHideTask: Task<Void, Never>?
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var inputTail: Task<Void, Never>?
    @ObservationIgnored private var controlTail: Task<Void, Never>?
    @ObservationIgnored private var textFlushTask: Task<Void, Never>?
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var inputQueueDepthRaw = 0
    @ObservationIgnored private var activeStartedAt: Date?
    @ObservationIgnored private var playbackStarted = false
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var isClosing = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let openAppSettingsOnActivate: Bool
    @ObservationIgnored private var didOpenAppSettings = false
    @ObservationIgnored private var pendingTerminalFailure: SessionPhase?

    init(
        app: StasisTransport.App,
        profile: ServerProfile,
        status: ServerStatus,
        api: StasisAPI,
        openAppSettingsOnActivate: Bool = false
    ) {
        self.app = app
        self.profile = profile
        self.status = status
        self.api = api
        self.openAppSettingsOnActivate = openAppSettingsOnActivate
        self.token = Self.resolveToken(for: profile)

        let coordinator = SessionCoordinator(
            profile: profile,
            token: self.token ?? "",
            api: api,
            cachedStatus: status
        )
        let playback = PlaybackController()
        self.coordinator = coordinator
        self.playback = playback
        playback.attach(coordinator: coordinator)
        self.renderer = playback.makeRenderer()
        startConsumers()
    }

    // MARK: - Derived state

    var isStreaming: Bool {
        if case .active = phase { return true }
        return false
    }

    var isTerminalPhase: Bool {
        switch phase {
        case .closed, .failed:
            return true
        default:
            return false
        }
    }

    var streamingStatus: String {
        switch phase {
        case .idle, .creating:
            return "Starting…"
        case .preparing:
            return "Preparing…"
        case .connectingMedia:
            return "Connecting…"
        case .active:
            return "Active"
        case .suspended:
            return "Suspended"
        case .reconnecting:
            return "Reconnecting…"
        case .closed:
            return "Closed"
        case .failed:
            return "Error"
        }
    }

    var graceSeconds: Int {
        max(0, status.limits.session_grace_seconds)
    }

    // MARK: - Lifecycle

    func start(app: StasisTransport.App) {
        guard !didStart else { return }
        didStart = true
        openSession()
    }

    /// Closes the session (DELETE) and waits for the coordinator to finish.
    func close() async {
        guard !isClosing else { return }
        isClosing = true
        defer { isClosing = false }

        flushPendingText()
        keyboardVisible = false
        cancelOverlayHide()

        if let openTask {
            await openTask.value
            self.openTask = nil
        }

        if let control = controlTail {
            await control.value
            controlTail = nil
        }

        let currentPhase = await coordinator.phase
        apply(currentPhase)

        if let tail = inputTail {
            await tail.value
            inputTail = nil
        }

        guard !isTerminalPhase else { return }

        if case .active = currentPhase {
            await coordinator.cancelAllInput()
        }

        await coordinator.close()
        let finalPhase = await coordinator.phase
        apply(finalPhase)
    }

    /// Reopens the App in a new session after a terminal close or error.
    func reopen() {
        guard !isClosing else { return }
        keyboardVisible = false
        suspendedAt = nil
        pendingTerminalFailure = nil
        noticeMessage = nil
        noticeHideTask?.cancel()
        noticeHideTask = nil
        cancelOverlayHide()
        overlayVisible = false
        playbackStarted = false

        generation &+= 1
        openTask?.cancel()
        openTask = nil
        phaseTask?.cancel()
        phaseTask = nil
        playbackEventTask?.cancel()
        playbackEventTask = nil
        statsTask?.cancel()
        statsTask = nil
        debugTask?.cancel()
        debugTask = nil
        textFlushTask?.cancel()
        textFlushTask = nil
        pendingText = ""
        activeStartedAt = nil
        debugActiveSeconds = 0
        inputTail?.cancel()
        inputTail = nil
        controlTail?.cancel()
        controlTail = nil

        let newCoordinator = SessionCoordinator(
            profile: profile,
            token: token ?? "",
            api: api,
            cachedStatus: status
        )
        let newPlayback = PlaybackController()
        newPlayback.attach(coordinator: newCoordinator)
        coordinator = newCoordinator
        playback = newPlayback
        renderer = newPlayback.makeRenderer()
        phase = .idle
        overlayVisible = true
        debugAudioEnabled = true
        startConsumers()
        showOverlay()
        openSession()
    }

    func suspend() {
        guard didStart, !isClosing, !isTerminalPhase else { return }
        enqueueControl { coordinator in
            await coordinator.suspendForBackground()
        }
    }

    /// Manual resume ("Resume" button) from `suspended`.
    func resume() {
        guard didStart, !isClosing, !isTerminalPhase else { return }
        enqueueControl { coordinator in
            await coordinator.resumeSession()
        }
    }

    /// Automatic reconciliation when returning to the foreground.
    func resumeFromBackground() {
        guard didStart, !isClosing, !isTerminalPhase else { return }
        enqueueControl { coordinator in
            await coordinator.resumeFromBackground()
        }
    }

    func handleDisappear() async {
        keyboardVisible = false
        cancelOverlayHide()
        noticeHideTask?.cancel()
        noticeHideTask = nil

        if !isTerminalPhase {
            await close()
        }
        cancelConsumers()
    }

    // MARK: - Overlay / keyboard

    func toggleOverlay() {
        if overlayVisible {
            hideOverlay()
        } else {
            showOverlay()
        }
    }

    func showOverlay() {
        overlayVisible = true
        scheduleOverlayHide()
    }

    func hideOverlay() {
        overlayVisible = false
        cancelOverlayHide()
    }

    func noteInteraction() {
        if overlayVisible {
            scheduleOverlayHide()
        }
    }

    func toggleKeyboard() {
        guard isStreaming else {
            keyboardVisible = false
            logNotice("The keyboard will be available when the session is active.")
            return
        }
        if keyboardVisible {
            flushPendingText()
        }
        keyboardVisible.toggle()
        overlayVisible = true
        scheduleOverlayHide()
    }

    func keyboardDidEndEditing() {
        flushPendingText()
        if keyboardVisible {
            keyboardVisible = false
        }
        noteInteraction()
    }

    func toggleDebug() {
        debugEnabled.toggle()
        UserDefaults.standard.set(debugEnabled, forKey: "stasis.debugEnabled")
    }

    // MARK: - Input

    func touch(
        kind: InputKind,
        pointerID: UInt8,
        x: UInt16,
        y: UInt16,
        pressure: UInt16
    ) {
        guard isStreaming else { return }
        if kind == .touchDown, overlayVisible {
            // The first touch on the video hides the controls without
            // blocking the gesture going to the remote app.
            hideOverlay()
        }
        enqueueInput { coordinator in
            await coordinator.touch(
                kind: kind,
                pointerID: pointerID,
                x: x,
                y: y,
                pressure: pressure
            )
        }
    }

    func scroll(x: UInt16, y: UInt16, dx: Int16, dy: Int16) {
        guard isStreaming else { return }
        enqueueInput { coordinator in
            await coordinator.scroll(x: x, y: y, dx: dx, dy: dy)
        }
    }

    func cancelAllInput() {
        guard isStreaming else { return }
        enqueueInput { coordinator in
            await coordinator.cancelAllInput()
        }
    }

    /// Sends a key as KEY down followed by KEY up (discrete events).
    func sendKey(_ keycode: UInt32, repeatCount: UInt16 = 0) {
        guard isStreaming else {
            logNotice("The session is not active yet to send controls.")
            return
        }
        flushPendingText()
        enqueueInput { coordinator in
            await coordinator.key(keycode: keycode, down: true, repeat: repeatCount)
            await coordinator.key(keycode: keycode, down: false, repeat: 0)
        }
    }

    /// Coalesces consecutive short keystrokes into a single TEXT event (~8 ms)
    /// to avoid an ACK queue per key and reduce typing lag.
    func sendText(_ text: String) {
        guard isStreaming else { return }
        pendingText += text
        textFlushTask?.cancel()
        textFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000)
            guard !Task.isCancelled, let self else { return }
            self.flushPendingText()
        }
    }

    private func flushPendingText() {
        textFlushTask?.cancel()
        textFlushTask = nil
        guard !pendingText.isEmpty else { return }
        let text = pendingText
        pendingText = ""
        let chunks = KeyboardMapping.chunkText(text)
        guard !chunks.isEmpty else { return }
        enqueueInput { coordinator in
            for chunk in chunks {
                await coordinator.text(chunk)
            }
        }
    }

    func logNotice(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        noticeMessage = trimmed
        noticeHideTask?.cancel()
        noticeHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.noticeMessage == trimmed {
                self.noticeMessage = nil
            }
        }
    }

    // MARK: - Internals

    private static func resolveToken(for profile: ServerProfile) -> String? {
        if let token = try? PairingService().token(for: profile.id), !token.isEmpty {
            return token
        }
        if let token = try? KeychainSecretStore().token(profileID: profile.id), !token.isEmpty {
            return token
        }
        return nil
    }

    private func openSession() {
        guard let token, !token.isEmpty else {
            apply(.failed(
                code: "unauthorized",
                message: "Invalid or revoked token. Pair the Server again."
            ))
            return
        }
        let coordinator = self.coordinator
        let app = self.app
        let generation = self.generation
        openTask = Task { [weak self] in
            await coordinator.open(app: app)
            guard let self, self.generation == generation else { return }
            let current = await coordinator.phase
            guard self.generation == generation else { return }
            self.apply(current)
        }
    }

    private func startConsumers() {
        let phaseStream = coordinator.phaseStream
        phaseTask = Task { [weak self] in
            for await nextPhase in phaseStream {
                guard let self else { break }
                self.apply(nextPhase)
            }
        }

        let events = playback.events
        playbackEventTask = Task { [weak self] in
            for await event in events {
                guard let self else { break }
                self.handle(playbackEvent: event)
            }
        }

        let stats = coordinator.statsStream
        statsTask = Task { [weak self] in
            for await snapshot in stats {
                guard let self else { break }
                self.debugStats = snapshot
            }
        }

        debugTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { break }
                let snapshot = await self.coordinator.debugSnapshot()
                guard !Task.isCancelled else { break }
                self.debugSnapshot = snapshot
                if let renderer = self.renderer {
                    let metrics = renderer.metrics
                    self.debugRenderPending = metrics.pendingRenders
                    self.debugRenderProcessed = metrics.processedFrames
                    self.debugRenderDropped = metrics.droppedFrames
                    self.debugRenderEnqueued = metrics.enqueuedFrames
                } else {
                    self.debugRenderPending = 0
                    self.debugRenderProcessed = 0
                    self.debugRenderDropped = 0
                    self.debugRenderEnqueued = 0
                }
                if let activeStartedAt = self.activeStartedAt {
                    self.debugActiveSeconds = max(0, Date().timeIntervalSince(activeStartedAt))
                }
            }
        }
    }

    private func cancelConsumers() {
        phaseTask?.cancel()
        phaseTask = nil
        playbackEventTask?.cancel()
        playbackEventTask = nil
        statsTask?.cancel()
        statsTask = nil
        debugTask?.cancel()
        debugTask = nil
        textFlushTask?.cancel()
        textFlushTask = nil
        pendingText = ""
        openTask?.cancel()
        openTask = nil
        inputTail?.cancel()
        inputTail = nil
        controlTail?.cancel()
        controlTail = nil
    }

    private func apply(_ newPhase: SessionPhase) {
        var resolved = newPhase
        if case .closed = newPhase, let failure = pendingTerminalFailure {
            resolved = failure
        }
        guard phase != resolved else { return }
        phase = resolved

        // PlaybackController must not attach a second iterator to the
        // coordinator's single-consumer phaseStream; forward phases from here.
        playback.handlePhase(resolved)

        switch resolved {
        case .active(let params):
            suspendedAt = nil
            if activeStartedAt == nil {
                activeStartedAt = Date()
            }
            if !playbackStarted {
                playbackStarted = true
                debugAudioEnabled = true
                playback.start(with: params)
            }
            overlayVisible = false
            cancelOverlayHide()
            if openAppSettingsOnActivate && !didOpenAppSettings {
                didOpenAppSettings = true
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.api.openAppSettings(
                            instanceID: self.app.instance_id,
                            package: self.app.package
                        )
                    } catch {
                        self.logNotice("Could not open the app settings on Android")
                    }
                }
            }
        case .suspended:
            if suspendedAt == nil {
                suspendedAt = Date()
            }
            keyboardVisible = false
            overlayVisible = false
            cancelOverlayHide()
            activeStartedAt = nil
            debugActiveSeconds = 0
        case .closed, .failed:
            suspendedAt = nil
            keyboardVisible = false
            overlayVisible = false
            cancelOverlayHide()
            textFlushTask?.cancel()
            textFlushTask = nil
            pendingText = ""
            activeStartedAt = nil
            playback.stop()
        case .idle, .creating, .preparing, .connectingMedia, .reconnecting:
            suspendedAt = nil
            activeStartedAt = nil
            if case .reconnecting = resolved {
                keyboardVisible = false
                textFlushTask?.cancel()
                textFlushTask = nil
                pendingText = ""
            }
        }
    }

    private func handle(playbackEvent: PlaybackEvent) {
        switch playbackEvent {
        case .audioDisabled(let reason):
            debugAudioEnabled = false
            switch reason {
            case "audio_start_failed", "audio_resume_failed":
                logNotice("Could not start audio; video continues.")
            default:
                logNotice("Audio is unavailable in this session; video continues.")
            }
        case .videoConfigMissing:
            logNotice("Video configuration was not received; retrying…")
        case .terminalError(let code, let message):
            guard !isTerminalPhase else { return }
            let failure = SessionPhase.failed(code: code, message: message)
            pendingTerminalFailure = failure
            apply(failure)
            enqueueControl { coordinator in
                await coordinator.close()
            }
        }
    }

    private func enqueueInput(
        _ operation: @escaping @Sendable (SessionCoordinator) async -> Void
    ) {
        let coordinator = self.coordinator
        let previous = inputTail
        inputQueueDepthRaw += 1
        debugInputQueueDepth = inputQueueDepthRaw
        if inputQueueDepthRaw > debugInputQueueMax {
            debugInputQueueMax = inputQueueDepthRaw
        }
        inputTail = Task { [weak self] in
            await previous?.value
            await operation(coordinator)
            self?.inputOperationFinished()
        }
    }

    private func inputOperationFinished() {
        inputQueueDepthRaw = max(0, inputQueueDepthRaw - 1)
        debugInputQueueDepth = inputQueueDepthRaw
    }

    private func enqueueControl(
        _ operation: @escaping @Sendable (SessionCoordinator) async -> Void
    ) {
        let coordinator = self.coordinator
        let previous = controlTail
        controlTail = Task {
            await previous?.value
            await operation(coordinator)
        }
    }

    private func scheduleOverlayHide() {
        overlayHideTask?.cancel()
        overlayHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.overlayVisible = false
        }
    }

    private func cancelOverlayHide() {
        overlayHideTask?.cancel()
        overlayHideTask = nil
    }
}
