import CoreVideo
import Foundation
import StasisProtocol
import Testing
@testable import StasisMedia

@Suite("VideoDecoderPipeline")
struct VideoDecoderPipelineTests {
    // Valid 1280x720 Baseline SPS/PPS used for configure tests.
    private static let sps = Data([
        0x67, 0x42, 0xC0, 0x1E, 0xDA, 0x01, 0x40, 0x16, 0xEC, 0x04, 0x00, 0x00,
        0x03, 0x00, 0x04, 0x00, 0x00, 0x03, 0x00, 0xF0, 0x3C, 0x60, 0xC6, 0x58,
    ])
    private static let pps = Data([0x68, 0xCE, 0x3C, 0x80])

    // Valid 64x64 Baseline SPS/PPS plus a real IDR keyframe (both without
    // start codes) for an end-to-end decode test.
    private static let smallSPS = Data([
        0x27, 0x42, 0x00, 0x0B, 0xAB, 0x41, 0x86, 0xF0, 0x20, 0xC2, 0x28,
    ])
    private static let smallPPS = Data([0x28, 0xCE, 0x3C, 0x80])
    private static let smallKeyframe = Data([
        0x25, 0xB8, 0x20, 0x1E, 0x23, 0x14, 0x0C, 0x70, 0x00, 0x10, 0x1B, 0x8E,
        0x00, 0x02, 0x00, 0xD7, 0xDF, 0x7C, 0xF0, 0x65, 0x1C, 0x00, 0xC7, 0x01,
        0xBE, 0xFB, 0xEF, 0xBE, 0xFB, 0xEA, 0x0C, 0xEB, 0xAE, 0xBA, 0x60, 0xCA,
        0xBA, 0xEB, 0xAE, 0xBA, 0xEB, 0xA8, 0x33, 0xAE, 0xBA, 0xE9, 0x83, 0x2A,
        0xEB, 0xAE, 0xBA, 0xEB, 0xAE, 0xA0, 0xCE, 0xBA, 0xEB, 0xA6, 0x0C, 0xAB,
        0xAE, 0xBA, 0xEB, 0xAE, 0xB9, 0xB8, 0xE0, 0x06, 0x38, 0x0D, 0x2D, 0x2D,
        0x2D, 0x75, 0xD7, 0x5D, 0x75, 0xD7, 0x5D, 0x75, 0xD7, 0x5D, 0x75, 0xD7,
        0x5D, 0x75, 0xD7, 0x5E,
    ])

    private static func annexB(_ nal: Data, startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]) -> Data {
        var data = Data(startCode)
        data.append(nal)
        return data
    }

    private static func configAnnexB(sps: Data = Self.sps, pps: Data = Self.pps) -> Data {
        var config = annexB(sps)
        config.append(annexB(pps, startCode: [0x00, 0x00, 0x01]))
        return config
    }

    private static func makePipeline(
        onFrameDecoded: @escaping @Sendable (CVPixelBuffer, Int64) -> Void = { _, _ in },
        onDecodeError: @escaping @Sendable (Error) -> Void = { _ in }
    ) -> VideoDecoderPipeline {
        VideoDecoderPipeline(onFrameDecoded: onFrameDecoded, onDecodeError: onDecodeError)
    }

    @Test func decodeWithoutConfigThrowsConfigMissing() {
        let pipeline = Self.makePipeline()
        let frame = EncodedFrame(
            frameID: 1,
            ptsMicros: 1_000,
            keyframe: true,
            config: false,
            data: Self.annexB(Self.smallKeyframe)
        )
        #expect(throws: MediaError.configMissing) {
            try pipeline.decode(frame: frame)
        }
        pipeline.invalidate()
    }

    @Test func configureWithInvalidConfigThrowsConfigMissing() {
        let pipeline = Self.makePipeline()
        let spsOnly = Self.annexB(Self.sps)
        #expect(throws: MediaError.configMissing) {
            try pipeline.configure(configAnnexB: spsOnly)
        }
        pipeline.invalidate()
    }

    @Test func configureSucceedsWithValidParameterSets() throws {
        let pipeline = Self.makePipeline()
        try pipeline.configure(configAnnexB: Self.configAnnexB())
        pipeline.invalidate()
    }

    @Test func invalidateClearsConfiguredFormat() throws {
        let pipeline = Self.makePipeline()
        try pipeline.configure(configAnnexB: Self.configAnnexB())
        pipeline.invalidate()

        let frame = EncodedFrame(
            frameID: 2,
            ptsMicros: 2_000,
            keyframe: true,
            config: false,
            data: Self.annexB(Self.smallSPS)
        )
        #expect(throws: MediaError.configMissing) {
            try pipeline.decode(frame: frame)
        }
    }

    @Test func decodeConfigFrameConfiguresPipeline() throws {
        let pipeline = Self.makePipeline()
        let configFrame = EncodedFrame(
            frameID: 0,
            ptsMicros: 0,
            keyframe: false,
            config: true,
            data: Self.configAnnexB()
        )
        try pipeline.decode(frame: configFrame)
        pipeline.invalidate()

        #expect(throws: MediaError.configMissing) {
            try pipeline.decode(
                frame: EncodedFrame(
                    frameID: 1,
                    ptsMicros: 0,
                    keyframe: true,
                    config: false,
                    data: Self.annexB(Self.smallKeyframe)
                )
            )
        }
    }

    @Test func configureCanReplaceExistingSession() throws {
        let pipeline = Self.makePipeline()
        try pipeline.configure(configAnnexB: Self.configAnnexB())
        try pipeline.configure(configAnnexB: Self.configAnnexB())
        pipeline.invalidate()
    }

    @Test func decodesValidKeyframeAndDeliversPixelBufferAndPTS() throws {
        final class CallbackBox: @unchecked Sendable {
            var pixelBuffer: CVPixelBuffer?
            var ptsMicros: Int64?
            var error: Error?
            let semaphore = DispatchSemaphore(value: 0)
        }

        let box = CallbackBox()
        let pipeline = Self.makePipeline(
            onFrameDecoded: { pixelBuffer, ptsMicros in
                box.pixelBuffer = pixelBuffer
                box.ptsMicros = ptsMicros
                box.semaphore.signal()
            },
            onDecodeError: { error in
                box.error = error
                box.semaphore.signal()
            }
        )

        do {
            try pipeline.configure(
                configAnnexB: Self.configAnnexB(sps: Self.smallSPS, pps: Self.smallPPS)
            )
            let ptsMicros: Int64 = 123_456
            try pipeline.decode(
                frame: EncodedFrame(
                    frameID: 1,
                    ptsMicros: ptsMicros,
                    keyframe: true,
                    config: false,
                    data: Self.annexB(Self.smallKeyframe)
                )
            )

            let result = box.semaphore.wait(timeout: .now() + 5)
            #expect(result == .success)
            if let error = box.error {
                Issue.record("Unexpected decode error: \(error)")
            } else {
                let pixelBuffer = try #require(box.pixelBuffer)
                #expect(CVPixelBufferGetWidth(pixelBuffer) == 64)
                #expect(CVPixelBufferGetHeight(pixelBuffer) == 64)
                #expect(CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA)
                #expect(box.ptsMicros == ptsMicros)
            }
        } catch {
            pipeline.invalidate()
            throw error
        }
        pipeline.invalidate()
    }
}
