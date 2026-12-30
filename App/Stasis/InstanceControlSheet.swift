import SwiftUI
import StasisTransport

/// Instance controls from the app: restart Android, clear memory,
/// and force-stop apps.
struct InstanceControlSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum ControlAction: Identifiable {
        case trimMemory
        case restartAndroid
        case forceStopAll

        var id: String {
            switch self {
            case .trimMemory: return "trim"
            case .restartAndroid: return "restart"
            case .forceStopAll: return "force-stop"
            }
        }

        var title: String {
            switch self {
            case .trimMemory: return "Free Memory"
            case .restartAndroid: return "Restart Android"
            case .forceStopAll: return "Force Stop Apps"
            }
        }

        var activeTitle: String {
            switch self {
            case .trimMemory: return "Freeing memory…"
            case .restartAndroid: return "Restarting Android…"
            case .forceStopAll: return "Closing apps…"
            }
        }

        var icon: String {
            switch self {
            case .trimMemory: return "memorychip"
            case .restartAndroid: return "arrow.clockwise.circle"
            case .forceStopAll: return "xmark.octagon"
            }
        }

        var detail: String {
            switch self {
            case .trimMemory: return "Closes background processes and frees caches."
            case .restartAndroid: return "Powers off and restarts Redroid while keeping apps and data."
            case .forceStopAll: return "Closes all user apps. The app open in a session will close."
            }
        }

        var confirmMessage: String {
            switch self {
            case .trimMemory: return ""
            case .restartAndroid: return "The active session will be cut and Android will take a few seconds to come back."
            case .forceStopAll: return "All user-installed apps will be force-closed, including the one currently open."
            }
        }

        var requiresConfirmation: Bool {
            self != .trimMemory
        }
    }

    @State private var busyAction: ControlAction?
    @State private var pendingConfirmation: ControlAction?
    @State private var resultText: String?
    @State private var errorText: String?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "iphone.gen3")
                        .font(.title2)
                        .foregroundStyle(StasisTheme.brand)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.defaultInstance?.name ?? "default Instance")
                            .font(.headline)
                        Text("Android \(stateLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            } header: {
                Text("Instance")
            } footer: {
                Text("These controls act on the default Instance's Android. If a session is open, restarting or closing apps cuts it.")
            }

            Section("Actions") {
                ForEach([ControlAction.trimMemory, .forceStopAll, .restartAndroid]) { action in
                    Button {
                        if action.requiresConfirmation {
                            pendingConfirmation = action
                        } else {
                            Task { await perform(action) }
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: action.icon)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(action == .forceStopAll ? .red : StasisTheme.brand)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(action == .forceStopAll ? .red : .primary)
                                Text(action.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .disabled(busyAction != nil)
                    .accessibilityLabel(action.title)
                }
            }

            if let busyAction {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(busyAction.activeTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let resultText {
                Section("Result") {
                    Label(resultText, systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .accessibilityLabel(resultText)
                }
            }

            if let errorText {
                Section("Error") {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .accessibilityLabel(errorText)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(StasisTheme.screenGradient.ignoresSafeArea())
        .navigationTitle("Android Controls")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    dismiss()
                }
            }
        }
        .alert(
            pendingConfirmation?.title ?? "Confirm",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { presented in
                    if !presented { pendingConfirmation = nil }
                }
            ),
            presenting: pendingConfirmation
        ) { action in
            Button("Cancel", role: .cancel) {
                pendingConfirmation = nil
            }
            Button(action.title, role: .destructive) {
                let selected = action
                pendingConfirmation = nil
                Task { await perform(selected) }
            }
        } message: { action in
            Text(action.confirmMessage)
        }
    }

    private var stateLabel: String {
        guard let state = model.defaultInstance?.state else { return "—" }
        switch state {
        case .stopped: return "stopped"
        case .starting: return "starting"
        case .running: return "running"
        case .paused: return "paused"
        case .stopping: return "stopping"
        }
    }

    private func perform(_ action: ControlAction) async {
        guard busyAction == nil else { return }
        busyAction = action
        resultText = nil
        errorText = nil
        defer { busyAction = nil }
        do {
            let message: String
            switch action {
            case .trimMemory:
                message = try await model.trimAndroidMemory()
            case .restartAndroid:
                message = try await model.restartAndroid()
                await model.refreshApps()
            case .forceStopAll:
                message = try await model.forceStopAllAndroidApps()
            }
            resultText = message
        } catch {
            if let apiError = error as? APIError, apiError == .cancelled {
                return
            }
            errorText = error.localizedDescription
        }
    }
}
