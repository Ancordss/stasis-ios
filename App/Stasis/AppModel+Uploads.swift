import Foundation
import UIKit
import StasisShared
import StasisTransport

private struct UploadSummary {
    let title: String
    let subtitle: String
    let totalBytes: Int64
}

private enum UploadRules {
    static let fileExtensions: Set<String> = ["apk", "apks", "xapk", "apkm"]
    static let obbExtensions: Set<String> = ["obb"]
    static let bundleExtensions: Set<String> = ["apks", "xapk", "apkm"]
    static let maxFiles = 64
    static let maxOBBs = 64
}

@MainActor
extension AppModel {
    // MARK: - Uploads (Files + Shared Uploads)

    func handlePickedFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var files: [URL] = []
        var obb: [URL] = []
        for url in urls {
            if UploadRules.obbExtensions.contains(url.pathExtension.lowercased()) {
                obb.append(url)
            } else {
                files.append(url)
            }
        }
        upload(files: files, obb: obb)
    }

    func upload(files: [URL], obb: [URL]) {
        startUpload(files: files, obb: obb, sharedUploadID: nil)
    }

    func uploadShared(_ shared: SharedUpload) {
        let files = shared.manifest.files
            .filter { $0.role == .files }
            .map { shared.directoryURL.appendingPathComponent($0.filename) }
        let obb = shared.manifest.files
            .filter { $0.role == .obb }
            .map { shared.directoryURL.appendingPathComponent($0.filename) }
        startUpload(files: files, obb: obb, sharedUploadID: shared.id)
    }

    private func startUpload(files: [URL], obb: [URL], sharedUploadID: UUID?) {
        guard let api, let instanceID = defaultInstanceID else {
            presentLocalError(
                title: "Could not upload",
                message: "No Server or Instance is available. Try refreshing."
            )
            return
        }

        let access = SecurityScopedAccess(urls: files + obb)
        defer { access.stop() }

        switch validateUpload(files: files, obb: obb) {
        case .failure(let presentation):
            errorBanner = presentation
        case .success(let summary):
            errorBanner = nil
            let jobID = UUID()
            let job = InstallJob(
                id: jobID,
                title: summary.title,
                subtitle: summary.subtitle,
                files: files,
                obb: obb,
                sharedUploadID: sharedUploadID,
                phase: .uploading,
                progress: 0,
                uploadedBytes: 0,
                totalBytes: summary.totalBytes
            )
            installJobs.insert(job, at: 0)
            launchUpload(
                jobID: jobID,
                files: files,
                obb: obb,
                sharedUploadID: sharedUploadID,
                api: api,
                instanceID: instanceID
            )
        }
    }

    private func validateUpload(files: [URL], obb: [URL]) -> Result<UploadSummary, ErrorPresentation> {
        guard !files.isEmpty else {
            return .failure(.init(
                title: "Invalid upload",
                message: "Select at least one .apk, .apks, .xapk, or .apkm file.",
                action: .none
            ))
        }
        guard files.count <= UploadRules.maxFiles else {
            return .failure(.init(title: "Invalid upload", message: "Up to \(UploadRules.maxFiles) files are allowed.", action: .none))
        }
        guard obb.count <= UploadRules.maxOBBs else {
            return .failure(.init(title: "Invalid upload", message: "Up to \(UploadRules.maxOBBs) OBB files are allowed.", action: .none))
        }

        for url in files {
            let ext = url.pathExtension.lowercased()
            guard UploadRules.fileExtensions.contains(ext) else {
                return .failure(.init(
                    title: "File not allowed",
                    message: "\(url.lastPathComponent): .\(ext) extension is not supported.",
                    action: .none
                ))
            }
            guard isSafeFilename(url.lastPathComponent) else {
                return .failure(.init(title: "Invalid filename", message: url.lastPathComponent, action: .none))
            }
        }
        for url in obb {
            let ext = url.pathExtension.lowercased()
            guard UploadRules.obbExtensions.contains(ext) else {
                return .failure(.init(
                    title: "OBB file not allowed",
                    message: "\(url.lastPathComponent): OBB files must have a .obb extension.",
                    action: .none
                ))
            }
            guard isSafeFilename(url.lastPathComponent) else {
                return .failure(.init(title: "Invalid filename", message: url.lastPathComponent, action: .none))
            }
        }

        guard hasUniqueFilenames(files) else {
            return .failure(.init(
                title: "Duplicate names",
                message: "There are files with the same name in the upload. Rename them before uploading.",
                action: .none
            ))
        }
        guard hasUniqueFilenames(obb) else {
            return .failure(.init(
                title: "Duplicate names",
                message: "There are OBB files with the same name in the upload. Rename them before uploading.",
                action: .none
            ))
        }

        if files.count > 1, files.contains(where: { UploadRules.bundleExtensions.contains($0.pathExtension.lowercased()) }) {
            return .failure(.init(
                title: "Invalid upload",
                message: "Bundles (.apks, .xapk, .apkm) cannot be mixed with other files.",
                action: .none
            ))
        }

        var totalBytes: Int64 = 0
        for url in files + obb {
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard let size = (attributes[.size] as? NSNumber)?.int64Value else {
                    return .failure(.init(title: "Could not read the file", message: url.lastPathComponent, action: .none))
                }
                totalBytes += size
            } catch {
                return .failure(.init(
                    title: "File not found",
                    message: "\(url.lastPathComponent) is no longer available.",
                    action: .none
                ))
            }
        }

        if let limit = status?.limits.max_upload_bytes, limit > 0, totalBytes > limit {
            return .failure(.init(
                title: "The file exceeds the Server upload limit",
                message: "Total size: \(byteText(totalBytes)); maximum allowed: \(byteText(limit)).",
                action: .none
            ))
        }

        let isSingle = files.count + obb.count == 1
        let title = isSingle ? files[0].lastPathComponent : "\(files.count + obb.count) files"
        var subtitleParts = ["\(files.count) \(files.count == 1 ? "file" : "files")"]
        if !obb.isEmpty {
            subtitleParts.append("\(obb.count) OBB")
        }
        return .success(UploadSummary(title: title, subtitle: subtitleParts.joined(separator: " · "), totalBytes: totalBytes))
    }

    private func launchUpload(
        jobID: UUID,
        files: [URL],
        obb: [URL],
        sharedUploadID: UUID?,
        api: StasisAPI,
        instanceID: UUID
    ) {
        let progressHandler: @Sendable (Int64, Int64) -> Void = { [weak self] sent, total in
            Task { @MainActor [weak self] in
                self?.updateJobProgress(jobID, sent: sent, total: total)
            }
        }
        let task = Task { [weak self] in
            guard let self else { return }
            let access = SecurityScopedAccess(urls: files + obb)
            let install: AppInstall
            do {
                install = try await api.uploadInstall(
                    instanceID: instanceID,
                    files: files,
                    obb: obb,
                    progress: progressHandler
                )
                access.stop()
            } catch {
                access.stop()
                if !Task.isCancelled {
                    self.failJob(jobID, error: error)
                }
                return
            }
            guard !Task.isCancelled else { return }
            self.handleUploadAccepted(jobID: jobID, install: install, sharedUploadID: sharedUploadID)
            await self.pollInstall(jobID: jobID, initial: install, api: api, instanceID: instanceID)
        }
        jobTasks[jobID] = task
    }

    private func updateJobProgress(_ jobID: UUID, sent: Int64, total: Int64) {
        guard let index = installJobs.firstIndex(where: { $0.id == jobID }) else { return }
        installJobs[index].uploadedBytes = sent
        if total > 0 {
            installJobs[index].totalBytes = total
            installJobs[index].progress = min(max(Double(sent) / Double(total), 0), 1)
        }
    }

    private func handleUploadAccepted(jobID: UUID, install: AppInstall, sharedUploadID: UUID?) {
        if let sharedUploadID {
            let pending = sharedUploads.first { $0.id == sharedUploadID }
                ?? sharedStore.pending().first { $0.id == sharedUploadID }
            if let pending {
                try? sharedStore.remove(pending)
            }
            refreshSharedUploads()
        }
        guard let index = installJobs.firstIndex(where: { $0.id == jobID }) else { return }
        installJobs[index].progress = 1
        installJobs[index].installID = install.id
    }

    private func pollInstall(jobID: UUID, initial: AppInstall, api: StasisAPI, instanceID: UUID) async {
        var current = initial
        while !Task.isCancelled {
            if let finished = applyInstallState(jobID: jobID, install: current) {
                jobTasks[jobID] = nil
                if finished == .installed {
                    await refreshApps()
                }
                return
            }
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                jobTasks[jobID] = nil
                return
            }
            guard !Task.isCancelled else {
                jobTasks[jobID] = nil
                return
            }
            do {
                current = try await api.install(instanceID: instanceID, installID: current.id)
            } catch {
                jobTasks[jobID] = nil
                if Task.isCancelled { return }
                failJob(jobID, error: error)
                if let apiError = error as? APIError,
                   case .server(let httpStatus, _, _, _) = apiError,
                   httpStatus == 404 {
                    await refreshAll()
                }
                return
            }
        }
        jobTasks[jobID] = nil
    }

    /// Returns the terminal state (`installed`/`failed`) or nil to keep polling.
    private func applyInstallState(jobID: UUID, install: AppInstall) -> AppInstallState? {
        guard let index = installJobs.firstIndex(where: { $0.id == jobID }) else { return install.state }
        installJobs[index].installID = install.id
        switch install.state {
        case .validating, .installing:
            installJobs[index].phase = .polling(install.state)
            return nil
        case .installed:
            installJobs.remove(at: index)
            return .installed
        case .failed:
            let body = install.error ?? ErrorBody(code: "install_failed", message: "Installation failed on the Server.")
            installJobs[index].phase = .failed(ErrorPresentation.installFailure(body))
            return .failed
        }
    }

    private func failJob(_ jobID: UUID, error: Error) {
        jobTasks[jobID] = nil
        guard let index = installJobs.firstIndex(where: { $0.id == jobID }) else { return }
        let presentation = ErrorPresentation.from(error)
        installJobs[index].phase = .failed(presentation)
        if presentation.action == .rePair {
            errorBanner = presentation
        }
    }

    func cancelJob(_ jobID: UUID) {
        jobTasks[jobID]?.cancel()
        jobTasks[jobID] = nil
        installJobs.removeAll { $0.id == jobID }
    }

    func retryJob(_ jobID: UUID) {
        guard let job = installJobs.first(where: { $0.id == jobID }) else { return }
        cancelJob(jobID)
        startUpload(files: job.files, obb: job.obb, sharedUploadID: job.sharedUploadID)
    }

    /// Leaving AppsView cancels polling and discards in-memory Install Jobs.
    func leaveAppsScreen() {
        cancelAllJobs(clearJobs: true)
    }

    func cancelAllJobs(clearJobs: Bool) {
        for task in jobTasks.values { task.cancel() }
        jobTasks.removeAll()
        if clearJobs {
            installJobs.removeAll()
        }
    }

    // MARK: - Validation helpers

    private func hasUniqueFilenames(_ urls: [URL]) -> Bool {
        var seen = Set<String>()
        for url in urls {
            guard seen.insert(url.lastPathComponent).inserted else { return false }
        }
        return true
    }

    private func isSafeFilename(_ name: String) -> Bool {
        func safe(_ value: String) -> Bool {
            guard AppGroupLayout.isSafeFilename(value) else { return false }
            return !value.unicodeScalars.contains { $0 == "\"" || $0 == "\r" || $0 == "\n" }
        }
        guard safe(name) else { return false }
        if let decoded = name.removingPercentEncoding, decoded != name, !safe(decoded) {
            return false
        }
        return true
    }

    private func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

/// Wraps `startAccessingSecurityScopedResource`/`stop...` for Files URLs.
private final class SecurityScopedAccess {
    private var started: [URL] = []

    init(urls: [URL]) {
        for url in urls where url.startAccessingSecurityScopedResource() {
            started.append(url)
        }
    }

    func stop() {
        for url in started {
            url.stopAccessingSecurityScopedResource()
        }
        started.removeAll()
    }
}
