import AVFoundation
import CoreVideo
import Foundation
import StasisPlayback
import StasisProtocol
import StasisTransport

/// Headless video sink: counts decoded/presented frames and remembers the last
/// PTS without touching Metal.
final class HeadlessVideoRenderer: PlaybackVideoRendering, @unchecked Sendable {
    private let lock = NSLock()
    private var decodedFrames = 0
    private var presentedFrames = 0
    private var lastPTSMicros: Int64?

    func enqueue(pixelBuffer: CVPixelBuffer, ptsMicros: Int64) {
        lock.lock()
        defer { lock.unlock() }
        decodedFrames += 1
        presentedFrames += 1
        lastPTSMicros = ptsMicros
    }

    func flush() {}

    func invalidate() {}

    func snapshot() -> (decoded: Int, presented: Int, lastPTS: Int64?) {
        lock.lock()
        defer { lock.unlock() }
        return (decodedFrames, presentedFrames, lastPTSMicros)
    }
}

/// Silent/no-op audio sink that counts scheduled PCM buffers.
final class SilentAudioPlayer: AudioPlaying, @unchecked Sendable {
    private let lock = NSLock()
    private var scheduledBuffers = 0

    func start() throws {}

    func pause() {}

    func resume() throws {}

    func stop() {}

    func schedule(buffer: AVAudioPCMBuffer, atHostTime hostTime: TimeInterval) {
        lock.lock()
        scheduledBuffers += 1
        lock.unlock()
    }

    func snapshot() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return scheduledBuffers
    }
}

enum SessionPhaseFormat {
    static func name(_ phase: SessionPhase) -> String {
        switch phase {
        case .idle:
            return "idle"
        case .creating:
            return "creating"
        case .preparing:
            return "preparing"
        case .connectingMedia:
            return "connectingMedia"
        case .active:
            return "active"
        case .suspended:
            return "suspended"
        case .reconnecting:
            return "reconnecting"
        case .closed:
            return "closed"
        case .failed:
            return "failed"
        }
    }

    static func detail(_ phase: SessionPhase) -> String {
        switch phase {
        case .idle:
            return "idle"
        case .creating:
            return "creating"
        case .preparing:
            return "preparing"
        case .connectingMedia:
            return "connectingMedia"
        case .active(let params):
            return "active \(params.width)x\(params.height)@\(params.fps) "
                + "\(params.video_codec)/\(params.video_bitrate_kbps)kbps \(params.audio_codec)"
        case .suspended(let reason):
            if let reason {
                return "suspended (\(reason))"
            }
            return "suspended"
        case .reconnecting(let attempt):
            return "reconnecting attempt=\(attempt)"
        case .closed(let reason):
            if let reason {
                return "closed (\(reason))"
            }
            return "closed"
        case .failed(let code, let message):
            return "failed \(code): \(message)"
        }
    }
}

struct StatsSnapshotReport: Encodable, Sendable {
    let rtt_us: UInt32
    let decode_us: UInt32
    let loss_permille: UInt16
    let fps_x100: UInt16

    init(_ snapshot: StatsSnapshot) {
        self.rtt_us = snapshot.rttUS
        self.decode_us = snapshot.decodeUS
        self.loss_permille = snapshot.lossPermille
        self.fps_x100 = snapshot.fpsX100
    }
}

struct SessionReport: Encodable, Sendable {
    let ok: Bool
    let phases_observed: [String]
    let video_frames_decoded: Int
    let video_frames_presented: Int
    let last_pts_micros: Int64?
    let audio_buffers_scheduled: Int
    let audio_disabled_count: Int
    let audio_disabled_events: [String]
    let stats_snapshot: StatsSnapshotReport?
    let stats_snapshots: Int
    let rtt_us: UInt32
    let resume_ok: Bool
    let final_phase: String
    let closed_reason: String?
    let elapsed_seconds: Double
    let error: CLIErrorReport?
}

enum SessionReportFormatter {
    static func humanLines(_ report: SessionReport) -> [String] {
        var lines: [String] = []
        let phases = report.phases_observed.isEmpty
            ? "none"
            : report.phases_observed.joined(separator: " -> ")
        lines.append("phases_observed: \(phases)")
        lines.append("video_frames_decoded: \(report.video_frames_decoded)")
        lines.append("video_frames_presented: \(report.video_frames_presented)")
        if let pts = report.last_pts_micros {
            lines.append("last_pts_micros: \(pts)")
        } else {
            lines.append("last_pts_micros: none")
        }
        lines.append("audio_buffers_scheduled: \(report.audio_buffers_scheduled)")
        lines.append("audio_disabled_count: \(report.audio_disabled_count)")
        let disabledEvents = report.audio_disabled_events.isEmpty
            ? "none"
            : report.audio_disabled_events.joined(separator: ", ")
        lines.append("audio_disabled_events: \(disabledEvents)")
        if let stats = report.stats_snapshot {
            lines.append(
                "stats_snapshot: rtt_us=\(stats.rtt_us) decode_us=\(stats.decode_us) "
                    + "loss_permille=\(stats.loss_permille) fps_x100=\(stats.fps_x100)"
            )
        } else {
            lines.append("stats_snapshot: none")
        }
        lines.append("stats_snapshots: \(report.stats_snapshots)")
        lines.append("rtt_us: \(report.rtt_us)")
        lines.append("resume_ok: \(report.resume_ok)")
        lines.append("final_phase: \(report.final_phase)")
        lines.append("closed_reason: \(report.closed_reason ?? "none")")
        lines.append(String(format: "elapsed_seconds: %.3f", report.elapsed_seconds))
        lines.append("ok: \(report.ok)")
        return lines
    }
}

@MainActor
final class SessionTracker {
    struct Failure: Sendable {
        let code: String
        let message: String
    }

    private let output: OutputWriter
    private(set) var phases: [String] = []
    private(set) var currentPhase: SessionPhase = .idle
    private(set) var reachedActive = false
    private(set) var closed = false
    private(set) var closedReason: String?
    private(set) var failed: Failure?
    private(set) var playbackTerminalError: Failure?
    private(set) var audioDisabledReasons: [String] = []
    private(set) var videoConfigMissingCount = 0
    private(set) var statsSnapshots: [StatsSnapshot] = []
    private(set) var lastStats: StatsSnapshot?
    private(set) var maxRTTUS: UInt32 = 0

    init(output: OutputWriter) {
        self.output = output
    }

    var isTerminal: Bool {
        failed != nil || closed
    }

    func recordPhase(_ phase: SessionPhase) {
        guard phase != currentPhase else { return }
        currentPhase = phase
        phases.append(SessionPhaseFormat.name(phase))
        output.log("phase: \(SessionPhaseFormat.detail(phase))")
        switch phase {
        case .active:
            reachedActive = true
        case .closed(let reason):
            closed = true
            closedReason = reason
        case .failed(let code, let message):
            failed = Failure(code: code, message: message)
        default:
            break
        }
    }

    func recordAudioDisabled(_ reason: String) {
        audioDisabledReasons.append(reason)
        output.log("playback: audioDisabled(\(reason))")
    }

    func recordVideoConfigMissing() {
        videoConfigMissingCount += 1
        output.log("playback: videoConfigMissing")
    }

    func recordPlaybackTerminalError(code: String, message: String) {
        playbackTerminalError = Failure(code: code, message: message)
        output.log("playback: terminalError(\(code): \(message))")
    }

    func recordStats(_ snapshot: StatsSnapshot) {
        statsSnapshots.append(snapshot)
        lastStats = snapshot
        if snapshot.rttUS > maxRTTUS {
            maxRTTUS = snapshot.rttUS
        }
    }
}

@MainActor
enum SessionHarness {
    static func run(
        context: APIContext,
        options: ParsedOptions,
        output: OutputWriter
    ) async -> Int32 {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let package = options.positionals[0]
        let seconds = options.seconds ?? 8
        let waitTimeout = options.timeout ?? 30
        do {
            return try await execute(
                context: context,
                package: package,
                seconds: seconds,
                waitTimeout: waitTimeout,
                output: output,
                startedAt: startedAt
            )
        } catch {
            let cliError = CLIErrorMapper.map(error)
            output.reportError(cliError)
            return 1
        }
    }

    private static func execute(
        context: APIContext,
        package: String,
        seconds: TimeInterval,
        waitTimeout: TimeInterval,
        output: OutputWriter,
        startedAt: TimeInterval
    ) async throws -> Int32 {
        let status = try await context.api.status()
        let instanceID = status.default_instance_id
        let app = try await resolveApp(
            context: context,
            instanceID: instanceID,
            package: package
        )

        let coordinator = SessionCoordinator(
            profile: context.profile,
            token: context.token,
            api: context.api,
            cachedStatus: status
        )
        let renderer = HeadlessVideoRenderer()
        let audioPlayer = SilentAudioPlayer()
        let playback = PlaybackController(
            renderer: renderer,
            audioPlayerFactory: { audioPlayer }
        )
        let tracker = SessionTracker(output: output)

        playback.attach(coordinator: coordinator)

        let playbackEventsTask = Task { @MainActor in
            for await event in playback.events {
                switch event {
                case .audioDisabled(let reason):
                    tracker.recordAudioDisabled(reason)
                case .videoConfigMissing:
                    tracker.recordVideoConfigMissing()
                case .terminalError(let code, let message):
                    tracker.recordPlaybackTerminalError(code: code, message: message)
                }
            }
        }

        let statsTask = Task { @MainActor in
            for await snapshot in coordinator.statsStream {
                tracker.recordStats(snapshot)
            }
        }

        let phaseObserver = Task { @MainActor in
            var playbackStarted = false
            for await phase in coordinator.phaseStream {
                tracker.recordPhase(phase)
                if case .active(let params) = phase, !playbackStarted {
                    playbackStarted = true
                    playback.start(with: params)
                }
                playback.handlePhase(phase)
            }
        }

        await Task.yield()
        let openTask = Task { await coordinator.open(app: app) }

        let activeDeadline = ProcessInfo.processInfo.systemUptime + waitTimeout
        while !tracker.reachedActive && tracker.failed == nil && !tracker.closed {
            if ProcessInfo.processInfo.systemUptime >= activeDeadline {
                break
            }
            try? await Task<Never, Never>.sleep(nanoseconds: 20_000_000)
        }
        if !tracker.reachedActive {
            openTask.cancel()
            _ = await openTask.value
        } else {
            _ = await openTask.value
        }

        var resumeOK = false
        var failure: CLIError?

        if tracker.reachedActive {
            let runDeadline = ProcessInfo.processInfo.systemUptime + seconds

            let activePhase = await coordinator.phase
            if case .active = activePhase {
                output.log("input: text \"stasis-cli\"")
                await coordinator.text("stasis-cli")
                let afterText = await coordinator.phase
                if case .active = afterText {
                    output.log("input: key 4 down/up")
                    await coordinator.key(keycode: 4, down: true)
                    await coordinator.key(keycode: 4, down: false)
                }
            }

            while ProcessInfo.processInfo.systemUptime < runDeadline {
                await refreshPhase(coordinator: coordinator, tracker: tracker)
                if tracker.isTerminal || tracker.playbackTerminalError != nil {
                    break
                }
                try? await Task<Never, Never>.sleep(nanoseconds: 50_000_000)
            }
            await refreshPhase(coordinator: coordinator, tracker: tracker)

            if !tracker.isTerminal && tracker.playbackTerminalError == nil {
                await coordinator.suspendForBackground()
                await refreshPhase(coordinator: coordinator, tracker: tracker)

                let suspendUntil = ProcessInfo.processInfo.systemUptime + 1.0
                while ProcessInfo.processInfo.systemUptime < suspendUntil {
                    await refreshPhase(coordinator: coordinator, tracker: tracker)
                    if tracker.isTerminal {
                        break
                    }
                    try? await Task<Never, Never>.sleep(nanoseconds: 50_000_000)
                }

                if !tracker.isTerminal {
                    await coordinator.resumeFromBackground()
                    let grace = TimeInterval(status.limits.session_grace_seconds)
                    let resumeWait = grace > 0 ? min(waitTimeout, grace) : waitTimeout
                    let resumeDeadline = ProcessInfo.processInfo.systemUptime + resumeWait
                    while ProcessInfo.processInfo.systemUptime < resumeDeadline {
                        await refreshPhase(coordinator: coordinator, tracker: tracker)
                        let phase = await coordinator.phase
                        if case .active = phase {
                            tracker.recordPhase(phase)
                            resumeOK = true
                            break
                        }
                        if tracker.isTerminal {
                            break
                        }
                        try? await Task<Never, Never>.sleep(nanoseconds: 20_000_000)
                    }
                    await refreshPhase(coordinator: coordinator, tracker: tracker)
                    if !resumeOK {
                        let phase = await coordinator.phase
                        if case .active = phase {
                            tracker.recordPhase(phase)
                            resumeOK = true
                        }
                    }
                }
            }

            if let failed = tracker.failed {
                failure = .runtime(code: failed.code, message: failed.message)
            } else if let playbackFailure = tracker.playbackTerminalError {
                failure = .runtime(code: playbackFailure.code, message: playbackFailure.message)
            } else if tracker.closed {
                let suffix = tracker.closedReason.map { " (\($0))" } ?? ""
                failure = .runtime(
                    code: "session_closed",
                    message: "Session closed unexpectedly before close()\(suffix)"
                )
            } else if !resumeOK {
                failure = .runtime(
                    code: "resume_failed",
                    message: "Session did not return to active after resumeFromBackground()"
                )
            } else {
                await coordinator.close()
                await waitForClosed(coordinator: coordinator, tracker: tracker, timeout: 2.0)
                await refreshPhase(coordinator: coordinator, tracker: tracker)
                if let failed = tracker.failed {
                    failure = .runtime(code: failed.code, message: failed.message)
                } else if let playbackFailure = tracker.playbackTerminalError {
                    failure = .runtime(code: playbackFailure.code, message: playbackFailure.message)
                } else if !tracker.closed {
                    failure = .runtime(
                        code: "close_failed",
                        message: "Session did not transition to closed after close()"
                    )
                }
            }
        } else {
            if let failed = tracker.failed {
                failure = .runtime(code: failed.code, message: failed.message)
            } else if tracker.closed {
                let suffix = tracker.closedReason.map { " (\($0))" } ?? ""
                failure = .runtime(
                    code: "session_closed",
                    message: "Session closed before becoming active\(suffix)"
                )
            } else {
                failure = .runtime(
                    code: "session_timeout",
                    message: "Session did not reach active state within \(waitTimeout)s"
                )
            }
        }

        if failure != nil, tracker.failed == nil, !tracker.closed {
            await coordinator.close()
            await waitForClosed(coordinator: coordinator, tracker: tracker, timeout: 2.0)
            await refreshPhase(coordinator: coordinator, tracker: tracker)
        }

        playback.stop()
        await refreshPhase(coordinator: coordinator, tracker: tracker)
        await Task.yield()
        phaseObserver.cancel()
        playbackEventsTask.cancel()
        statsTask.cancel()
        await Task.yield()

        let rendererSnapshot = renderer.snapshot()
        let audioScheduled = audioPlayer.snapshot()
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startedAt)

        let report = SessionReport(
            ok: failure == nil,
            phases_observed: tracker.phases,
            video_frames_decoded: rendererSnapshot.decoded,
            video_frames_presented: rendererSnapshot.presented,
            last_pts_micros: rendererSnapshot.lastPTS,
            audio_buffers_scheduled: audioScheduled,
            audio_disabled_count: tracker.audioDisabledReasons.count,
            audio_disabled_events: tracker.audioDisabledReasons,
            stats_snapshot: tracker.lastStats.map(StatsSnapshotReport.init),
            stats_snapshots: tracker.statsSnapshots.count,
            rtt_us: tracker.maxRTTUS,
            resume_ok: resumeOK,
            final_phase: SessionPhaseFormat.name(tracker.currentPhase),
            closed_reason: tracker.closedReason,
            elapsed_seconds: elapsed,
            error: failure.map { CLIErrorReport(code: $0.code, message: $0.message) }
        )

        if output.jsonMode {
            guard let json = encodeJSONString(report) else {
                output.reportError(.runtime(code: "encode_error", message: "Could not encode report"))
                return 1
            }
            output.out(json)
        } else {
            for line in SessionReportFormatter.humanLines(report) {
                output.out(line)
            }
            if let failure {
                output.reportError(failure)
            }
        }

        return failure == nil ? 0 : 1
    }

    private static func resolveApp(
        context: APIContext,
        instanceID: UUID,
        package: String
    ) async throws -> App {
        do {
            return try await context.api.app(instanceID: instanceID, package: package)
        } catch let error as APIError {
            if case .server(let status, _, _, _) = error, status == 404 {
                return App(
                    instance_id: instanceID,
                    package: package,
                    label: package,
                    version_code: 0,
                    version_name: "",
                    icon_url: "",
                    size_bytes: nil,
                    installed_at: Date()
                )
            }
            throw error
        }
    }

    private static func refreshPhase(
        coordinator: SessionCoordinator,
        tracker: SessionTracker
    ) async {
        let phase = await coordinator.phase
        tracker.recordPhase(phase)
    }

    private static func waitForClosed(
        coordinator: SessionCoordinator,
        tracker: SessionTracker,
        timeout: TimeInterval
    ) async {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            await refreshPhase(coordinator: coordinator, tracker: tracker)
            if tracker.closed || tracker.failed != nil {
                return
            }
            try? await Task<Never, Never>.sleep(nanoseconds: 20_000_000)
        }
        await refreshPhase(coordinator: coordinator, tracker: tracker)
    }
}
