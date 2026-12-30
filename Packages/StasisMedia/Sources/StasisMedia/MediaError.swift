import Foundation

public enum MediaError: Error, Equatable, Sendable {
    case configMissing
    case invalidNAL
    case unsupportedCodec
    case decoderInitFailed
    case decodeFailed
    case rendererUnavailable
}
