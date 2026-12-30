import Foundation
import StasisProtocol
import StasisTransport

struct CLIError: Error, Sendable {
    let exitCode: Int32
    let code: String
    let message: String

    static func usage(_ message: String, code: String = "usage") -> CLIError {
        CLIError(exitCode: 2, code: code, message: message)
    }

    static func runtime(code: String, message: String) -> CLIError {
        CLIError(exitCode: 1, code: code, message: message)
    }
}

enum CLIErrorMapper {
    static func map(_ error: Error) -> CLIError {
        if let cliError = error as? CLIError {
            return cliError
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .server(let status, let code, let message, _):
                let resolvedCode = code.isEmpty ? "http_\(status)" : code
                let resolvedMessage = message.isEmpty
                    ? (apiError.errorDescription ?? "Server error (\(status))")
                    : message
                return .runtime(code: resolvedCode, message: resolvedMessage)
            case .tlsPinMismatch:
                return .runtime(
                    code: "tls_pin_mismatch",
                    message: apiError.errorDescription ?? "TLS pin mismatch"
                )
            case .notConnected:
                return .runtime(
                    code: "not_connected",
                    message: apiError.errorDescription ?? "Could not connect"
                )
            case .invalidResponse:
                return .runtime(
                    code: "invalid_response",
                    message: apiError.errorDescription ?? "Invalid Server response"
                )
            case .invalidSessionSecret:
                return .runtime(
                    code: "invalid_session_secret",
                    message: apiError.errorDescription ?? "Invalid session_secret"
                )
            case .invalidUpload:
                return .runtime(
                    code: "invalid_upload",
                    message: apiError.errorDescription ?? "Invalid upload"
                )
            case .cancelled:
                return .runtime(
                    code: "cancelled",
                    message: apiError.errorDescription ?? "Operation cancelled"
                )
            case .other(let message):
                return .runtime(code: "error", message: message)
            }
        }
        if let protocolError = error as? ProtocolError {
            return .runtime(code: "protocol_error", message: "\(protocolError)")
        }
        return .runtime(code: "error", message: error.localizedDescription)
    }
}
