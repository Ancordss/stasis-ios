import SwiftUI
import StasisTransport

struct ServerLogsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if model.serverLogs.isEmpty {
                ContentUnavailableView(
                    "No recent logs",
                    systemImage: "doc.text",
                    description: Text("Logs appear here as the Server emits them.")
                )
            } else {
                ForEach(Array(model.serverLogs.reversed()), id: \.seq) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.level)
                                .font(.caption2.bold())
                                .foregroundStyle(levelColor(entry.level))
                            Text(entry.message)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            Text("#\(entry.seq)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        if let attrs = entry.attrs, !attrs.isEmpty {
                            Text(attrs.keys.sorted().map { "\($0)=\(attrs[$0] ?? "")" }.joined(separator: "  "))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        Text(entry.time.formatted(date: .omitted, time: .standard))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Server Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
                    .accessibilityLabel("Close logs")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refreshServerLogs() }
                } label: {
                    if model.isLoadingServerLogs {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .accessibilityLabel("Refresh logs")
            }
        }
        .refreshable {
            await model.refreshServerLogs()
        }
        .task {
            await model.refreshServerLogs()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { break }
                await model.refreshServerLogs()
            }
        }
    }

    private func levelColor(_ level: String) -> Color {
        switch level.uppercased() {
        case "ERROR":
            return .red
        case "WARN", "WARNING":
            return .orange
        case "DEBUG":
            return .secondary
        default:
            return .blue
        }
    }
}
