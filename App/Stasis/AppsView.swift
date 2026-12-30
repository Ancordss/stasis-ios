import SwiftUI
import UIKit
import StasisShared
import StasisTransport
import UniformTypeIdentifiers

struct AppsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("stasis.debugEnabled") private var debugEnabled = false
    @State private var showFileImporter = false
    @State private var sharedToUpload: SharedUpload?
    @State private var showSharedConfirmation = false
    @State private var showServerLogs = false
    @State private var showInstanceControls = false
    @State private var settingsRoute: SettingsSessionRoute?
    @State private var pendingClearApp: StasisTransport.App?
    @State private var controlNotice: String?

    var body: some View {
        NavigationStack {
            List {
                errorSection
                statusSection
                androidControlsSection
                sharedUploadsSection
                installJobsSection
                appsSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(StasisTheme.screenGradient.ignoresSafeArea())
            .navigationTitle("Apps")
            .refreshable {
                await model.refreshAll()
            }
            .toolbar { toolbarContent }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: UploadTypes.allowedContentTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    model.handlePickedFiles(urls)
                case .failure(let error):
                    model.handleImporterFailure(error)
                }
            }
            .alert(
                "Upload shared files?",
                isPresented: $showSharedConfirmation,
                presenting: sharedToUpload
            ) { upload in
                Button("Upload") {
                    model.uploadShared(upload)
                }
                Button("Cancel", role: .cancel) {}
            } message: { upload in
                Text("\(upload.manifest.files.count) file(s) will be uploaded to the default Instance.")
            }
            .onAppear {
                Task { await model.refreshApps() }
            }
            .onDisappear {
                model.leaveAppsScreen()
            }
        }
        .sheet(isPresented: $showServerLogs) {
            NavigationStack {
                ServerLogsView()
            }
        }
        .sheet(isPresented: $showInstanceControls) {
            NavigationStack {
                InstanceControlSheet()
            }
        }
        .fullScreenCover(item: $settingsRoute) { route in
            if let profile = model.profile, let status = model.status, let api = model.api {
                SessionView(
                    app: route.app,
                    profile: profile,
                    status: status,
                    api: api,
                    openSettingsOnActivate: true
                )
            }
        }
        .alert(
            pendingClearApp.map { "Clear data for \($0.label)?" } ?? "Clear data?",
            isPresented: Binding(
                get: { pendingClearApp != nil },
                set: { presented in
                    if !presented { pendingClearApp = nil }
                }
            ),
            presenting: pendingClearApp
        ) { app in
            Button("Cancel", role: .cancel) {
                pendingClearApp = nil
            }
            Button("Clear Data", role: .destructive) {
                let target = app
                pendingClearApp = nil
                Task {
                    do {
                        let message = try await model.clearAndroidAppData(package: target.package)
                        showControlNotice(message)
                    } catch {
                        model.present(error)
                    }
                }
            }
        } message: { app in
            Text("Data, cache, and login session for \(app.label) will be deleted. The app is not uninstalled.")
        }
        .overlay(alignment: .top) {
            if let controlNotice {
                Text(controlNotice)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                    .padding(.top, 8)
                    .padding(.horizontal, 16)
                    .onTapGesture { self.controlNotice = nil }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityLabel(controlNotice)
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var errorSection: some View {
        if let error = model.errorBanner {
            Section {
                ErrorBannerView(
                    presentation: error,
                    onAction: { model.retry() },
                    onDismiss: { model.clearError() }
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }
        }
    }

    private var statusSection: some View {
        Section {
            InstanceStatusView(
                instance: model.defaultInstance,
                status: model.status,
                serverName: model.profile?.name
            )
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    private var androidControlsSection: some View {
        Section {
            Button {
                showInstanceControls = true
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(StasisTheme.brandGradient)
                            .frame(width: 44, height: 44)
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Android Controls")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Restart, free memory, or close apps")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .stasisCard(padding: 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Android Controls")
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var sharedUploadsSection: some View {
        if !model.visibleSharedUploads.isEmpty {
            Section {
                ForEach(model.visibleSharedUploads) { upload in
                    SharedUploadRow(
                        upload: upload,
                        onUpload: {
                            sharedToUpload = upload
                            showSharedConfirmation = true
                        },
                        onCancel: {
                            model.deferSharedUpload(upload)
                        }
                    )
                }
            } header: {
                Text("Shared Files")
            } footer: {
                Text("Received from the Share Extension. Confirm before uploading to the default Instance.")
            }
        }
    }

    @ViewBuilder
    private var installJobsSection: some View {
        if !model.installJobs.isEmpty {
            Section {
                ForEach(model.installJobs) { job in
                    UploadFlowView(
                        job: job,
                        onCancel: { model.cancelJob(job.id) },
                        onRetry: { model.retryJob(job.id) },
                        onDismiss: { model.cancelJob(job.id) }
                    )
                }
            } header: {
                Text("Uploads")
            }
        }
    }

    @ViewBuilder
    private var appsSection: some View {
        Section {
            if model.apps.isEmpty {
                if model.isRefreshing {
                    HStack {
                        Spacer()
                        ProgressView("Loading Apps…")
                        Spacer()
                    }
                    .padding(.vertical, 24)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "square.stack.3d.up.slash")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("No Apps installed. Upload an APK from +")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .accessibilityElement(children: .combine)
                }
            } else {
                ForEach(model.apps, id: \.package) { app in
                    appRow(app)
                }
            }
        } header: {
            if !model.apps.isEmpty {
                Text("Installed")
            }
        }
    }

    @ViewBuilder
    private func appRow(_ app: StasisTransport.App) -> some View {
        let icon = model.iconCache[app.package]
        if let profile = model.profile, let status = model.status, let api = model.api {
            HStack(spacing: 2) {
                NavigationLink {
                    SessionView(app: app, profile: profile, status: status, api: api)
                        .onAppear {
                            model.leaveAppsScreen()
                        }
                } label: {
                    AppRow(app: app, icon: icon)
                }
                .buttonStyle(.plain)
                appMenu(app)
            }
            .onAppear {
                model.requestIcon(for: app)
            }
        } else {
            AppRow(app: app, icon: icon)
                .onAppear {
                    model.requestIcon(for: app)
                }
        }
    }

    private func appMenu(_ app: StasisTransport.App) -> some View {
        Menu {
            Button {
                settingsRoute = SettingsSessionRoute(app: app)
            } label: {
                Label("App Settings", systemImage: "gearshape")
            }
            Button {
                Task {
                    do {
                        let message = try await model.forceStopAndroidApp(package: app.package)
                        showControlNotice(message)
                    } catch {
                        model.present(error)
                    }
                }
            } label: {
                Label("Force Stop", systemImage: "xmark.octagon")
            }
            Button(role: .destructive) {
                pendingClearApp = app
            } label: {
                Label("Clear Data", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Options for \(app.label)")
    }

    @MainActor
    private func showControlNotice(_ message: String) {
        controlNotice = message
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if controlNotice == message {
                controlNotice = nil
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showFileImporter = true
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Upload files")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    debugEnabled.toggle()
                } label: {
                    Label(
                        debugEnabled ? "Disable Debug Mode" : "Enable Debug Mode",
                        systemImage: debugEnabled ? "ladybug.fill" : "ladybug"
                    )
                }
                Button {
                    showServerLogs = true
                } label: {
                    Label("Server Logs", systemImage: "doc.text.magnifyingglass")
                }
                Button(role: .destructive) {
                    model.signOut()
                } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Server Settings")
        }
    }
}

private struct SettingsSessionRoute: Identifiable {
    let id = UUID()
    let app: StasisTransport.App
}

private struct InstanceStatusView: View {
    let instance: Instance?
    let status: ServerStatus?
    let serverName: String?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(StasisTheme.brandGradient)
                    .frame(width: 48, height: 48)
                    .shadow(color: StasisTheme.brand.opacity(0.28), radius: 8, y: 4)
                Image(systemName: "server.rack")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(instance?.name ?? serverName ?? "Server")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(stateColor)
                            .frame(width: 6, height: 6)
                        Text(stateShortLabel)
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(stateColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(stateColor.opacity(0.12), in: Capsule())
                }
                Text(statusLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(wakeNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .stasisCard(padding: 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(instance?.name ?? serverName ?? "Server"), \(stateLabel). \(wakeNote)")
    }

    private var stateLabel: String {
        guard let instance else { return "Instance not loaded" }
        switch instance.state {
        case .stopped:
            return "Instance stopped"
        case .starting:
            return "Instance waking up"
        case .running:
            return "Instance running"
        case .paused:
            return "Instance paused"
        case .stopping:
            return "Instance stopping"
        }
    }

    private var stateShortLabel: String {
        guard let instance else { return "Loading Instance…" }
        switch instance.state {
        case .stopped:
            return "Stopped"
        case .starting:
            return "Waking up…"
        case .running:
            return "Running"
        case .paused:
            return "Paused"
        case .stopping:
            return "Stopping…"
        }
    }

    private var stateColor: Color {
        guard let instance else { return .secondary }
        switch instance.state {
        case .stopped:
            return .secondary
        case .starting:
            return .orange
        case .running:
            return .green
        case .paused:
            return .yellow
        case .stopping:
            return .orange
        }
    }

    private var statusLine: String {
        var parts: [String] = []
        if let status {
            parts.append("Server v\(status.version)")
        }
        parts.append(stateShortLabel)
        if let serverName, let instance, !instance.name.isEmpty, instance.name != serverName {
            parts.append(serverName)
        }
        return parts.joined(separator: " · ")
    }

    private var wakeNote: String {
        guard let instance else {
            return "The Instance wakes automatically when you open an App (Wake)."
        }
        switch instance.state {
        case .stopped, .paused, .stopping:
            return "The Instance wakes automatically when you open an App (Wake)."
        case .starting:
            return "Waking the Instance; wait a few seconds."
        case .running:
            return "Ready to open Apps. Tapping an App starts the App Session."
        }
    }
}
