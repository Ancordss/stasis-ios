import Foundation
import SwiftUI

/// Floating App Session controls: Close/status at the top, keyboard and
/// Android navigation buttons at the bottom.
struct SessionControlsOverlay: View {
    let controller: SessionController
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            bottomBar
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.62), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.14)))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .accessibilityLabel("Close session")

            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(controller.streamingStatus)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(.black.opacity(0.62), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Session status: \(controller.streamingStatus)")

            Spacer(minLength: 0)

            Button {
                controller.noteInteraction()
                controller.toggleDebug()
            } label: {
                Image(systemName: controller.debugEnabled ? "ladybug.fill" : "ladybug")
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 44)
                    .background(
                        controller.debugEnabled ? StasisTheme.brand.opacity(0.92) : Color.black.opacity(0.62),
                        in: Circle()
                    )
                    .overlay(Circle().strokeBorder(.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .accessibilityLabel(controller.debugEnabled ? "Hide Debug Mode" : "Enable Debug Mode")

            if controller.keyboardVisible {
                Button {
                    controller.noteInteraction()
                    controller.toggleKeyboard()
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.body.weight(.medium))
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.62), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .accessibilityLabel("Hide keyboard")
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 6) {
            controlButton(
                title: "Keyboard",
                systemImage: "keyboard",
                highlighted: controller.keyboardVisible,
                action: { controller.toggleKeyboard() }
            )
            controlButton(
                title: "Back",
                systemImage: "chevron.backward",
                action: { controller.sendKey(KeyboardMapping.keycodeBack) }
            )
            controlButton(
                title: "Home",
                systemImage: "house",
                action: { controller.sendKey(KeyboardMapping.keycodeHome) }
            )
            controlButton(
                title: "Recents",
                systemImage: "rectangle.on.rectangle",
                action: { controller.sendKey(KeyboardMapping.keycodeAppSwitch) }
            )
        }
        .padding(8)
        .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.14))
        )
        .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
        .frame(maxWidth: .infinity)
    }

    private func controlButton(
        title: String,
        systemImage: String,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            controller.noteInteraction()
            action()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .medium))
                    .frame(height: 22)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                highlighted ? StasisTheme.brand.opacity(0.92) : Color.clear,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!controller.isStreaming)
        .opacity(controller.isStreaming ? 1 : 0.5)
        .accessibilityLabel(title)
    }

    private var statusColor: Color {
        switch controller.phase {
        case .active:
            return .green
        case .failed:
            return .red
        case .closed:
            return .gray
        case .suspended, .reconnecting, .connectingMedia, .preparing, .creating, .idle:
            return .orange
        }
    }
}

/// Overlay for non-active states: preparation, connection, reconnection,
/// suspension with countdown, close with reason, and error with code/message.
struct SessionStateOverlay: View {
    let controller: SessionController
    let onBack: () -> Void

    var body: some View {
        switch controller.phase {
        case .active:
            EmptyView()
        case .idle, .creating, .preparing, .connectingMedia, .reconnecting:
            waitingOverlay
        case .suspended(let reason):
            suspendedOverlay(reason: reason)
        case .closed(let reason):
            closedOverlay(reason: reason)
        case .failed(let code, let message):
            failedOverlay(code: code, message: message)
        }
    }

    // MARK: Waiting states

    private var waitingOverlay: some View {
        ZStack {
            backdrop(opacity: 0.45)
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .accessibilityHidden(true)
                Text(waitingTitle)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(waitingSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .accessibilityHidden(true)
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(.white.opacity(0.12))
            )
            .padding(24)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(waitingTitle). \(waitingSubtitle)")
        }
    }

    private var waitingTitle: String {
        switch controller.phase {
        case .creating, .idle:
            return "Waking Instance…"
        case .preparing:
            return "Preparing App…"
        case .connectingMedia:
            return "Connecting video and audio…"
        case .reconnecting(let attempt):
            return "Reconnecting… (\(attempt))"
        default:
            return "Starting session…"
        }
    }

    private var waitingSubtitle: String {
        switch controller.phase {
        case .creating, .idle:
            return "Creating the App Session on the Server."
        case .preparing:
            return "Waking the Instance and waiting for the Server signal."
        case .connectingMedia:
            return "Negotiating the video and audio channel."
        case .reconnecting:
            return "Re-establishing the connection to the Server."
        default:
            return "Please wait…"
        }
    }

    // MARK: Suspended

    private func suspendedOverlay(reason: String?) -> some View {
        ZStack {
            backdrop(opacity: 0.55)
            VStack(spacing: 14) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Session suspended")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                if let reasonText = suspendedReasonText(reason) {
                    Text(reasonText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.78))
                        .multilineTextAlignment(.center)
                }
                suspendedCountdown
                Button {
                    controller.noteInteraction()
                    controller.resume()
                } label: {
                    Label("Resume", systemImage: "play.fill")
                        .font(.body.weight(.semibold))
                        .frame(minWidth: 140, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .foregroundStyle(.black)
                .accessibilityLabel("Resume session")
            }
            .padding(24)
            .frame(maxWidth: 340)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(.white.opacity(0.12))
            )
            .padding(24)
        }
    }

    private var suspendedCountdown: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = remainingGraceSeconds(at: context.date)
            VStack(spacing: 4) {
                Text("Grace time remaining")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                Text(formatCountdown(remaining))
                    .font(.title2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(remaining > 0 ? .white : .red)
                Text(remaining > 0
                     ? "You can resume before the session closes."
                     : "Grace time expired; try resuming or reopen the App.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                remaining > 0
                ? "Grace time remaining: \(formatCountdown(remaining))"
                : "Grace time expired"
            )
        }
    }

    private func remainingGraceSeconds(at date: Date) -> Int {
        let grace = controller.graceSeconds
        guard let suspendedAt = controller.suspendedAt else { return grace }
        let deadline = suspendedAt.addingTimeInterval(TimeInterval(grace))
        return max(0, Int(ceil(deadline.timeIntervalSince(date))))
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let minutes = clamped / 60
        let remainder = clamped % 60
        return String(format: "%02d:%02d", minutes, remainder)
    }

    private func suspendedReasonText(_ reason: String?) -> String? {
        switch reason {
        case "client_suspend":
            return "The session was suspended when the app went to the background."
        case "udp_inactivity":
            return "The session was suspended due to connection inactivity."
        case let reason? where !reason.isEmpty:
            return "Reason: \(reason)"
        default:
            return nil
        }
    }

    // MARK: Closed

    private func closedOverlay(reason: String?) -> some View {
        let presentation = Self.closedPresentation(reason: reason)
        return ZStack {
            backdrop(opacity: 1.0)
            VStack(spacing: 12) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.gray)
                    .accessibilityHidden(true)
                Text(presentation.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(presentation.message)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                if let reason, !reason.isEmpty {
                    Text(reason)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.5))
                        .textSelection(.enabled)
                }
                VStack(spacing: 10) {
                    Button {
                        controller.reopen()
                    } label: {
                        Text("Reopen App")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Reopen App")

                    Button {
                        onBack()
                    } label: {
                        Text("Back")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .foregroundStyle(.white)
                    .accessibilityLabel("Back to Apps")
                }
                .padding(.top, 6)
            }
            .padding(24)
            .frame(maxWidth: 360)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(.white.opacity(0.12))
            )
            .padding(24)
        }
    }

    private static func closedPresentation(reason: String?) -> (title: String, message: String) {
        switch reason {
        case "grace_expired":
            return (
                "Grace time expired",
                "The grace window to resume the session expired. Reopen the App to continue."
            )
        case "server_restart":
            return (
                "Server restarted",
                "The Server restarted and the session closed. Reopen the App to continue."
            )
        case "capture_failed":
            return (
                "Server capture failed",
                "Screen capture failed on the Server/Host."
            )
        case "instance_error":
            return (
                "Instance error",
                "The Instance reported an error on the Server."
            )
        case "capture_ended":
            return (
                "Capture ended",
                "The App capture ended."
            )
        case "closed_by_client":
            return (
                "Session closed",
                "The session was closed from this device."
            )
        case "client_closed":
            return (
                "Session closed by client",
                "The session was closed by the client."
            )
        case let reason? where !reason.isEmpty:
            return (
                "Session closed",
                "The session ended with reason \"\(reason)\"."
            )
        default:
            return (
                "Session closed",
                "The session ended."
            )
        }
    }

    // MARK: Failed

    private func failedOverlay(code: String, message: String) -> some View {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return ZStack {
            backdrop(opacity: 1.0)
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text("Could not start the session")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(trimmedMessage.isEmpty ? "An error occurred while starting the App Session." : trimmedMessage)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                if !code.isEmpty {
                    Text(code)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.5))
                        .textSelection(.enabled)
                }
                VStack(spacing: 10) {
                    Button {
                        controller.reopen()
                    } label: {
                        Text("Retry")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Reopen App")

                    Button {
                        onBack()
                    } label: {
                        Text("Back")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .foregroundStyle(.white)
                    .accessibilityLabel("Back to Apps")
                }
                .padding(.top, 6)
            }
            .padding(24)
            .frame(maxWidth: 360)
            .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(.white.opacity(0.12))
            )
            .padding(24)
            .accessibilityElement(children: .contain)
        }
    }

    // MARK: Shared

    private func backdrop(opacity: Double) -> some View {
        Color.black.opacity(opacity)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                controller.toggleOverlay()
            }
            .accessibilityHidden(true)
    }
}

/// Discrete non-blocking notice (audio disabled, missing config, etc.).
struct SessionNoticeToast: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.black.opacity(0.8), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(.white.opacity(0.15))
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Notice: \(message)")
            .accessibilityAddTraits(.isStaticText)
    }
}
