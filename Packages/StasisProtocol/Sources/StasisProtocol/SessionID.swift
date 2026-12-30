import Foundation

public struct SessionID: Hashable, Sendable, Codable {
    public let bytes: Data

    public init(raw: Data) throws {
        guard raw.count == 16 else { throw ProtocolError.invalidSessionID }
        self.bytes = raw
    }

    public init(uuid: UUID) {
        var value = uuid.uuid
        self.bytes = withUnsafeBytes(of: &value) { Data($0) }
    }

    public init(hex: String) throws {
        let normalized = hex.lowercased()
        guard normalized.count == 32, normalized.allSatisfy({ $0.isHexDigit }) else {
            throw ProtocolError.invalidSessionID
        }
        var data = Data()
        data.reserveCapacity(16)
        var index = normalized.startIndex
        while index < normalized.endIndex {
            let next = normalized.index(index, offsetBy: 2)
            guard let byte = UInt8(normalized[index..<next], radix: 16) else {
                throw ProtocolError.invalidSessionID
            }
            data.append(byte)
            index = next
        }
        self.bytes = data
    }

    public init(string: String) throws {
        if let uuid = UUID(uuidString: string) {
            self = SessionID(uuid: uuid)
        } else {
            self = try SessionID(hex: string)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        self = try SessionID(string: value)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(uuidString)
    }

    public var hex: String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    public var uuidString: String {
        let h = hex
        let positions: Set<Int> = [8, 12, 16, 20]
        var result = ""
        for (i, ch) in h.enumerated() {
            if positions.contains(i) { result.append("-") }
            result.append(ch)
        }
        return result.lowercased()
    }
}

/// Internal byte constants for the client UDP v1 protocol.
