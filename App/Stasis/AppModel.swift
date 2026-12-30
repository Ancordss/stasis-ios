import Foundation
import Observation
import UIKit
import StasisShared
import StasisTransport

/// Holds the app high-level state: pairing, Server, default Instance, Apps,
/// icons, shared uploads, and in-memory Install Jobs.
@MainActor
@Observable
final class AppModel {
    struct InstallJob: Identifiable, Equatable {
        enum Phase: Equatable {
            case uploading
            case polling(AppInstallState)
            case failed(ErrorPresentation)
        }

        let id: UUID
        let title: String
        let subtitle: String
        let files: [URL]
        let obb: [URL]
        let sharedUploadID: UUID?
        var installID: UUID?
        var phase: Phase
        var progress: Double?
        var uploadedBytes: Int64?
        var totalBytes: Int64?
    }

    let pairingService: PairingService
    let sharedStore: SharedUploadStore

    var profile: ServerProfile?
    var status: ServerStatus?
    var api: StasisAPI?
    var token: String?

    private(set) var instances: [Instance] = []
    private(set) var defaultInstance: Instance?
    private(set) var apps: [StasisTransport.App] = []
    private(set) var serverLogs: [ServerLogEntry] = []
    private(set) var isLoadingServerLogs = false
    private(set) var iconCache: [String: UIImage] = [:]
    var installJobs: [InstallJob] = []
    var sharedUploads: [SharedUpload] = []
    var deferredSharedUploadIDs: Set<UUID> = []

    private(set) var isRefreshing = false
    var isProbing = false
    var isCompletingPairing = false
    var probeResult: PairingProbe?

    var errorBanner: ErrorPresentation?
    var pairingError: ErrorPresentation?

    @ObservationIgnored var jobTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var iconTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var iconMissing: Set<String> = []
    @ObservationIgnored var probeTask: Task<Void, Never>?
    @ObservationIgnored var qrPairTask: Task<Void, Never>?

    init(
        pairingService: PairingService = PairingService(),
        sharedStore: SharedUploadStore = SharedUploadStore()
    ) {
        self.pairingService = pairingService
        self.sharedStore = sharedStore
        restoreSession()
        refreshSharedUploads()
    }

    var isPaired: Bool {
        profile != nil && api != nil
    }

    var visibleSharedUploads: [SharedUpload] {
        sharedUploads.filter { !deferredSharedUploadIDs.contains($0.id) }
    }

    var defaultInstanceID: UUID? {
        defaultInstance?.id ?? status?.default_instance_id
    }

    private func restoreSession() {
        guard let saved = pairingService.activeProfile else { return }
        let savedToken: String?
        do {
            savedToken = try pairingService.token(for: saved.id)
        } catch {
            savedToken = nil
        }
        guard let savedToken, !savedToken.isEmpty else {
            pairingService.signOut()
            return
        }
        profile = saved
        status = pairingService.cachedStatus(for: saved.id)
        token = savedToken
        api = StasisAPI(profile: saved, token: savedToken)
    }

    // MARK: - Lifecycle / foreground

    func activate() async {
        refreshSharedUploads()
        if isPaired {
            await refreshAll()
        }
    }

    func refreshSharedUploads() {
        _ = sharedStore.cleanupExpired(olderThan: 7 * 24 * 60 * 60)
        sharedUploads = sharedStore.pending()
        deferredSharedUploadIDs.removeAll()
    }

    func deferSharedUpload(_ upload: SharedUpload) {
        deferredSharedUploadIDs.insert(upload.id)
    }

    func signOut() {
        cancelAllJobs(clearJobs: true)
        for task in iconTasks.values { task.cancel() }
        iconTasks.removeAll()
        iconMissing.removeAll()
        iconCache.removeAll()

        probeTask?.cancel()
        probeTask = nil
        qrPairTask?.cancel()
        qrPairTask = nil
        pairingService.signOut()

        profile = nil
        status = nil
        token = nil
        api = nil
        instances = []
        defaultInstance = nil
        apps = []
        serverLogs = []
        isLoadingServerLogs = false
        errorBanner = nil
        pairingError = nil
        probeResult = nil
        isProbing = false
        isCompletingPairing = false
        sharedUploads = []
        deferredSharedUploadIDs = []
        refreshSharedUploads()
    }

    // MARK: - Errors

    func clearError() {
        errorBanner = nil
    }

    func retry() {
        guard let banner = errorBanner else { return }
        errorBanner = nil
        switch banner.action {
        case .rePair:
            signOut()
        case .retry:
            Task { await refreshAll() }
        case .none:
            break
        }
    }

    func presentLocalError(title: String, message: String? = nil, code: String? = nil) {
        errorBanner = ErrorPresentation(title: title, message: message, code: code, action: .none)
    }

    func handleImporterFailure(_ error: Error) {
        if (error as NSError).code == NSUserCancelledError { return }
        if error is CancellationError { return }
        presentLocalError(title: "Could not select files", message: error.localizedDescription)
    }

    func present(_ error: Error, allowRetry: Bool = false) {
        if let apiError = error as? APIError, apiError == .cancelled { return }
        if error is CancellationError { return }
        var presentation = ErrorPresentation.from(error)
        if allowRetry, presentation.action == .none {
            presentation.action = .retry
        }
        errorBanner = presentation
    }

    // MARK: - Server / Instance / Apps

    func refreshServerLogs(limit: Int = 300) async {
        guard let api, !isLoadingServerLogs else { return }
        isLoadingServerLogs = true
        defer { isLoadingServerLogs = false }
        do {
            let response = try await api.fetchServerLogs(limit: limit)
            serverLogs = response.entries
        } catch {
            present(error, allowRetry: false)
        }
    }

    func refreshAll() async {
        guard let api, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let freshStatus = try await api.status()
            status = freshStatus
            let freshInstances = try await api.instances()
            instances = freshInstances
            defaultInstance = freshInstances.first { $0.id == freshStatus.default_instance_id }
                ?? freshInstances.first { $0.is_default }
                ?? freshInstances.first
            let instanceID = defaultInstance?.id ?? freshStatus.default_instance_id
            let freshApps = try await api.apps(instanceID: instanceID)
            apps = freshApps
            requestIcons(for: freshApps)
            if let action = errorBanner?.action, action != .none {
                errorBanner = nil
            }
        } catch {
            present(error, allowRetry: true)
        }
    }

    func refreshApps() async {
        guard let api else { return }
        guard let instanceID = defaultInstanceID else {
            await refreshAll()
            return
        }
        do {
            let freshApps = try await api.apps(instanceID: instanceID)
            apps = freshApps
            requestIcons(for: freshApps)
        } catch {
            if let apiError = error as? APIError,
               case .server(let httpStatus, _, _, _) = apiError,
               httpStatus == 404 {
                await refreshAll()
                return
            }
            present(error, allowRetry: true)
        }
    }

    // MARK: - Instance controls

    func restartAndroid() async throws -> String {
        guard let api, let instanceID = defaultInstanceID else {
            throw APIError.other(message: "No default Instance")
        }
        defaultInstance = try await api.restartInstance(instanceID: instanceID)
        return "Android restarted"
    }

    func trimAndroidMemory() async throws -> String {
        guard let api, let instanceID = defaultInstanceID else {
            throw APIError.other(message: "No default Instance")
        }
        let result = try await api.trimInstanceMemory(instanceID: instanceID)
        let freedMB = Double(result.freed_kb) / 1024.0
        return String(format: "Memory freed: %.1f MB (%.1f → %.1f MB available)", freedMB, Double(result.mem_available_before_kb) / 1024.0, Double(result.mem_available_after_kb) / 1024.0)
    }

    func forceStopAllAndroidApps() async throws -> String {
        guard let api, let instanceID = defaultInstanceID else {
            throw APIError.other(message: "No default Instance")
        }
        let result = try await api.forceStopApps(instanceID: instanceID)
        return "Apps closed: \(result.packages.count)"
    }

    func forceStopAndroidApp(package: String) async throws -> String {
        guard let api, let instanceID = defaultInstanceID else {
            throw APIError.other(message: "No default Instance")
        }
        let result = try await api.forceStopApps(instanceID: instanceID, package: package)
        return "App closed: \(result.packages.first ?? package)"
    }

    func clearAndroidAppData(package: String) async throws -> String {
        guard let api, let instanceID = defaultInstanceID else {
            throw APIError.other(message: "No default Instance")
        }
        try await api.clearAppData(instanceID: instanceID, package: package)
        return "Data for \(package) cleared"
    }

    // MARK: - Icon cache

    func requestIcons(for apps: [StasisTransport.App]) {
        for app in apps {
            requestIcon(for: app)
        }
    }

    func requestIcon(for app: StasisTransport.App) {
        let key = app.package
        guard iconCache[key] == nil, !iconMissing.contains(key), iconTasks[key] == nil, let api else { return }
        let instanceID = app.instance_id
        let package = app.package
        iconTasks[key] = Task { [weak self] in
            let data = try? await api.appIcon(instanceID: instanceID, package: package)
            guard let self else { return }
            self.iconTasks[key] = nil
            if let data, let image = UIImage(data: data) {
                self.iconCache[key] = image
            } else {
                self.iconMissing.insert(key)
            }
        }
    }
}
