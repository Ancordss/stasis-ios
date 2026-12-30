import AVFoundation
import Foundation
import Testing
import StasisProtocol
@testable import StasisMedia

@Suite("AudioDecoderPipeline")
struct AudioDecoderPipelineTests {
    /// AAC-LC, 48 kHz, stereo, 1024 samples per frame.
    private static let validASC = Data([0x11, 0x90])

    /// One encoded AAC-LC 48 kHz stereo frame payload (ADTS header removed).
    private static let goldenFrameBase64 =
        "IWuUlbCGwyIZwEJAWp/THVx8dPi/ozQM1sYXKmUTLRAPCRktQaOadYWnu0kVdNRamp6izqWkxYJUrSlgqylMA+KzNbtW6q7NqZqaDhWmmp6/rX+pdFhjx++MNa2ItbkJAZGt+oYwRyAluCWgBRYAAFq0PvXKmUTLRAPc"

    @Test func configureRejectsEmptyASC() {
        let pipeline = AudioDecoderPipeline()
        #expect(throws: MediaError.unsupportedCodec) {
            try pipeline.configure(asc: Data())
        }
    }

    @Test func configureRejectsInvalidAndNonAACLCASC() {
        let pipeline = AudioDecoderPipeline()

        // Truncated ASC.
        #expect(throws: MediaError.unsupportedCodec) {
            try pipeline.configure(asc: Data([0x11]))
        }
        // AAC Main (object type 1) rather than AAC-LC.
        #expect(throws: MediaError.unsupportedCodec) {
            try pipeline.configure(asc: Data([0x09, 0x90]))
        }
        // 44.1 kHz (sampling frequency index 4) rather than 48 kHz.
        #expect(throws: MediaError.unsupportedCodec) {
            try pipeline.configure(asc: Data([0x12, 0x10]))
        }
        // Mono (channel configuration 1) rather than stereo.
        #expect(throws: MediaError.unsupportedCodec) {
            try pipeline.configure(asc: Data([0x11, 0x88]))
        }
        // 960-sample frames (frameLengthFlag = 1) rather than 1024.
        #expect(throws: MediaError.unsupportedCodec) {
            try pipeline.configure(asc: Data([0x11, 0x94]))
        }
    }

    @Test func decodeWithoutConfigurationThrowsConfigMissing() {
        let pipeline = AudioDecoderPipeline()
        let packet = AudioPacket(
            ptsMicros: 1_000_000,
            config: false,
            payload: Data([0x21, 0x00])
        )

        #expect(throws: MediaError.configMissing) {
            _ = try pipeline.decode(packet: packet)
        }
    }

    @Test func configPacketConfiguresAndReturnsNil() throws {
        let pipeline = AudioDecoderPipeline()
        let packet = AudioPacket(
            ptsMicros: 0,
            config: true,
            payload: Self.validASC
        )

        let decoded = try pipeline.decode(packet: packet)
        #expect(decoded == nil)
    }

    @Test func configPacketWithEmptyPayloadThrowsUnsupportedCodec() {
        let pipeline = AudioDecoderPipeline()
        let packet = AudioPacket(ptsMicros: 0, config: true, payload: Data())

        #expect(throws: MediaError.unsupportedCodec) {
            _ = try pipeline.decode(packet: packet)
        }
    }

    @Test func repeatedConfigureReplacesPreviousConverter() throws {
        let pipeline = AudioDecoderPipeline()
        try pipeline.configure(asc: Self.validASC)
        try pipeline.configure(asc: Self.validASC)

        let frame = try #require(Data(base64Encoded: Self.goldenFrameBase64))
        let decoded = try pipeline.decode(
            packet: AudioPacket(ptsMicros: 0, config: false, payload: frame)
        )
        #expect(decoded != nil)
    }

    @Test func invalidateClearsConfiguration() throws {
        let pipeline = AudioDecoderPipeline()
        pipeline.invalidate()

        try pipeline.configure(asc: Self.validASC)
        pipeline.invalidate()

        #expect(throws: MediaError.configMissing) {
            _ = try pipeline.decode(
                packet: AudioPacket(ptsMicros: 0, config: false, payload: Data([0x21]))
            )
        }

        // Reconfiguring after invalidation works again.
        try pipeline.configure(asc: Self.validASC)
        let decoded = try pipeline.decode(
            packet: AudioPacket(ptsMicros: 0, config: true, payload: Self.validASC)
        )
        #expect(decoded == nil)
    }

    @Test func emptyDataPacketAfterConfigureThrowsDecodeFailed() throws {
        let pipeline = AudioDecoderPipeline()
        try pipeline.configure(asc: Self.validASC)

        #expect(throws: MediaError.decodeFailed) {
            _ = try pipeline.decode(
                packet: AudioPacket(ptsMicros: 0, config: false, payload: Data())
            )
        }
    }

    @Test func goldenAACFrameDecodesToFloatPCM() throws {
        let frame = try #require(Data(base64Encoded: Self.goldenFrameBase64))
        let pipeline = AudioDecoderPipeline()
        try pipeline.configure(asc: Self.validASC)

        let buffer = try #require(
            try pipeline.decode(
                packet: AudioPacket(ptsMicros: 1_000_000, config: false, payload: frame)
            )
        )

        #expect(buffer.format.sampleRate == 48_000)
        #expect(buffer.format.channelCount == 2)
        #expect(buffer.format.commonFormat == .pcmFormatFloat32)
        #expect(!buffer.format.isInterleaved)
        #expect(buffer.frameCapacity == 1024)
        #expect(buffer.frameLength == 1024)

        let channels = try #require(buffer.floatChannelData)
        var peak: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = channels[channel]
            for index in 0..<Int(buffer.frameLength) {
                peak = max(peak, abs(samples[index]))
            }
        }
        #expect(peak > 0.1)
    }
}
