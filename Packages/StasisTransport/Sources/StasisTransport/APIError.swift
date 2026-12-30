import Foundation

/// Arbitrary JSON value for `Error.details` and similar.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public subscript(key: String) -> JSONValue? {
        guard case .object(let dictionary) = self else { return nil }
        return dictionary[key]
    }

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }
}

public struct ErrorBody: Codable, Equatable, Sendable {
    public let code: String
    public let message: String
    public let details: JSONValue?

    public init(code: String, message: String, details: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.details = details
    }
}

public enum APIError: Error, Equatable, Sendable {
    case server(status: Int, code: String, message: String, details: JSONValue?)
    case tlsPinMismatch
    case notConnected
    case invalidResponse
    case invalidSessionSecret
    case invalidUpload
    case cancelled
    case other(message: String)
}

extension APIError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .server(let status, let code, let message, _):
            if status == 401 { return "Invalid or revoked token" }
            if !message.isEmpty { return message }
            return "Server error (\(status) \(code))"
        case .tlsPinMismatch:
            return "The Server certificate changed; verify the fingerprint and re-pair"
        case .notConnected:
            return "Could not connect"
        case .invalidResponse:
            return "Invalid Server response"
        case .invalidSessionSecret:
            return "The Server returned an invalid session_secret"
        case .invalidUpload:
            return "Invalid upload"
        case .cancelled:
            return "Operation cancelled"
        case .other(let message):
            return message
        }
    }
}

extension APIError {
    /// Converts transport errors (URLError, cancellation) to `APIError`.
    static func transport(_ error: Error, pinMismatchOccurred: Bool = false) -> APIError {
        if let apiError = error as? APIError {
            return apiError
        }
        if pinMismatchOccurred {
            return .tlsPinMismatch
        }
        if error is CancellationError {
            return .cancelled
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return .cancelled
            case .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return .tlsPinMismatch
            default:
                return .notConnected
            }
        }
        return .notConnected
    }

    /// Builds a `.server` from a REST error response.
    static func fromResponse(status: Int, data: Data) -> APIError {
        if let body = try? StasisCoding.makeDecoder().decode(ErrorBody.self, from: data) {
            return .server(status: status, code: body.code, message: body.message, details: body.details)
        }
        let code: String
        let message: String
        switch status {
        case 401:
            code = "unauthorized"
            message = "missing or invalid bearer token"
        case 404:
            code = "not_found"
            message = "not found"
        case 409:
            code = "conflict"
            message = "conflict"
        case 413:
            code = "payload_too_large"
            message = "upload exceeds maximum allowed size"
        case 422:
            code = "unprocessable"
            message = "unprocessable request"
        default:
            code = "http_\(status)"
            message = HTTPURLResponse.localizedString(forStatusCode: status)
        }
        return .server(status: status, code: code, message: message, details: nil)
    }
}
