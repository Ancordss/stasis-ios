import Foundation

/// Lightweight diagnostics snapshot for the in-app debug HUD. Does not carry
/// secrets or payloads.
public struct SessionDebugSnapshot: Equatable, Sendable {
    public let pendingInputEvents: Int
    public let timedOutInputEvents: Int
    public let inputSendFailures: Int
    public let feedbackSendFailures: Int
    public let reconnectAttempts: Int
    public let awaitingKeyframe: Bool
    public let accepted: Bool
    public let lastValidDatagramAge: TimeInterval?

    public init(
        pendingInputEvents: Int,
        timedOutInputEvents: Int,
        inputSendFailures: Int,
        feedbackSendFailures: Int,
        reconnectAttempts: Int,
        awaitingKeyframe: Bool,
        accepted: Bool,
        lastValidDatagramAge: TimeInterval?
    ) {
        self.pendingInputEvents = pendingInputEvents
        self.timedOutInputEvents = timedOutInputEvents
        self.inputSendFailures = inputSendFailures
        self.feedbackSendFailures = feedbackSendFailures
        self.reconnectAttempts = reconnectAttempts
        self.awaitingKeyframe = awaitingKeyframe
        self.accepted = accepted
        self.lastValidDatagramAge = lastValidDatagramAge
    }
}
