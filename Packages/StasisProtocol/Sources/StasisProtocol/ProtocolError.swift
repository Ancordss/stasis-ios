import Foundation

public enum ProtocolError: Error, Equatable, Sendable {
    case truncatedDatagram
    case badMagic
    case badVersion
    case badChannel
    case badPayloadLength
    case datagramTooLarge
    case badSequence
    case authFailed
    case badHandshake
    case invalidShard
    case invalidInput
    case invalidFeedback
    case invalidFEC
    case reassemblyLimit
    case invalidSessionID
    case invalidKeyMaterial
}
