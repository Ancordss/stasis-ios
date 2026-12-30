import AudioToolbox
import AVFoundation
import Foundation
import StasisProtocol

/// Decodes AAC-LC 48 kHz stereo access units into float32 PCM using an
/// `AudioConverter` configured with an `AudioSpecificConfig` magic cookie.
///
/// All converter and buffer state is confined to a private serial queue. The
/// class is safe to call from any thread; `@unchecked Sendable` documents the
/// queue-based confinement.
public final class AudioDecoderPipeline: @unchecked Sendable {
    private static let sampleRate: Double = 48_000
    private static let channels: AVAudioChannelCount = 2
    private static let framesPerPacket: AVAudioFrameCount = 1024
    /// `kMPEG4Object_AAC_LC` (MPEG-4 Audio Object Type 2).
    private static let aacLCAudioObjectType: AudioFormatFlags = 2

    private let queue = DispatchQueue(label: "app.stasis.ios.media.audio-decoder")

    private var converter: AudioConverterRef?
    private var pcmFormat: AVAudioFormat?

    public init() {}

    deinit {
        if let converter {
            _ = AudioConverterDispose(converter)
        }
    }

    /// Configures the decoder from an `AudioSpecificConfig`.
    ///
    /// The ASC must describe AAC-LC, 48 kHz, stereo, 1024 frames per packet.
    /// A successful call replaces any previous converter atomically. On
    /// failure the previous configuration (if any) is kept.
    public func configure(asc: Data) throws {
        try queue.sync {
            try configureLocked(asc: asc)
        }
    }

    /// Decodes one audio packet.
    ///
    /// A packet marked `config` reconfigures the decoder and returns `nil`.
    /// A regular AAC frame is decoded to a 48 kHz stereo float32
    /// non-interleaved PCM buffer with capacity 1024 frames.
    public func decode(packet: AudioPacket) throws -> AVAudioPCMBuffer? {
        if packet.config {
            try configure(asc: packet.payload)
            return nil
        }
        return try queue.sync {
            try decodeLocked(frameData: packet.payload)
        }
    }

    /// Releases the underlying converter. Safe to call repeatedly.
    public func invalidate() {
        queue.sync {
            invalidateLocked()
        }
    }

    // MARK: - Queue-confined implementation

    private func configureLocked(asc: Data) throws {
        try Self.validate(asc: asc)

        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: Self.sampleRate,
            channels: Self.channels
        ) else {
            throw MediaError.decoderInitFailed
        }

        var inputFormat = AudioStreamBasicDescription()
        inputFormat.mSampleRate = Self.sampleRate
        inputFormat.mFormatID = kAudioFormatMPEG4AAC
        inputFormat.mFormatFlags = Self.aacLCAudioObjectType
        inputFormat.mBytesPerPacket = 0
        inputFormat.mFramesPerPacket = UInt32(Self.framesPerPacket)
        inputFormat.mBytesPerFrame = 0
        inputFormat.mChannelsPerFrame = UInt32(Self.channels)
        inputFormat.mBitsPerChannel = 0
        inputFormat.mReserved = 0

        var outputFormat = format.streamDescription.pointee
        var newConverter: AudioConverterRef?
        let createStatus = AudioConverterNew(&inputFormat, &outputFormat, &newConverter)
        guard createStatus == noErr, let newConverter else {
            throw MediaError.decoderInitFailed
        }

        let magicCookie = Self.makeESDS(asc: asc)
        let cookieStatus = magicCookie.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else {
                return kAudioConverterErr_InvalidInputSize
            }
            return AudioConverterSetProperty(
                newConverter,
                kAudioConverterDecompressionMagicCookie,
                UInt32(rawBuffer.count),
                baseAddress
            )
        }
        guard cookieStatus == noErr else {
            _ = AudioConverterDispose(newConverter)
            throw MediaError.unsupportedCodec
        }

        invalidateLocked()
        converter = newConverter
        pcmFormat = format
    }

    private func decodeLocked(frameData: Data) throws -> AVAudioPCMBuffer {
        guard let converter, let format = pcmFormat else {
            throw MediaError.configMissing
        }
        guard !frameData.isEmpty else {
            throw MediaError.decodeFailed
        }
        guard let pcmBuffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: Self.framesPerPacket
        ) else {
            throw MediaError.decodeFailed
        }

        let outputBufferList = pcmBuffer.mutableAudioBufferList
        let outputBuffers = UnsafeMutableAudioBufferListPointer(outputBufferList)
        let bytesPerChannel = UInt32(Self.framesPerPacket) * UInt32(MemoryLayout<Float32>.size)
        for index in 0..<outputBuffers.count {
            outputBuffers[index].mNumberChannels = 1
            outputBuffers[index].mDataByteSize = bytesPerChannel
        }

        var producedFrames = UInt32(Self.framesPerPacket)
        let status: OSStatus = frameData.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return kAudioConverterErr_InvalidInputSize
            }
            let inputBox = ConverterInputBox(
                data: baseAddress,
                byteCount: UInt32(rawBuffer.count)
            )
            return AudioConverterFillComplexBuffer(
                converter,
                audioConverterInputProc,
                Unmanaged.passUnretained(inputBox).toOpaque(),
                &producedFrames,
                outputBufferList,
                nil
            )
        }
        guard status == noErr else {
            _ = AudioConverterReset(converter)
            throw MediaError.decodeFailed
        }
        if producedFrames == 0 {
            // A frame that yields no samples (for example a fill/priming
            // access unit) leaves AudioConverter waiting for input; reset so
            // the next access unit decodes independently.
            guard AudioConverterReset(converter) == noErr else {
                throw MediaError.decodeFailed
            }
        }

        pcmBuffer.frameLength = producedFrames
        return pcmBuffer
    }

    private func invalidateLocked() {
        if let converter {
            _ = AudioConverterDispose(converter)
        }
        converter = nil
        pcmFormat = nil
    }

    // MARK: - AudioSpecificConfig and magic cookie

    /// AudioConverter's AAC decompression magic cookie expects the MPEG-4
    /// `ES_Descriptor` wrapper (as stored in an MP4 `esds` box), not the bare
    /// `AudioSpecificConfig`. Build the minimal descriptor around the ASC.
    private static func makeESDS(asc: Data) -> Data {
        let decoderSpecificInfo = descriptor(tag: 0x05, payload: asc)

        var decoderConfigPayload = Data()
        decoderConfigPayload.append(0x40) // objectTypeIndication: MPEG-4 Audio
        decoderConfigPayload.append(0x14) // streamType: audio (5 << 2)
        decoderConfigPayload.append(contentsOf: [0, 0, 0]) // bufferSizeDB
        decoderConfigPayload.append(contentsOf: [0, 0, 0, 0]) // maxBitrate
        decoderConfigPayload.append(contentsOf: [0, 0, 0, 0]) // avgBitrate
        decoderConfigPayload.append(decoderSpecificInfo)
        let decoderConfig = descriptor(tag: 0x04, payload: decoderConfigPayload)

        // SLConfigDescriptor: predefined MPEG-4 SL configuration.
        let slConfig = descriptor(tag: 0x06, payload: Data([0x02]))

        var esPayload = Data([0, 0, 0]) // ES_ID (2) + flags (1)
        esPayload.append(decoderConfig)
        esPayload.append(slConfig)
        return descriptor(tag: 0x03, payload: esPayload)
    }

    private static func descriptor(tag: UInt8, payload: Data) -> Data {
        let length = payload.count
        var result = Data([tag])
        result.append(contentsOf: [
            0x80 | UInt8((length >> 21) & 0x7F),
            0x80 | UInt8((length >> 14) & 0x7F),
            0x80 | UInt8((length >> 7) & 0x7F),
            UInt8(length & 0x7F),
        ])
        result.append(payload)
        return result
    }

    // MARK: - AudioSpecificConfig validation

    /// Validates the subset of `AudioSpecificConfig` accepted by this pipeline:
    /// AAC-LC, 48 kHz (explicit or index 3), stereo, 1024-sample frames.
    private static func validate(asc: Data) throws {
        let bytes = [UInt8](asc)
        guard bytes.count >= 2 else {
            throw MediaError.unsupportedCodec
        }
        let totalBits = bytes.count * 8
        var bitIndex = 0

        func read(_ count: Int) throws -> Int {
            guard count > 0, bitIndex + count <= totalBits else {
                throw MediaError.unsupportedCodec
            }
            var value = 0
            for _ in 0..<count {
                let byte = bytes[bitIndex >> 3]
                let shift = 7 - (bitIndex & 7)
                value = (value << 1) | Int((byte >> shift) & 1)
                bitIndex += 1
            }
            return value
        }

        var audioObjectType = try read(5)
        if audioObjectType == 31 {
            audioObjectType = 32 + (try read(6))
        }
        // MPEG-4 Audio Object Type 2 is AAC-LC.
        guard audioObjectType == 2 else {
            throw MediaError.unsupportedCodec
        }

        let sampleRateIndex = try read(4)
        if sampleRateIndex == 0x0F {
            guard try read(24) == 48_000 else {
                throw MediaError.unsupportedCodec
            }
        } else {
            // Sampling frequency index 3 is 48 kHz.
            guard sampleRateIndex == 3 else {
                throw MediaError.unsupportedCodec
            }
        }

        // Channel configuration 2 is stereo.
        guard try read(4) == 2 else {
            throw MediaError.unsupportedCodec
        }

        // GASpecificConfig.frameLengthFlag: 0 means 1024 samples per frame.
        guard try read(1) == 0 else {
            throw MediaError.unsupportedCodec
        }
    }
}

/// Heap-owned input descriptor shared with the C input callback for the
/// duration of one `AudioConverterFillComplexBuffer` call.
private final class ConverterInputBox {
    let data: UnsafePointer<UInt8>
    let byteCount: UInt32
    let packetDescription: UnsafeMutablePointer<AudioStreamPacketDescription>
    var supplied = false

    init(data: UnsafePointer<UInt8>, byteCount: UInt32) {
        self.data = data
        self.byteCount = byteCount
        let description = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
        description.initialize(
            to: AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: 0,
                mDataByteSize: byteCount
            )
        )
        self.packetDescription = description
    }

    deinit {
        packetDescription.deinitialize(count: 1)
        packetDescription.deallocate()
    }
}

/// Supplies a single AAC access unit to `AudioConverterFillComplexBuffer`.
private func audioConverterInputProc(
    _ converter: AudioConverterRef,
    _ ioNumberDataPackets: UnsafeMutablePointer<UInt32>,
    _ ioData: UnsafeMutablePointer<AudioBufferList>,
    _ outDataPacketDescription: UnsafeMutablePointer<UnsafeMutablePointer<AudioStreamPacketDescription>?>?,
    _ inUserData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inUserData else {
        ioNumberDataPackets.pointee = 0
        return noErr
    }
    let box = Unmanaged<ConverterInputBox>.fromOpaque(inUserData).takeUnretainedValue()
    guard !box.supplied else {
        ioNumberDataPackets.pointee = 0
        return noErr
    }
    box.supplied = true

    ioData.pointee.mNumberBuffers = 1
    let inputBuffers = UnsafeMutableAudioBufferListPointer(ioData)
    inputBuffers[0].mNumberChannels = 2
    inputBuffers[0].mData = UnsafeMutableRawPointer(mutating: box.data)
    inputBuffers[0].mDataByteSize = box.byteCount

    outDataPacketDescription?.pointee = box.packetDescription
    ioNumberDataPackets.pointee = 1
    return noErr
}
