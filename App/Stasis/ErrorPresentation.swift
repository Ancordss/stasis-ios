import Foundation
import SwiftUI
import UIKit
import StasisTransport

/// English presentation of REST/TLS/network/local errors for Pairing, Apps, and uploads.
struct ErrorPresentation: Error, Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case retry, rePair, none
    }

    var title: String
    var message: String?
    var code: String?
    var action: Action = .none

    static func from(_ error: Error) -> ErrorPresentation {
        if let apiError = error as? APIError {
            return from(apiError)
        }
        if error is CancellationError {
            return from(APIError.cancelled)
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return from(APIError.cancelled)
            case .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return from(APIError.tlsPinMismatch)
            default:
                return from(APIError.notConnected)
            }
        }
        let trimmed = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return ErrorPresentation(
            title: trimmed.isEmpty ? "Unexpected error" : trimmed,
            message: nil,
            code: nil,
            action: .none
        )
    }

    static func from(_ error: APIError) -> ErrorPresentation {
        switch error {
        case .server(let status, let code, let message, _):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let messageOrNil = detail.isEmpty ? nil : detail
            switch (status, code) {
            case (401, _), (_, "unauthorized"):
                return .init(
                    title: "Invalid or revoked token",
                    message: "Pair the Server again with a valid token.",
                    code: code,
                    action: .rePair
                )
            case (409, "max_concurrent_sessions"), (409, "session_already_exists"):
                return .init(
                    title: "An App Session is already active on this Server",
                    message: messageOrNil,
                    code: code,
                    action: .none
                )
            case (413, _), (_, "payload_too_large"):
                return .init(
                    title: "The file exceeds the Server upload limit",
                    message: messageOrNil,
                    code: code,
                    action: .none
                )
            case (_, "invalid_upload"):
                return .init(
                    title: "Invalid upload",
                    message: messageOrNil ?? "The Server rejected the files (duplicate or invalid filename).",
                    code: code,
                    action: .none
                )
            case (404, _), (_, "not_found"):
                return .init(
                    title: "Not found",
                    message: messageOrNil ?? "The resource no longer exists on the Server.",
                    code: code,
                    action: .retry
                )
            case (_, "invalid_capabilities"):
                return .init(
                    title: "Invalid capabilities",
                    message: messageOrNil ?? "The Server rejected the session capabilities.",
                    code: code,
                    action: .none
                )
            default:
                return .init(
                    title: "Server error",
                    message: messageOrNil ?? "The Server responded with error \(status).",
                    code: code,
                    action: .none
                )
            }
        case .tlsPinMismatch:
            return .init(
                title: "Invalid TLS certificate",
                message: "The Server certificate changed; verify the fingerprint and re-pair.",
                code: nil,
                action: .rePair
            )
        case .notConnected:
            return .init(
                title: "Could not connect",
                message: "Make sure the Server is running and reachable on the network.",
                code: nil,
                action: .retry
            )
        case .invalidResponse:
            return .init(
                title: "Invalid Server response",
                message: nil,
                code: nil,
                action: .retry
            )
        case .invalidSessionSecret:
            return .init(
                title: "Invalid session",
                message: "The Server returned an invalid session_secret.",
                code: nil,
                action: .none
            )
        case .invalidUpload:
            return .init(
                title: "Invalid upload",
                message: "Check the selected files.",
                code: nil,
                action: .none
            )
        case .cancelled:
            return .init(title: "Operation cancelled", message: nil, code: nil, action: .none)
        case .other(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(
                title: trimmed.isEmpty ? "Error" : trimmed,
                message: nil,
                code: nil,
                action: .none
            )
        }
    }

    static func installFailure(_ body: ErrorBody) -> ErrorPresentation {
        ErrorPresentation(
            title: "Could not install the App",
            message: body.message,
            code: body.code,
            action: .none
        )
    }
}

/// Compact error for forms (Pairing) or work cards.
struct InlineErrorView: View {
    let presentation: ErrorPresentation

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if let message = presentation.message, !message.isEmpty {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let code = presentation.code, !code.isEmpty {
                    Text(code)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        [presentation.title, presentation.message, presentation.code]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
    }
}

/// Apps error banner with an action (Retry / Back to Pairing) and close.
struct ErrorBannerView: View {
    let presentation: ErrorPresentation
    let onAction: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InlineErrorView(presentation: presentation)
            HStack(spacing: 16) {
                if presentation.action != .none {
                    Button(actionTitle, action: onAction)
                        .font(.footnote.weight(.semibold))
                        .accessibilityLabel(actionTitle)
                }
                Button("Close", action: onDismiss)
                    .font(.footnote)
                    .accessibilityLabel("Dismiss error banner")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.red.opacity(0.25))
        )
    }

    private var actionTitle: String {
        presentation.action == .rePair ? "Back to Pairing" : "Retry"
    }
}
