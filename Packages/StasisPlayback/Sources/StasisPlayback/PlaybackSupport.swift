import AVFoundation
import CoreVideo
import Foundation
import StasisMedia
import StasisProtocol

#if canImport(Darwin)
import Darwin
#endif

/// Observable playback events emitted by `PlaybackController`.
public enum PlaybackEvent: Equatable, Sendable {
    /// Audio was disabled for this session; video keeps playing.
    case audioDisabled(reason: String)
    /// A video config frame (SPS/PPS) is required but was not received.
    case videoConfigMissing
    /// Playback reached a terminal failure and will not retry.
    case terminalError(code: String, message: String)
}

/// Closures through which playback reports stats and requests control-plane
/// actions. `PlaybackController.attach(coordinator:)` wires these to
/// `SessionCoordinator`.
public struct PlaybackCallbacks: Sendable {
    public var recordDecode: @Sendable (UInt64) -> Void
    public var recordPresentedFrame: @Sendable () -> Void
    public var requestKeyframe: @Sendable () -> Void
    public var reopenSession: @Sendable () async -> Void

    public init(
        recordDecode: @escaping @Sendable (UInt64) -> Void = { _ in },
        recordPresentedFrame: @escaping @Sendable () -> Void = {},
        requestKeyframe: @escaping @Sendable () -> Void = {},
        reopenSession: @escaping @Sendable () async -> Void = {}
    ) {
        self.recordDecode = recordDecode
        self.recordPresentedFrame = recordPresentedFrame
        self.requestKeyframe = requestKeyframe
        self.reopenSession = reopenSession
    }
}

/// Time source used for sync anchoring, playback deadlines and audio
/// scheduling. The production implementation is monotonic host uptime.
public protocol PlaybackClock: Sendable {
    var now: TimeInterval { get }
}

public struct SystemPlaybackClock: PlaybackClock, Sendable {
    public init() {}

    public var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}

/// Periodic tick source that drives config-missing deadlines. Tests can
/// inject a manual ticker so timeouts are deterministic without real sleeps.
public protocol PlaybackTicker: Sendable {
    func ticks(interval: TimeInterval) -> AsyncStream<TimeInterval>
}

public struct SystemPlaybackTicker: PlaybackTicker, Sendable {
    public init() {}

    public func ticks(interval: TimeInterval) -> AsyncStream<TimeInterval> {
        let nanoseconds = UInt64(max(0.001, interval) * 1_000_000_000)
        return AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: nanoseconds)
                    } catch {
                        break
                    }
                    guard !Task.isCancelled else { break }
                    continuation.yield(ProcessInfo.processInfo.systemUptime)
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }
}

// MARK: - Injectable media seams

/// Decoder seam used by `PlaybackController`. `VideoDecoderPipeline`
/// conforms in production; tests inject a deterministic fake.
public protocol PlaybackVideoDecoding: AnyObject, Sendable {
    func configure(configAnnexB: Data) throws
    func decode(frame: EncodedFrame) throws -> CVPixelBuffer?
    func invalidate()
}

/// Renderer seam used by `PlaybackController`. `MetalVideoRenderer` conforms
/// in production; tests inject a deterministic fake.
public protocol PlaybackVideoRendering: AnyObject, Sendable {
    func enqueue(pixelBuffer: CVPixelBuffer, ptsMicros: Int64)
    func flush()
    func invalidate()
}

/// Audio decoder seam used by `PlaybackController`. `AudioDecoderPipeline`
/// conforms in production; tests inject a deterministic fake.
public protocol PlaybackAudioDecoding: AnyObject, Sendable {
    func configure(asc: Data) throws
    func decode(packet: AudioPacket) throws -> AVAudioPCMBuffer?
    func invalidate()
}

/// Audio output seam. The production implementation drives
/// `AVAudioEngine` + `AVAudioPlayerNode`; tests inject a fake that records
/// scheduled buffers and their target host times.
public protocol AudioPlaying: AnyObject, Sendable {
    func start() throws
    func pause()
    func resume() throws
    func stop()
    func schedule(buffer: AVAudioPCMBuffer, atHostTime hostTime: TimeInterval)
}

extension VideoDecoderPipeline: PlaybackVideoDecoding {}
extension MetalVideoRenderer: PlaybackVideoRendering {}
extension AudioDecoderPipeline: PlaybackAudioDecoding {}

// MARK: - AVFoundation audio player

/// Real `AudioPlaying` backed by `AVAudioEngine` and a single
/// `AVAudioPlayerNode`, configured for 48 kHz stereo float PCM.
public final class AVAudioEngineAudioPlayer: AudioPlaying, @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.stasis.playback.audio-engine")
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let clock: any PlaybackClock
    private let format: AVAudioFormat?

    private var attached = false
    private var configObserver: NSObjectProtocol?

    public init(clock: any PlaybackClock = SystemPlaybackClock()) {
        self.clock = clock
        self.format = AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        )
        self.configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.recoverAfterConfigurationChange()
        }
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    public func start() throws {
        try queue.sync {
            try configureSessionLocked()
            try startEngineLocked()
            player.play()
        }
    }

    public func pause() {
        queue.async { [self] in
            pauseLocked()
        }
    }

    public func resume() throws {
        try queue.sync {
            try configureSessionLocked()
            try startEngineLocked()
            player.play()
        }
    }

    public func stop() {
        queue.async { [self] in
            pauseLocked()
        }
    }

    public func schedule(buffer: AVAudioPCMBuffer, atHostTime hostTime: TimeInterval) {
        let box = AudioBufferBox(buffer: buffer)
        queue.async { [self] in
            if !engine.isRunning {
                do {
                    try configureSessionLocked()
                    try restartEngineGraphLocked()
                } catch {
                    return
                }
            }
            let buffer = box.buffer
            let delay = max(0, hostTime - clock.now)
            if delay > 0.001 {
                let hostTicks = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: delay)
                player.scheduleBuffer(
                    buffer,
                    at: AVAudioTime(hostTime: hostTicks),
                    options: [],
                    completionHandler: nil
                )
            } else {
                player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            }
            if !player.isPlaying {
                player.play()
            }
        }
    }

    // MARK: - Queue-confined helpers

    private func pauseLocked() {
        player.stop()
        if engine.isRunning {
            engine.stop()
        }
        deactivateSessionLocked()
    }

    private func recoverAfterConfigurationChange() {
        queue.async { [self] in
            player.stop()
            if engine.isRunning {
                engine.stop()
            }
            do {
                try configureSessionLocked()
                try restartEngineGraphLocked()
            } catch {
                // If the engine cannot be rebuilt, the next schedule
                // tries again; video keeps going without hanging.
            }
        }
    }

    private func restartEngineGraphLocked() throws {
        guard let format else {
            throw MediaError.decoderInitFailed
        }
        if attached {
            engine.disconnectNodeOutput(player)
            engine.detach(player)
            attached = false
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        attached = true
        if !engine.isRunning {
            try engine.start()
        }
        player.play()
    }

    private func startEngineLocked() throws {
        guard let format else {
            throw MediaError.decoderInitFailed
        }
        if !attached {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.prepare()
            attached = true
        }
        if !engine.isRunning {
            try engine.start()
        }
    }

    private func configureSessionLocked() throws {
        #if os(iOS) || os(tvOS) || os(visionOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.010)
        try session.setActive(true)
        #endif
    }

    private func deactivateSessionLocked() {
        #if os(iOS) || os(tvOS) || os(visionOS)
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
        #endif
    }
}

private struct AudioBufferBox: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}
