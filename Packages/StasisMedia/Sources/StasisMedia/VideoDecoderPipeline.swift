import CoreMedia
import CoreVideo
import Foundation
import StasisProtocol
import VideoToolbox

/// H.264 Annex B decoder pipeline backed by `VTDecompressionSession`.
///
/// All mutable state and all callbacks are confined to an internal serial
/// queue. The public `configure`, `decode` and `invalidate` methods synchronize
/// with that queue, so they may be called from any thread (except re-entrantly
/// from inside one of the callbacks, which is handled without deadlocking).
public final class VideoDecoderPipeline: @unchecked Sendable {
    public typealias FrameCallback = @Sendable (CVPixelBuffer, Int64) -> Void
    public typealias ErrorCallback = @Sendable (Error) -> Void

    private let queue = DispatchQueue(label: "app.stasis.media.video-decoder", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<Void>()

    private let onFrameDecoded: FrameCallback
    private let onDecodeError: ErrorCallback

    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?

    public init(
        onFrameDecoded: @escaping FrameCallback,
        onDecodeError: @escaping ErrorCallback
    ) {
        self.onFrameDecoded = onFrameDecoded
        self.onDecodeError = onDecodeError
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        perform {
            self.teardown()
        }
    }

    /// Parses SPS/PPS from an Annex B config payload and (re)creates the
    /// decompression session. Any previous session is invalidated first.
    public func configure(configAnnexB: Data) throws {
        try perform {
            let parameterSets = try H264Config.extract(fromAnnexB: configAnnexB)
            let formatDescription = try parameterSets.makeFormatDescription()
            try self.replaceSession(formatDescription: formatDescription)
        }
    }

    /// Decodes a video frame. Config frames only reconfigure the pipeline and
    /// produce no output. Decoded frames and asynchronous decode errors are
    /// delivered through the callbacks on the internal serial queue.
    @discardableResult
    public func decode(frame: EncodedFrame) throws -> CVPixelBuffer? {
        if frame.config {
            try configure(configAnnexB: frame.data)
            return nil
        }

        return try perform {
            guard let decompressionSession = self.decompressionSession,
                  let formatDescription = self.formatDescription else {
                throw MediaError.configMissing
            }

            let nalUnits = try AnnexB.parse(frame.data)
            let avcc = AnnexB.avcc(from: nalUnits)
            let sampleBuffer = try self.makeSampleBuffer(
                avcc: avcc,
                frame: frame,
                formatDescription: formatDescription
            )

            let status = VTDecompressionSessionDecodeFrame(
                decompressionSession,
                sampleBuffer: sampleBuffer,
                flags: [._EnableAsynchronousDecompression],
                frameRefcon: nil,
                infoFlagsOut: nil
            )
            guard status == noErr else {
                throw MediaError.decodeFailed
            }
            return nil
        }
    }

    /// Invalidates the decompression session and clears the configured format.
    public func invalidate() {
        perform {
            self.teardown()
        }
    }

    // MARK: - Queue helpers

    private func perform<T>(_ block: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return try block()
        }
        return try queue.sync(execute: block)
    }

    private func replaceSession(formatDescription: CMVideoFormatDescription) throws {
        teardown()
        let session = try createSession(formatDescription: formatDescription)
        self.decompressionSession = session
        self.formatDescription = formatDescription
    }

    private func teardown() {
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
        }
        decompressionSession = nil
        formatDescription = nil
    }

    // MARK: - Session creation

    private func createSession(formatDescription: CMVideoFormatDescription) throws -> VTDecompressionSession {
        let decoderSpecification: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true,
        ]
        let imageBufferAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]

        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: videoDecompressionOutputCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: decoderSpecification as CFDictionary,
            imageBufferAttributes: imageBufferAttributes as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &session
        )

        guard status == noErr, let session else {
            throw MediaError.decoderInitFailed
        }

        VTSessionSetProperty(
            session,
            key: kVTDecompressionPropertyKey_RealTime,
            value: kCFBooleanTrue
        )
        return session
    }

    // MARK: - Sample buffer creation

    private func makeSampleBuffer(
        avcc: Data,
        frame: EncodedFrame,
        formatDescription: CMVideoFormatDescription
    ) throws -> CMSampleBuffer {
        let length = avcc.count
        guard length > 0 else { throw MediaError.invalidNAL }

        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let blockBuffer else {
            throw MediaError.decodeFailed
        }

        status = avcc.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return OSStatus(-1) }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddress,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: length
            )
        }
        guard status == kCMBlockBufferNoErr else {
            throw MediaError.decodeFailed
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: frame.ptsMicros, timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = length
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            throw MediaError.decodeFailed
        }

        if !frame.keyframe {
            CMSetAttachment(
                sampleBuffer,
                key: kCMSampleAttachmentKey_NotSync,
                value: kCFBooleanTrue,
                attachmentMode: kCMAttachmentMode_ShouldPropagate
            )
        }

        return sampleBuffer
    }

    // MARK: - Output callback handling

    fileprivate func receiveDecodeOutput(
        status: OSStatus,
        imageBuffer: CVImageBuffer?,
        presentationTimeStamp: CMTime
    ) {
        let seconds = CMTimeGetSeconds(presentationTimeStamp)
        let ptsMicros: Int64 = seconds.isFinite ? Int64((seconds * 1_000_000).rounded()) : 0

        let pixelBufferBox = imageBuffer.map { SendablePixelBuffer(pixelBuffer: $0 as CVPixelBuffer) }

        queue.async { [weak self] in
            guard let self, self.decompressionSession != nil else { return }
            if status != noErr {
                self.onDecodeError(MediaError.decodeFailed)
                return
            }
            guard let pixelBufferBox else { return }
            self.onFrameDecoded(pixelBufferBox.pixelBuffer, ptsMicros)
        }
    }
}

private struct SendablePixelBuffer: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

private let videoDecompressionOutputCallback: VTDecompressionOutputCallback = {
    refCon, _, status, _, imageBuffer, presentationTimeStamp, _ in
    guard let refCon else { return }
    let pipeline = Unmanaged<VideoDecoderPipeline>.fromOpaque(refCon).takeUnretainedValue()
    pipeline.receiveDecodeOutput(
        status: status,
        imageBuffer: imageBuffer,
        presentationTimeStamp: presentationTimeStamp
    )
}
