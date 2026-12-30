import Foundation

public enum UDPConstants {
    public static let magic: UInt8 = 0x53
    public static let version: UInt8 = 0x01
    public static let headerSize = 30
    public static let maxDatagramBytes = 1200
    public static let gcmTagSize = 16
    public static let maxPlaintext = maxDatagramBytes - headerSize - gcmTagSize // 1154
    public static let handshakePayloadSize = 49
    public static let videoHeaderSize = 28
    public static let videoShardSize = 1024
    public static let videoPayloadSize = videoHeaderSize + videoShardSize // 1052
    public static let audioHeaderSize = 12
    public static let inputHeaderSize = 8
    public static let replayWindowSize = 1024
    public static let maxNacks = 256
    public static let videoMaxGroupData = 64
    public static let videoMaxGroupParity = 16
    public static let audioMaxDataSize = maxPlaintext - audioHeaderSize // 1142
}

public enum Channel: UInt8, CaseIterable, Sendable {
    case handshake = 0, video = 1, audio = 2, input = 3, feedback = 4
}

public enum HandshakeType: UInt8, Sendable {
    case hello = 1, accept = 2
}
