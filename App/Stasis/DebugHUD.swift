import SwiftUI
import StasisTransport

/// Compact diagnostic HUD. It is enabled from the Apps menu or from the
/// bug button in the session controls and is shown over the video.
struct SessionDebugHUD: View {
    let controller: SessionController

    var body: some View {
        let stats = controller.debugStats
        let snapshot = controller.debugSnapshot
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text("DEBUG")
                    .fontWeight(.bold)
                Text(controller.streamingStatus)
                Text("·")
                Text(String(format: "%.1fs", controller.debugActiveSeconds))
            }
            Text(String(
                format: "video %.1f fps · loss %.1f%% · decode %.1fms",
                Double(stats.fpsX100) / 100.0,
                Double(stats.lossPermille) / 10.0,
                Double(stats.decodeUS) / 1000.0
            ))
            Text(String(
                format: "net rtt %.0fms · udp age %@ · reconn %d",
                Double(stats.rttUS) / 1000.0,
                udpAge(snapshot.lastValidDatagramAge),
                snapshot.reconnectAttempts
            ))
            Text("input q\(controller.debugInputQueueDepth)/max\(controller.debugInputQueueMax) · pend \(snapshot.pendingInputEvents) · timeout \(snapshot.timedOutInputEvents) · sendErr \(snapshot.inputSendFailures)")
            Text("render q\(controller.debugRenderPending) · proc \(controller.debugRenderProcessed) · drop \(controller.debugRenderDropped) · audio \(controller.debugAudioEnabled ? "on" : "off")")
        }
        .font(.system(.caption2, design: .monospaced))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(0.16))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(debugAccessibilityLabel(snapshot: snapshot))
    }

    private func udpAge(_ age: TimeInterval?) -> String {
        guard let age else { return "—" }
        return String(format: "%.1fs", age)
    }

    private func debugAccessibilityLabel(snapshot: SessionDebugSnapshot) -> String {
        "Debug mode. \(controller.streamingStatus). Pending input \(snapshot.pendingInputEvents), queued keystrokes \(controller.debugInputQueueDepth)."
    }
}
