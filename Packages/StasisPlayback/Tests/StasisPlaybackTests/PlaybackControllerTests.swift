import AVFoundation
import CoreVideo
import Foundation
import Testing
import StasisMedia
import StasisPlayback
import StasisProtocol
import StasisTransport

// MARK: - Deterministic fakes

private final class TestClock: PlaybackClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ value: TimeInterval) {
        self.value = value
    }

    var now: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(by delta: TimeInterval) {
        lock.lock()
        value += delta
        lock.unlock()
    }
}

private final class TestTicker: PlaybackTicker, @unchecked Sendable {
    private let stream: AsyncStream<TimeInterval>
    private let continuation: AsyncStream<TimeInterval>.Continuation

    init() {
        var cont: AsyncStream<TimeInterval>.Continuation!
        self.stream = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    func ticks(interval: TimeInterval) -> AsyncStream<TimeInterval> {
        stream
    }

    func tick() {
        continuation.yield(0)
    }
}

private final class TestVideoDecoder: PlaybackVideoDecoding, @unchecked Sendable {
    var configuredPayloads: [Data] = []
    var decodedFrames: [EncodedFrame] = []
    var invalidateCount = 0
    var configureError: Error?
    var decodeError: Error?
    var returnsPixelBuffer: CVPixelBuffer?
    var onDecode: ((EncodedFrame) -> Void)?

    func configure(configAnnexB: Data) throws {
        if let configureError { throw configureError }
        configuredPayloads.append(configAnnexB)
    }

    func decode(frame: EncodedFrame) throws -> CVPixelBuffer? {
        decodedFrames.append(frame)
        onDecode?(frame)
        if let decodeError { throw decodeError }
        return returnsPixelBuffer
    }

    func invalidate() {
        invalidateCount += 1
    }
}

private final class TestRenderer: PlaybackVideoRendering, @unchecked Sendable {
    var enqueuedPTS: [Int64] = []
    var enqueuedPixelCount = 0
    var flushCount = 0
    var invalidateCount = 0

    func enqueue(pixelBuffer: CVPixelBuffer, ptsMicros: Int64) {
        enqueuedPTS.append(ptsMicros)
        enqueuedPixelCount += 1
    }

    func flush() {
        flushCount += 1
    }

    func invalidate() {
        invalidateCount += 1
    }
}

private final class TestAudioDecoder: PlaybackAudioDecoding, @unchecked Sendable {
    var configuredASC: [Data] = []
    var decodeCalls: [AudioPacket] = []
    var invalidateCount = 0
    var configureError: Error?

    func configure(asc: Data) throws {
        if let configureError { throw configureError }
        configuredASC.append(asc)
    }

    func decode(packet: AudioPacket) throws -> AVAudioPCMBuffer? {
        decodeCalls.append(packet)
        return makePCMBuffer()
    }

    func invalidate() {
        invalidateCount += 1
    }
}

private final class TestAudioPlayer: AudioPlaying, @unchecked Sendable {
    var startCount = 0
    var pauseCount = 0
    var resumeCount = 0
    var stopCount = 0
    var startError: Error?
    var scheduledHostTimes: [TimeInterval] = []
    var scheduledFrameLengths: [AVAudioFrameCount] = []

    func start() throws {
        startCount += 1
        if let startError { throw startError }
    }

    func pause() {
        pauseCount += 1
    }

    func resume() throws {
        resumeCount += 1
    }

    func stop() {
        stopCount += 1
    }

    func schedule(buffer: AVAudioPCMBuffer, atHostTime hostTime: TimeInterval) {
        scheduledHostTimes.append(hostTime)
        scheduledFrameLengths.append(buffer.frameLength)
    }
}

private final class TestCallbacks: @unchecked Sendable {
    var decodeMicros: [UInt64] = []
    var presentedCount = 0
    var keyframeRequests = 0
    var reopenCalls = 0

    func make() -> PlaybackCallbacks {
        PlaybackCallbacks(
            recordDecode: { [weak self] micros in
                self?.decodeMicros.append(micros)
            },
            recordPresentedFrame: { [weak self] in
                self?.presentedCount += 1
            },
            requestKeyframe: { [weak self] in
                self?.keyframeRequests += 1
            },
            reopenSession: { [weak self] in
                self?.reopenCalls += 1
            }
        )
    }
}

private final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [PlaybackEvent] = []

    var events: [PlaybackEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ event: PlaybackEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }
}

// MARK: - Helpers

private func makeStream<T>() -> (AsyncStream<T>, AsyncStream<T>.Continuation) {
    var continuation: AsyncStream<T>.Continuation!
    let stream = AsyncStream<T> { continuation = $0 }
    return (stream, continuation)
}

private func makePCMBuffer() -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
    buffer.frameLength = 1024
    return buffer
}

private func makePixelBuffer() -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        16,
        16,
        kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
        &buffer
    )
    precondition(status == kCVReturnSuccess)
    return buffer!
}

private func makeParams() -> SessionParams {
    SessionParams(
        width: 720,
        height: 1600,
        dpi: 320,
        fps: 30,
        video_codec: "h264",
        video_bitrate_kbps: 3000,
        audio_codec: "aac"
    )
}

private func videoConfigFrame(
    id: UInt32 = 0,
    payload: Data = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E])
) -> EncodedFrame {
    EncodedFrame(frameID: id, ptsMicros: 0, keyframe: false, config: true, data: payload)
}

private func videoDataFrame(
    id: UInt32,
    ptsMicros: Int64,
    keyframe: Bool = true
) -> EncodedFrame {
    EncodedFrame(
        frameID: id,
        ptsMicros: ptsMicros,
        keyframe: keyframe,
        config: false,
        data: Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88])
    )
}

private func audioConfigPacket(asc: Data = Data([0x11, 0x90])) -> AudioPacket {
    AudioPacket(ptsMicros: 0, config: true, payload: asc)
}

private func audioDataPacket(ptsMicros: Int64) -> AudioPacket {
    AudioPacket(ptsMicros: ptsMicros, config: false, payload: Data([0x21, 0x00]))
}

@MainActor
private func waitUntil(
    _ condition: @MainActor () -> Bool,
    iterations: Int = 10_000
) async -> Bool {
    for _ in 0..<iterations {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

@MainActor
private func settle(_ iterations: Int = 20) async {
    for _ in 0..<iterations {
        await Task.yield()
    }
}

@MainActor
private func expectEventually(
    _ description: String,
    _ condition: @MainActor () -> Bool
) async {
    let result = await waitUntil(condition)
    #expect(result, "Timed out waiting for \(description)")
}

// MARK: - Tests

@Suite("PlaybackController")
struct PlaybackControllerTests {
    @Test @MainActor
    func videoConfigThenFramesRenderWithPTSAndStats() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let clock = TestClock(100)
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        let renderer = TestRenderer()
        let callbacks = TestCallbacks()
        let player = TestAudioPlayer()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            callbacks: callbacks.make(),
            renderer: renderer,
            videoDecoder: decoder,
            audioDecoder: TestAudioDecoder(),
            audioPlayerFactory: { player },
            clock: clock,
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }

        controller.start(with: makeParams())
        let config = videoConfigFrame().data
        videoCont.yield(videoConfigFrame())

        await expectEventually("config configure") {
            decoder.configuredPayloads == [config]
        }
        #expect(renderer.enqueuedPTS.isEmpty)
        #expect(decoder.decodedFrames.isEmpty)

        decoder.onDecode = { _ in clock.advance(by: 0.002) }
        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_234_567, keyframe: true))

        await expectEventually("frame render") {
            renderer.enqueuedPTS.count == 1
        }
        #expect(renderer.enqueuedPTS == [1_234_567])
        #expect(renderer.enqueuedPixelCount == 1)
        #expect(callbacks.presentedCount == 1)
        #expect(callbacks.decodeMicros == [2_000])
        #expect(decoder.decodedFrames.map(\.ptsMicros) == [1_234_567])
        #expect(decoder.decodedFrames.count == 1)
    }

    @Test @MainActor
    func framesAreDroppedWithoutRenderer() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        let callbacks = TestCallbacks()
        let player = TestAudioPlayer()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            callbacks: callbacks.make(),
            renderer: nil,
            videoDecoder: decoder,
            audioDecoder: TestAudioDecoder(),
            audioPlayerFactory: { player },
            clock: TestClock(100),
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }

        controller.start(with: makeParams())
        videoCont.yield(videoConfigFrame())
        await expectEventually("first config") {
            decoder.configuredPayloads.count == 1
        }

        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_000_000, keyframe: true))
        videoCont.yield(videoConfigFrame(id: 1, payload: Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x01])))
        await expectEventually("second config, proving data frame was consumed") {
            decoder.configuredPayloads.count == 2
        }

        #expect(decoder.decodedFrames.isEmpty)
        #expect(callbacks.presentedCount == 0)
        #expect(callbacks.decodeMicros.isEmpty)
    }

    @Test @MainActor
    func decodeErrorRequestsKeyframeAndWaitsForKeyframe() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        decoder.decodeError = MediaError.decodeFailed
        let renderer = TestRenderer()
        let callbacks = TestCallbacks()
        let player = TestAudioPlayer()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            callbacks: callbacks.make(),
            renderer: renderer,
            videoDecoder: decoder,
            audioDecoder: TestAudioDecoder(),
            audioPlayerFactory: { player },
            clock: TestClock(100),
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }

        controller.start(with: makeParams())
        videoCont.yield(videoConfigFrame())
        await expectEventually("config") {
            decoder.configuredPayloads.count == 1
        }

        // First keyframe fails to decode -> request PLI and enter awaitKeyframe.
        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_000_000, keyframe: true))
        await expectEventually("requestKeyframe") {
            callbacks.keyframeRequests == 1
        }
        #expect(decoder.decodedFrames.count == 1)
        #expect(renderer.enqueuedPTS.isEmpty)

        // Non-key frames are dropped while awaiting a keyframe.
        videoCont.yield(videoDataFrame(id: 2, ptsMicros: 1_033_000, keyframe: false))
        videoCont.yield(videoConfigFrame(id: 1, payload: Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x02])))
        await expectEventually("non-key processed before re-config") {
            decoder.configuredPayloads.count == 2
        }
        #expect(decoder.decodedFrames.count == 1)
        #expect(renderer.enqueuedPTS.isEmpty)

        // A successful keyframe clears awaitKeyframe and renders.
        decoder.decodeError = nil
        videoCont.yield(videoDataFrame(id: 3, ptsMicros: 2_000_000, keyframe: true))
        await expectEventually("keyframe rendered") {
            renderer.enqueuedPTS.count == 1
        }
        #expect(renderer.enqueuedPTS == [2_000_000])
        #expect(decoder.decodedFrames.count == 2)

        // Dependent frames decode again after the keyframe.
        videoCont.yield(videoDataFrame(id: 4, ptsMicros: 2_033_000, keyframe: false))
        await expectEventually("dependent frame rendered") {
            renderer.enqueuedPTS.count == 2
        }
        #expect(renderer.enqueuedPTS == [2_000_000, 2_033_000])
        #expect(callbacks.keyframeRequests == 1)
    }

    @Test @MainActor
    func missingVideoConfigTimeoutReopensAtMostTwiceThenFails() async {
        let (videoStream, _): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let clock = TestClock(1_000)
        let ticker = TestTicker()
        let callbacks = TestCallbacks()
        let player = TestAudioPlayer()
        let events = EventRecorder()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            callbacks: callbacks.make(),
            videoDecoder: TestVideoDecoder(),
            audioDecoder: TestAudioDecoder(),
            audioPlayerFactory: { player },
            clock: clock,
            ticker: ticker,
            videoConfigTimeout: 3.0,
            audioConfigTimeout: 100
        )
        defer { controller.stop() }
        let eventStream = controller.events
        let eventTask = Task.detached {
            for await event in eventStream { events.append(event) }
        }
        defer { eventTask.cancel() }

        controller.start(with: makeParams())

        // First 3 s window -> reopen attempt 1.
        clock.advance(by: 3.1)
        ticker.tick()
        await expectEventually("first reopen") { callbacks.reopenCalls == 1 }
        await expectEventually("first event") { events.events.count == 1 }
        #expect(events.events == [.videoConfigMissing])
        await settle()

        // Timeout reset -> reopen attempt 2.
        clock.advance(by: 3.1)
        ticker.tick()
        await expectEventually("second reopen") { callbacks.reopenCalls == 2 }
        await expectEventually("second event") { events.events.count == 2 }
        #expect(events.events == [.videoConfigMissing, .videoConfigMissing])
        await settle()

        // Timeout reset again -> no more reopen calls, terminal error.
        clock.advance(by: 3.1)
        ticker.tick()
        await expectEventually("terminal error event") { events.events.count == 3 }
        #expect(events.events[2] == .terminalError(
            code: "video_config_missing",
            message: "Missing video config"
        ))
        await settle()
        #expect(callbacks.reopenCalls == 2)
        #expect(player.stopCount >= 1)

        // No loop: further ticks / time do nothing.
        clock.advance(by: 20)
        ticker.tick()
        await settle(50)
        #expect(callbacks.reopenCalls == 2)
        #expect(events.events.count == 3)
    }

    @Test @MainActor
    func dataFrameWithoutVideoConfigTriggersBoundedReopenAndTerminalError() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let callbacks = TestCallbacks()
        let events = EventRecorder()
        let player = TestAudioPlayer()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            callbacks: callbacks.make(),
            videoDecoder: TestVideoDecoder(),
            audioDecoder: TestAudioDecoder(),
            audioPlayerFactory: { player },
            clock: TestClock(500),
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }
        let eventStream = controller.events
        let eventTask = Task.detached {
            for await event in eventStream { events.append(event) }
        }
        defer { eventTask.cancel() }

        controller.start(with: makeParams())

        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_000_000, keyframe: true))
        await expectEventually("first immediate reopen") { callbacks.reopenCalls == 1 }
        await expectEventually("first immediate event") { events.events.count == 1 }
        #expect(events.events == [.videoConfigMissing])
        await settle()

        videoCont.yield(videoDataFrame(id: 2, ptsMicros: 2_000_000, keyframe: true))
        await expectEventually("second immediate reopen") { callbacks.reopenCalls == 2 }
        await expectEventually("second immediate event") { events.events.count == 2 }
        #expect(events.events == [.videoConfigMissing, .videoConfigMissing])
        await settle()

        videoCont.yield(videoDataFrame(id: 3, ptsMicros: 3_000_000, keyframe: true))
        await expectEventually("terminal event") { events.events.count == 3 }
        #expect(events.events[2] == .terminalError(
            code: "video_config_missing",
            message: "Missing video config"
        ))
        await settle()
        #expect(callbacks.reopenCalls == 2)
    }

    @Test @MainActor
    func videoConfigIsRetainedAcrossSuspendAndRehandshake() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        let renderer = TestRenderer()
        let callbacks = TestCallbacks()
        let player = TestAudioPlayer()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            callbacks: callbacks.make(),
            renderer: renderer,
            videoDecoder: decoder,
            audioDecoder: TestAudioDecoder(),
            audioPlayerFactory: { player },
            clock: TestClock(100),
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }

        controller.start(with: makeParams())
        videoCont.yield(videoConfigFrame())
        await expectEventually("config") {
            decoder.configuredPayloads.count == 1
        }
        #expect(player.startCount == 1)

        controller.handlePhase(.suspended(reason: "client_suspend"))
        await expectEventually("suspend pause/flush") {
            player.pauseCount == 1 && renderer.flushCount >= 1
        }
        await settle()

        controller.handlePhase(.active(makeParams()))
        await expectEventually("active resume") {
            player.resumeCount == 1
        }
        await settle()

        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_000_000, keyframe: true))
        await expectEventually("frame after re-handshake") {
            renderer.enqueuedPTS.count == 1
        }
        #expect(renderer.enqueuedPTS == [1_000_000])
        // Same session re-handshake reused the configured decoder.
        #expect(decoder.configuredPayloads.count == 1)
        #expect(decoder.decodedFrames.count == 1)
    }

    @Test @MainActor
    func audioConfigDecodeAndScheduleWithSyncOffset() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, audioCont): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let clock = TestClock(200)
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        let audioDecoder = TestAudioDecoder()
        let renderer = TestRenderer()
        let player = TestAudioPlayer()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            renderer: renderer,
            videoDecoder: decoder,
            audioDecoder: audioDecoder,
            audioPlayerFactory: { player },
            clock: clock,
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }

        controller.start(with: makeParams())
        #expect(player.startCount == 1)

        let asc = Data([0x11, 0x90])
        audioCont.yield(audioConfigPacket(asc: asc))
        await expectEventually("audio config") {
            audioDecoder.configuredASC == [asc]
        }

        videoCont.yield(videoConfigFrame())
        await expectEventually("video config") {
            decoder.configuredPayloads.count == 1
        }
        // First decoded video frame at pts 5_000_000 anchors host time 200.
        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 5_000_000, keyframe: true))
        await expectEventually("video anchor") {
            renderer.enqueuedPTS.count == 1
        }

        audioCont.yield(audioDataPacket(ptsMicros: 5_021_333))
        await expectEventually("first audio scheduled") {
            player.scheduledHostTimes.count == 1
        }
        let first = player.scheduledHostTimes[0]
        #expect(abs(first - 200.021_333) < 1e-9)
        #expect(player.scheduledFrameLengths == [1024])
        #expect(audioDecoder.decodeCalls.count == 1)

        // More than maximumAudioLead (500 ms) ahead: do not discard forever;
        // schedule immediately (host=now) and the next packet returns to its
        // normal schedule.
        audioCont.yield(audioDataPacket(ptsMicros: 6_000_000))
        audioCont.yield(audioDataPacket(ptsMicros: 5_042_666))
        await expectEventually("all audio scheduled") {
            player.scheduledHostTimes.count == 3
        }
        #expect(audioDecoder.decodeCalls.count == 3)
        #expect(abs(player.scheduledHostTimes[1] - 200.0) < 1e-9)
        #expect(abs(player.scheduledHostTimes[2] - 200.042_666) < 1e-9)
        #expect(player.scheduledFrameLengths == [1024, 1024, 1024])
    }

    @Test @MainActor
    func pendingAudioBeforeAnchorIsCappedAtThreePackets() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, audioCont): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let clock = TestClock(200)
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        let audioDecoder = TestAudioDecoder()
        let renderer = TestRenderer()
        let player = TestAudioPlayer()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            renderer: renderer,
            videoDecoder: decoder,
            audioDecoder: audioDecoder,
            audioPlayerFactory: { player },
            clock: clock,
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }

        controller.start(with: makeParams())
        audioCont.yield(audioConfigPacket())
        await expectEventually("audio config") {
            audioDecoder.configuredASC.count == 1
        }

        for pts in [Int64(0), 21_333, 42_666, 64_000] {
            audioCont.yield(audioDataPacket(ptsMicros: pts))
        }
        await expectEventually("four audio packets decoded") {
            audioDecoder.decodeCalls.count == 4
        }
        await settle()
        #expect(player.scheduledHostTimes.isEmpty)

        videoCont.yield(videoConfigFrame())
        await expectEventually("video config") {
            decoder.configuredPayloads.count == 1
        }
        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 0, keyframe: true))
        await expectEventually("pending audio drained after anchor") {
            player.scheduledHostTimes.count == 3
        }
        // Oldest pending packet was discarded; the last three remain.
        #expect(abs(player.scheduledHostTimes[0] - 200.021_333) < 1e-9)
        #expect(abs(player.scheduledHostTimes[1] - 200.042_666) < 1e-9)
        #expect(abs(player.scheduledHostTimes[2] - 200.064) < 1e-9)
    }

    @Test @MainActor
    func missingAudioConfigDisablesAudioWhileVideoContinues() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, audioCont): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        let audioDecoder = TestAudioDecoder()
        let renderer = TestRenderer()
        let player = TestAudioPlayer()
        let events = EventRecorder()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            renderer: renderer,
            videoDecoder: decoder,
            audioDecoder: audioDecoder,
            audioPlayerFactory: { player },
            clock: TestClock(100),
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }
        let eventStream = controller.events
        let eventTask = Task.detached {
            for await event in eventStream { events.append(event) }
        }
        defer { eventTask.cancel() }

        controller.start(with: makeParams())
        videoCont.yield(videoConfigFrame())
        await expectEventually("video config") {
            decoder.configuredPayloads.count == 1
        }
        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_000_000, keyframe: true))
        await expectEventually("first video frame") {
            renderer.enqueuedPTS.count == 1
        }

        audioCont.yield(audioDataPacket(ptsMicros: 1_000_000))
        await expectEventually("audio disabled event") {
            events.events.count == 1
        }
        #expect(events.events == [.audioDisabled(reason: "audio_config_missing")])
        #expect(audioDecoder.decodeCalls.isEmpty)
        #expect(player.stopCount >= 1)

        // Video keeps decoding after audio is disabled.
        videoCont.yield(videoDataFrame(id: 2, ptsMicros: 1_033_000, keyframe: true))
        await expectEventually("video continues") {
            renderer.enqueuedPTS.count == 2
        }
        #expect(renderer.enqueuedPTS == [1_000_000, 1_033_000])
    }

    @Test @MainActor
    func audioConfigTimeoutDisablesAudioOnce() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let clock = TestClock(300)
        let ticker = TestTicker()
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        let renderer = TestRenderer()
        let events = EventRecorder()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            renderer: renderer,
            videoDecoder: decoder,
            audioDecoder: TestAudioDecoder(),
            audioPlayerFactory: { TestAudioPlayer() },
            clock: clock,
            ticker: ticker,
            videoConfigTimeout: 100,
            audioConfigTimeout: 5
        )
        defer { controller.stop() }
        let eventStream = controller.events
        let eventTask = Task.detached {
            for await event in eventStream { events.append(event) }
        }
        defer { eventTask.cancel() }

        controller.start(with: makeParams())
        videoCont.yield(videoConfigFrame())
        await expectEventually("video config") {
            decoder.configuredPayloads.count == 1
        }

        clock.advance(by: 5.1)
        ticker.tick()
        await expectEventually("audio timeout event") {
            events.events.count == 1
        }
        #expect(events.events == [.audioDisabled(reason: "audio_config_timeout")])
        await settle()

        ticker.tick()
        await settle()
        #expect(events.events.count == 1)

        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_000_000, keyframe: true))
        await expectEventually("video still renders") {
            renderer.enqueuedPTS.count == 1
        }
    }

    @Test @MainActor
    func stopCancelsConsumersAndInvalidatesResources() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let videoDecoder = TestVideoDecoder()
        videoDecoder.returnsPixelBuffer = makePixelBuffer()
        let audioDecoder = TestAudioDecoder()
        let renderer = TestRenderer()
        let player = TestAudioPlayer()
        let callbacks = TestCallbacks()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            callbacks: callbacks.make(),
            renderer: renderer,
            videoDecoder: videoDecoder,
            audioDecoder: audioDecoder,
            audioPlayerFactory: { player },
            clock: TestClock(100),
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )

        controller.start(with: makeParams())
        videoCont.yield(videoConfigFrame())
        await expectEventually("config") {
            videoDecoder.configuredPayloads.count == 1
        }

        controller.stop()
        #expect(renderer.invalidateCount == 1)
        #expect(videoDecoder.invalidateCount == 1)
        #expect(audioDecoder.invalidateCount == 1)
        #expect(player.stopCount >= 1)

        // Consumers were cancelled: later frames are never decoded/rendered.
        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_000_000, keyframe: true))
        await settle(50)
        #expect(videoDecoder.decodedFrames.isEmpty)
        #expect(renderer.enqueuedPTS.isEmpty)
        #expect(callbacks.presentedCount == 0)

        // Stop is idempotent.
        controller.stop()
        #expect(renderer.invalidateCount == 1)
        #expect(videoDecoder.invalidateCount == 1)
        #expect(audioDecoder.invalidateCount == 1)
    }

    @Test @MainActor
    func closedAndFailedPhasesStopDecodingAndAudio() async {
        let (videoStream, videoCont): (AsyncStream<EncodedFrame>, AsyncStream<EncodedFrame>.Continuation) = makeStream()
        let (audioStream, _): (AsyncStream<AudioPacket>, AsyncStream<AudioPacket>.Continuation) = makeStream()
        let decoder = TestVideoDecoder()
        decoder.returnsPixelBuffer = makePixelBuffer()
        let renderer = TestRenderer()
        let player = TestAudioPlayer()
        let controller = PlaybackController(
            videoFrames: videoStream,
            audioPackets: audioStream,
            renderer: renderer,
            videoDecoder: decoder,
            audioDecoder: TestAudioDecoder(),
            audioPlayerFactory: { player },
            clock: TestClock(100),
            ticker: TestTicker(),
            audioConfigTimeout: 100
        )
        defer { controller.stop() }

        controller.start(with: makeParams())
        videoCont.yield(videoConfigFrame())
        await expectEventually("config") {
            decoder.configuredPayloads.count == 1
        }
        videoCont.yield(videoDataFrame(id: 1, ptsMicros: 1_000_000, keyframe: true))
        await expectEventually("first render") {
            renderer.enqueuedPTS.count == 1
        }

        controller.handlePhase(.closed(reason: "closed_by_client"))
        await expectEventually("closed stops audio and flushes renderer") {
            player.stopCount >= 1 && renderer.flushCount >= 1
        }
        await settle()

        videoCont.yield(videoDataFrame(id: 2, ptsMicros: 2_000_000, keyframe: true))
        await settle(50)
        #expect(renderer.enqueuedPTS.count == 1)
        #expect(decoder.decodedFrames.count == 1)

        // A terminal closed phase never restarts on a late active phase.
        controller.handlePhase(.active(makeParams()))
        await settle(20)
        videoCont.yield(videoDataFrame(id: 3, ptsMicros: 3_000_000, keyframe: true))
        await settle(50)
        #expect(renderer.enqueuedPTS.count == 1)
        #expect(player.resumeCount == 0)
    }
}
