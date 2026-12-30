import CoreMedia
import Foundation
import StasisProtocol

/// H.264 sequence and picture parameter sets (without start codes).
public struct H264ParameterSets: Equatable, Sendable {
    public var sps: Data
    public var pps: Data

    public init(sps: Data, pps: Data) {
        self.sps = sps
        self.pps = pps
    }

    /// Creates a `CMVideoFormatDescription` suitable for AVCC samples with
    /// 4-byte NAL length prefixes.
    public func makeFormatDescription() throws -> CMVideoFormatDescription {
        guard !sps.isEmpty, !pps.isEmpty else { throw MediaError.configMissing }

        var formatDescription: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes in
                guard let spsBase = spsBytes.bindMemory(to: UInt8.self).baseAddress,
                      let ppsBase = ppsBytes.bindMemory(to: UInt8.self).baseAddress else {
                    return OSStatus(-1)
                }
                let pointers: [UnsafePointer<UInt8>] = [spsBase, ppsBase]
                let sizes: [Int] = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { pointerBuffer in
                    sizes.withUnsafeBufferPointer { sizeBuffer in
                        guard let pointerBase = pointerBuffer.baseAddress,
                              let sizeBase = sizeBuffer.baseAddress else {
                            return OSStatus(-1)
                        }
                        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: pointerBuffer.count,
                            parameterSetPointers: pointerBase,
                            parameterSetSizes: sizeBase,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &formatDescription
                        )
                    }
                }
            }
        }

        guard status == noErr, let formatDescription else {
            throw MediaError.decoderInitFailed
        }
        return formatDescription
    }
}

/// Extracts H.264 SPS/PPS parameter sets from Annex B config payloads.
public enum H264Config {
    /// Extracts SPS and PPS from a single Annex B config payload.
    public static func extract(fromAnnexB data: Data) throws -> H264ParameterSets {
        try extract(fromAnnexB: [data])
    }

    /// Extracts SPS and PPS accumulated across one or more Annex B config payloads.
    public static func extract(fromAnnexB payloads: [Data]) throws -> H264ParameterSets {
        var sps: Data?
        var pps: Data?

        for payload in payloads {
            let nals = try AnnexB.parse(payload)
            for nal in nals {
                guard let firstByte = nal.first else { continue }
                switch firstByte & 0x1F {
                case 7:
                    sps = nal
                case 8:
                    pps = nal
                default:
                    continue
                }
            }
        }

        guard let sps, let pps else { throw MediaError.configMissing }
        return H264ParameterSets(sps: sps, pps: pps)
    }

    /// Extracts SPS and PPS from config-flagged `EncodedFrame`s, accumulating
    /// across frames until both parameter sets are available.
    public static func extract(fromFrames frames: [EncodedFrame]) throws -> H264ParameterSets {
        let payloads = frames.filter(\.config).map(\.data)
        return try extract(fromAnnexB: payloads)
    }
}
