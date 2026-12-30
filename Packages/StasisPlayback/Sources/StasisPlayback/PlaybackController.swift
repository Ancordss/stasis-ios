import AVFoundation
import CoreVideo
import Foundation
import StasisMedia
import StasisProtocol
import StasisTransport

/// Composes transport streams (`SessionCoordinator`) with the media pipeline:
/// H.264 config/decode/render, AAC config/decode, audio scheduling against
/// `AVSyncClock`, stats reporting and bounded recovery for missing config.
@MainActor
public final class PlaybackController {
    public nonisolated let events: AsyncStream<PlaybackEvent>
    private let eventContinuation: AsyncStream<PlaybackEvent>.Continuation

    private let clock: any PlaybackClock
    private let ticker: any PlaybackTicker
    private let videoConfigTimeout: TimeInterval
    private let audioConfigTimeout: TimeInterval
    private let tickInterval: TimeInterval
    private let maxReopenAttempts: Int
    private let audioPlayerFactory: @Sendable () -> any AudioPlaying

    private var videoDecoderStorage: (any PlaybackVideoDecoding)?
    private var videoDecoder: any PlaybackVideoDecoding { videoDecoderStorage! }
    private let audioDecoder: any PlaybackAudioDecoding
    private var renderer: (any PlaybackVideoRendering)?
    private var audioPlayer: (any AudioPlaying)?

    private var videoStream: AsyncStream<EncodedFrame>?
    private var audioStream: AsyncStream<AudioPacket>?
    private var callbacks: PlaybackCallbacks

    private var started = false
    private var suspended = false
    private var mediaHalted = false
    private var cleanedUp = false
    private var currentParams: SessionParams?

    private var videoConfigAnnexB: Data?
    private var hasVideoConfig = false
    private var audioConfigASC: Data?
    private var audioConfigured = false
    private var audioDisabled = false
    private var awaitingKeyframe = false

    private var syncClock = AVSyncClock()
    private var pendingAudio: [PendingAudio] = []

    private var videoConfigDeadline: TimeInterval?
    private var audioConfigDeadline: TimeInterval?
    private var reopenAttempts = 0
    private var videoReopenInFlight = false
    private var terminalFailureEmitted = false

    private var audioPlayerState: AudioPlayerState = .stopped

    private var videoTask: Task<Void, Never>?
    private var audioTask: Task<Void, Never>?
    private var tickerTask: Task<Void, Never>?

    private let jitterBufferCapacity = 3
    private let maximumAudioLead: TimeInterval
    private static let videoConfigMissingCode = "video_config_missing"
    private static let videoConfigMissingMessage = "Missing video config"

    private struct PendingAudio {
        let buffer: AVAudioPCMBuffer
        let ptsMicros: Int64
    }

    private enum AudioPlayerState {
        case stopped
        case running
        case paused
    }

    // MARK: - Init

    public init(
        videoFrames: AsyncStream<EncodedFrame>? = nil,
        audioPackets: AsyncStream<AudioPacket>? = nil,
        callbacks: PlaybackCallbacks = PlaybackCallbacks(),
        renderer: (any PlaybackVideoRendering)? = nil,
        videoDecoder: (any PlaybackVideoDecoding)? = nil,
        audioDecoder: (any PlaybackAudioDecoding)? = nil,
        audioPlayerFactory: (@Sendable () -> any AudioPlaying)? = nil,
        clock: any PlaybackClock = SystemPlaybackClock(),
        ticker: any PlaybackTicker = SystemPlaybackTicker(),
        videoConfigTimeout: TimeInterval = 3.0,
        audioConfigTimeout: TimeInterval = 5.0,
        tickInterval: TimeInterval = 0.1,
        maxReopenAttempts: Int = 2,
        maximumAudioLead: TimeInterval = 0.5
    ) {
        var continuation: AsyncStream<PlaybackEvent>.Continuation!
        self.events = AsyncStream { continuation = $0 }
        self.eventContinuation = continuation

        self.videoStream = videoFrames
        self.audioStream = audioPackets
        self.callbacks = callbacks
        self.renderer = renderer
        self.audioDecoder = audioDecoder ?? AudioDecoderPipeline()
        self.clock = clock
        self.ticker = ticker
        self.videoConfigTimeout = videoConfigTimeout
        self.audioConfigTimeout = audioConfigTimeout
        self.tickInterval = tickInterval
        self.maxReopenAttempts = maxReopenAttempts
        self.maximumAudioLead = maximumAudioLead

        let resolvedClock = clock
        self.audioPlayerFactory = audioPlayerFactory ?? {
            AVAudioEngineAudioPlayer(clock: resolvedClock)
        }

        self.videoDecoderStorage = videoDecoder
        if self.videoDecoderStorage == nil {
            self.videoDecoderStorage = VideoDecoderPipeline(
                onFrameDecoded: { [weak self] pixelBuffer, ptsMicros in
                    let box = UncheckedPixelBuffer(pixelBuffer: pixelBuffer)
                    Task { @MainActor [weak self] in
                        self?.handleDecodedFrame(pixelBuffer: box.pixelBuffer, ptsMicros: ptsMicros)
                    }
                },
                onDecodeError: { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleDecodeError()
                    }
                }
            )
        }
    }

    // MARK: - Public seams

    /// Wires streams and control callbacks to a live `SessionCoordinator`.
    public func attach(coordinator: SessionCoordinator) {
        videoStream = coordinator.videoFrames
        audioStream = coordinator.audioPackets
        callbacks = PlaybackCallbacks(
            recordDecode: { micros in
                Task { await coordinator.recordDecode(micros: micros) }
            },
            recordPresentedFrame: {
                Task { await coordinator.recordPresentedFrame() }
            },
            requestKeyframe: {
                Task { await coordinator.requestKeyframe() }
            },
            reopenSession: {
                await coordinator.reopenSession()
            }
        )

        if started && !suspended && !mediaHalted {
            restartMediaConsumers()
        }
    }

    /// Creates and attaches the concrete Metal renderer. Returns `nil` when a
    /// renderer was already injected or Metal is unavailable.
    @discardableResult
    public func makeRenderer() -> MetalVideoRenderer? {
        if let concrete = renderer as? MetalVideoRenderer {
            return concrete
        }
        guard renderer == nil else { return nil }
        guard let created = MetalVideoRenderer() else { return nil }
        renderer = created
        return created
    }

    /// Starts consuming media. Call after `attach(coordinator:)` /
    /// `makeRenderer()` and when the session becomes active.
    public func start(with params: SessionParams) {
        guard !started else { return }
        cleanedUp = false
        started = true
        suspended = false
        mediaHalted = false
        currentParams = params

        videoConfigAnnexB = nil
        hasVideoConfig = false
        audioConfigASC = nil
        audioConfigured = false
        audioDisabled = false
        awaitingKeyframe = false
        syncClock.reset()
        pendingAudio.removeAll()
        videoConfigDeadline = nil
        audioConfigDeadline = nil
        reopenAttempts = 0
        videoReopenInFlight = false
        terminalFailureEmitted = false

        let player = audioPlayerFactory()
        audioPlayer = player
        do {
            try player.start()
            audioPlayerState = .running
        } catch {
            disableAudio(reason: "audio_start_failed")
        }

        let now = clock.now
        if !hasVideoConfig {
            videoConfigDeadline = now + videoConfigTimeout
        }
        if !audioConfigured && !audioDisabled {
            audioConfigDeadline = now + audioConfigTimeout
        }

        startMediaTasksIfNeeded()
    }

    /// Stops consumption and releases all media resources; configuration is
    /// cleared so a later `start(with:)` begins from a clean session.
    public func stop() {
        guard !cleanedUp else { return }
        cleanedUp = true
        started = false
        suspended = false
        mediaHalted = true

        cancelMediaTasks()

        audioPlayer?.stop()
        audioPlayer = nil
        audioPlayerState = .stopped

        renderer?.invalidate()
        renderer = nil

        videoDecoder.invalidate()
        audioDecoder.invalidate()

        videoConfigAnnexB = nil
        hasVideoConfig = false
        audioConfigASC = nil
        audioConfigured = false
        audioDisabled = false
        awaitingKeyframe = false
        syncClock.reset()
        pendingAudio.removeAll()
        videoConfigDeadline = nil
        audioConfigDeadline = nil
        reopenAttempts = 0
        videoReopenInFlight = false
        terminalFailureEmitted = false
        currentParams = nil
    }

    // MARK: - Task lifecycle

    private func startMediaTasksIfNeeded() {
        startVideoTaskIfNeeded()
        startAudioTaskIfNeeded()
        startTickerTaskIfNeeded()
    }

    private func restartMediaConsumers() {
        videoTask?.cancel()
        videoTask = nil
        audioTask?.cancel()
        audioTask = nil
        startVideoTaskIfNeeded()
        startAudioTaskIfNeeded()
    }

    private func startVideoTaskIfNeeded() {
        guard started, !suspended, !mediaHalted, videoTask == nil, let stream = videoStream else { return }
        videoTask = Task { @MainActor [weak self] in
            var iterator = stream.makeAsyncIterator()
            while !Task.isCancelled {
                guard let frame = await iterator.next() else { break }
                guard let self else { break }
                guard !Task.isCancelled else { break }
                await self.processVideoFrame(frame)
            }
        }
    }

    private func startAudioTaskIfNeeded() {
        guard started, !suspended, !mediaHalted, audioTask == nil, let stream = audioStream else { return }
        audioTask = Task { @MainActor [weak self] in
            var iterator = stream.makeAsyncIterator()
            while !Task.isCancelled {
                guard let packet = await iterator.next() else { break }
                guard let self else { break }
                guard !Task.isCancelled else { break }
                self.processAudioPacket(packet)
            }
        }
    }

    private func startTickerTaskIfNeeded() {
        guard started, !suspended, !mediaHalted, tickerTask == nil else { return }
        let ticker = ticker
        let interval = tickInterval
        tickerTask = Task { @MainActor [weak self] in
            var iterator = ticker.ticks(interval: interval).makeAsyncIterator()
            while !Task.isCancelled {
                guard await iterator.next() != nil else { break }
                guard let self else { break }
                guard !Task.isCancelled else { break }
                await self.handleTick()
            }
        }
    }

    private func cancelMediaTasks() {
        videoTask?.cancel()
        videoTask = nil
        audioTask?.cancel()
        audioTask = nil
        tickerTask?.cancel()
        tickerTask = nil
    }

    // MARK: - Phase handling

    /// Applies an authoritative session phase. `SessionController` is the sole
    /// consumer of `SessionCoordinator.phaseStream` and forwards each phase here
    /// so two AsyncStream iterators never steal phase transitions from each other.
    public func handlePhase(_ phase: SessionPhase) {
        guard started else { return }
        switch phase {
        case .active(let params):
            guard !mediaHalted else { return }
            currentParams = params
            suspended = false
            resumeAudioIfNeeded()
            startMediaTasksIfNeeded()
            if !hasVideoConfig && !videoReopenInFlight {
                videoConfigDeadline = clock.now + videoConfigTimeout
            }
            if !audioConfigured && !audioDisabled {
                audioConfigDeadline = clock.now + audioConfigTimeout
            }

        case .suspended:
            guard !mediaHalted else { return }
            suspended = true
            // Keep the single AsyncStream iterator alive (cancelling and
            // recreating it would let the old iterator steal the next frame);
            // the consumer loops drop everything while suspended.
            if !audioDisabled && audioPlayerState == .running {
                audioPlayer?.pause()
                audioPlayerState = .paused
            }
            renderer?.flush()
            pendingAudio.removeAll()
            syncClock.reset()
            videoConfigDeadline = nil
            audioConfigDeadline = nil

        case .closed, .failed:
            mediaHalted = true
            suspended = false
            cancelMediaTasks()
            audioPlayer?.stop()
            audioPlayerState = .stopped
            renderer?.flush()
            pendingAudio.removeAll()
            videoConfigDeadline = nil
            audioConfigDeadline = nil

        case .idle, .creating, .preparing, .connectingMedia, .reconnecting:
            break
        }
    }

    private func resumeAudioIfNeeded() {
        guard !audioDisabled,
              audioPlayerState == .paused,
              let audioPlayer else { return }
        do {
            try audioPlayer.resume()
            audioPlayerState = .running
        } catch {
            disableAudio(reason: "audio_resume_failed")
        }
    }

    // MARK: - Video pipeline

    private func processVideoFrame(_ frame: EncodedFrame) async {
        guard started, !mediaHalted, !suspended else { return }

        if frame.config {
            handleVideoConfig(frame.data)
            return
        }

        if videoReopenInFlight {
            return
        }

        guard hasVideoConfig else {
            await handleVideoConfigMissing()
            return
        }

        guard renderer != nil else {
            return
        }

        if awaitingKeyframe && !frame.keyframe {
            return
        }

        let decodeStart = clock.now
        do {
            let decoded = try videoDecoder.decode(frame: frame)
            let elapsed = max(0, clock.now - decodeStart)
            let micros = UInt64((elapsed * 1_000_000).rounded())
            callbacks.recordDecode(micros)

            if awaitingKeyframe && frame.keyframe {
                awaitingKeyframe = false
            }
            if let decoded {
                handleDecodedFrame(pixelBuffer: decoded, ptsMicros: frame.ptsMicros)
            }
        } catch {
            handleDecodeError()
        }
    }

    private func handleVideoConfig(_ data: Data) {
        guard started, !mediaHalted else { return }
        do {
            try videoDecoder.configure(configAnnexB: data)
            videoConfigAnnexB = data
            hasVideoConfig = true
            videoConfigDeadline = nil
            reopenAttempts = 0
            terminalFailureEmitted = false
        } catch {
            // Leave `hasVideoConfig` false so the timeout / next data frame
            // follows the bounded reopen path.
        }
    }

    private func handleDecodedFrame(pixelBuffer: CVPixelBuffer, ptsMicros: Int64) {
        guard started, !mediaHalted, !suspended else { return }
        guard let renderer else { return }

        let needsAnchor = !syncClock.isAnchored
        if needsAnchor {
            syncClock.anchor(videoPtsMicros: ptsMicros, hostTime: clock.now)
        }

        renderer.enqueue(pixelBuffer: pixelBuffer, ptsMicros: ptsMicros)
        callbacks.recordPresentedFrame()

        if needsAnchor {
            drainPendingAudio()
        }
    }

    private func handleDecodeError() {
        guard started, !mediaHalted, !suspended else { return }
        awaitingKeyframe = true
        callbacks.requestKeyframe()
    }

    private func handleVideoConfigMissing() async {
        guard started, !mediaHalted, !suspended, !hasVideoConfig, !videoReopenInFlight else {
            return
        }

        guard reopenAttempts < maxReopenAttempts else {
            emitTerminalVideoConfigFailure()
            return
        }

        reopenAttempts += 1
        emit(.videoConfigMissing)
        videoReopenInFlight = true
        videoConfigDeadline = nil

        await callbacks.reopenSession()

        videoReopenInFlight = false
        guard started, !mediaHalted, !suspended else { return }
        if !hasVideoConfig {
            videoConfigDeadline = clock.now + videoConfigTimeout
        }
        resetAudioForReopenedSession()
    }

    private func emitTerminalVideoConfigFailure() {
        guard !terminalFailureEmitted else { return }
        terminalFailureEmitted = true
        emit(.terminalError(
            code: Self.videoConfigMissingCode,
            message: Self.videoConfigMissingMessage
        ))

        mediaHalted = true
        suspended = false
        cancelMediaTasks()
        audioPlayer?.stop()
        audioPlayerState = .stopped
        renderer?.flush()
        pendingAudio.removeAll()
        videoConfigDeadline = nil
        audioConfigDeadline = nil
    }

    // MARK: - Audio pipeline

    private func processAudioPacket(_ packet: AudioPacket) {
        guard started, !mediaHalted, !suspended else { return }

        if packet.config {
            guard !audioDisabled else { return }
            do {
                try audioDecoder.configure(asc: packet.payload)
                audioConfigASC = packet.payload
                audioConfigured = true
                audioConfigDeadline = nil
            } catch {
                disableAudio(reason: "audio_config_invalid")
            }
            return
        }

        guard !audioDisabled else { return }
        guard audioConfigured else {
            disableAudio(reason: "audio_config_missing")
            return
        }

        do {
            guard let buffer = try audioDecoder.decode(packet: packet) else { return }
            enqueueDecodedAudio(buffer: buffer, ptsMicros: packet.ptsMicros)
        } catch {
            // A missing or undecodable packet skips ahead; the next packet's
            // PTS advances the timeline without blocking or retransmitting.
        }
    }

    private func enqueueDecodedAudio(buffer: AVAudioPCMBuffer, ptsMicros: Int64) {
        guard started, !mediaHalted, !suspended, !audioDisabled else { return }
        guard syncClock.isAnchored else {
            pendingAudio.append(PendingAudio(buffer: buffer, ptsMicros: ptsMicros))
            if pendingAudio.count > jitterBufferCapacity {
                pendingAudio.removeFirst(pendingAudio.count - jitterBufferCapacity)
            }
            return
        }
        scheduleDecodedAudio(buffer: buffer, ptsMicros: ptsMicros, now: clock.now)
    }

    private func scheduleDecodedAudio(
        buffer: AVAudioPCMBuffer,
        ptsMicros: Int64,
        now: TimeInterval
    ) {
        guard let targetHost = syncClock.hostTime(forPtsMicros: ptsMicros) else { return }
        // If the audio clock is more than maximumAudioLead ahead of the host
        // (PTS drift or constant offset), discarding all packets leaves audio mute
        // forever because the lead does not decrease over time. Scheduling
        // immediately recovers audio without blocking.
        if targetHost - now > maximumAudioLead {
            audioPlayer?.schedule(buffer: buffer, atHostTime: now)
            return
        }
        audioPlayer?.schedule(buffer: buffer, atHostTime: targetHost)
    }

    private func drainPendingAudio() {
        guard !pendingAudio.isEmpty else { return }
        let pending = pendingAudio
        pendingAudio.removeAll()
        let now = clock.now
        for item in pending {
            guard started, !mediaHalted, !suspended, !audioDisabled else { break }
            scheduleDecodedAudio(buffer: item.buffer, ptsMicros: item.ptsMicros, now: now)
        }
    }

    private func disableAudio(reason: String) {
        guard !audioDisabled else { return }
        audioDisabled = true
        audioConfigured = false
        audioConfigDeadline = nil
        pendingAudio.removeAll()
        audioPlayer?.stop()
        audioPlayerState = .stopped
        emit(.audioDisabled(reason: reason))
    }

    private func resetAudioForReopenedSession() {
        pendingAudio.removeAll()
        guard audioDisabled else {
            if !audioConfigured {
                audioConfigDeadline = clock.now + audioConfigTimeout
            }
            return
        }

        audioDisabled = false
        audioConfigured = false
        audioConfigASC = nil
        audioConfigDeadline = clock.now + audioConfigTimeout
        audioPlayerState = .stopped
        if let audioPlayer {
            do {
                try audioPlayer.start()
                audioPlayerState = .running
            } catch {
                disableAudio(reason: "audio_start_failed")
            }
        }
    }

    // MARK: - Timeout handling

    private func handleTick() async {
        guard started, !mediaHalted, !suspended else { return }

        if !hasVideoConfig,
           let deadline = videoConfigDeadline,
           clock.now >= deadline,
           !videoReopenInFlight {
            await handleVideoConfigMissing()
        }

        guard started, !mediaHalted, !suspended else { return }

        if !audioConfigured,
           !audioDisabled,
           let deadline = audioConfigDeadline,
           clock.now >= deadline {
            disableAudio(reason: "audio_config_timeout")
        }
    }

    // MARK: - Events

    private func emit(_ event: PlaybackEvent) {
        eventContinuation.yield(event)
    }
}

private struct UncheckedPixelBuffer: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer

    init(pixelBuffer: CVPixelBuffer) {
        self.pixelBuffer = pixelBuffer
    }
}
