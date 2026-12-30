import UIKit
import UniformTypeIdentifiers
import StasisShared

private let maxSharedFileCount = 64

private enum ShareError: LocalizedError, Sendable {
    case noAttachments
    case tooManyFiles(Int)
    case containerUnavailable
    case unsupportedItem
    case fileUnavailable
    case invalidFilename(String)
    case duplicateFilename(String)
    case creationFailed(String)
    case copyFailed(String, String)
    case manifestFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAttachments:
            return "No files were received to add."
        case .tooManyFiles(let count):
            return "You can add up to 64 files. \(count) were received."
        case .containerUnavailable:
            return "Could not access Stasis shared storage."
        case .unsupportedItem:
            return "This item is not a supported file."
        case .fileUnavailable:
            return "Could not read the shared file."
        case .invalidFilename(let name):
            return "The filename \"\(name)\" is invalid."
        case .duplicateFilename(let name):
            return "The file \"\(name)\" is duplicated. Rename it and try again."
        case .creationFailed(let reason):
            return "Could not prepare shared storage: \(reason)"
        case .copyFailed(let name, let reason):
            if name.isEmpty {
                return "Could not copy the file: \(reason)"
            }
            return "Could not copy \"\(name)\": \(reason)"
        case .manifestFailed(let reason):
            return "Could not save the file list: \(reason)"
        }
    }
}

private struct StagedFile: Sendable {
    let stagingURL: URL
    let sourceName: String?
    let preferredExtension: String?
}

private func copyRegularFile(at sourceURL: URL, to destinationURL: URL) throws {
    let fileManager = FileManager.default
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
        throw ShareError.unsupportedItem
    }
    if fileManager.fileExists(atPath: destinationURL.path) {
        try fileManager.removeItem(at: destinationURL)
    }
    try fileManager.copyItem(at: sourceURL, to: destinationURL)
}

private func copySecuredRegularFile(at sourceURL: URL, to destinationURL: URL) throws {
    let didStart = sourceURL.startAccessingSecurityScopedResource()
    defer {
        if didStart {
            sourceURL.stopAccessingSecurityScopedResource()
        }
    }
    try copyRegularFile(at: sourceURL, to: destinationURL)
}

@MainActor
final class ShareViewController: UIViewController {
    private enum Outcome {
        case working
        case success
        case failure(Error)
    }

    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let scrollView = UIScrollView()
    private let listStack = UIStackView()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let progressRow = UIStackView()
    private let messageLabel = UILabel()
    private let actionButton = UIButton(type: .system)

    private var outcome: Outcome = .working
    private var hasCompleted = false
    private var workTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        setUpView()
        workTask = Task { @MainActor [weak self] in
            await self?.processAttachments()
        }
    }

    // MARK: - UI

    private func setUpView() {
        view.backgroundColor = .systemBackground

        titleLabel.text = "Add to Stasis"
        titleLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header

        countLabel.text = "Preparing…"
        countLabel.font = .preferredFont(forTextStyle: .subheadline)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = .secondaryLabel
        countLabel.textAlignment = .center
        countLabel.numberOfLines = 0

        scrollView.backgroundColor = .secondarySystemBackground
        scrollView.layer.cornerRadius = 12
        scrollView.layer.cornerCurve = .continuous
        scrollView.clipsToBounds = true
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        listStack.axis = .vertical
        listStack.alignment = .fill
        listStack.spacing = 6
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(listStack)

        activityIndicator.hidesWhenStopped = true
        activityIndicator.startAnimating()

        progressView.progress = 0
        progressView.setContentHuggingPriority(.defaultLow, for: .horizontal)

        progressRow.axis = .horizontal
        progressRow.alignment = .center
        progressRow.spacing = 8
        progressRow.addArrangedSubview(activityIndicator)
        progressRow.addArrangedSubview(progressView)

        messageLabel.font = .preferredFont(forTextStyle: .headline)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.isHidden = true

        var buttonConfiguration = UIButton.Configuration.filled()
        buttonConfiguration.title = "Cancel"
        buttonConfiguration.cornerStyle = .medium
        actionButton.configuration = buttonConfiguration
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        actionButton.isHidden = true

        let mainStack = UIStackView(arrangedSubviews: [
            titleLabel,
            countLabel,
            scrollView,
            progressRow,
            messageLabel,
            actionButton
        ])
        mainStack.axis = .vertical
        mainStack.alignment = .fill
        mainStack.spacing = 12
        mainStack.setCustomSpacing(4, after: titleLabel)
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mainStack)

        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        scrollView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        let minScrollHeight = scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120)
        minScrollHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            mainStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            mainStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            mainStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),

            listStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            listStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 12),
            listStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -12),
            listStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            listStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -24),

            minScrollHeight,
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    private func setActionButtonTitle(_ title: String) {
        var configuration = actionButton.configuration
        configuration?.title = title
        actionButton.configuration = configuration
    }

    private func clearList() {
        for arrangedSubview in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(arrangedSubview)
            arrangedSubview.removeFromSuperview()
        }
    }

    private func addFileRow(_ text: String) {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingMiddle
        listStack.addArrangedSubview(label)
    }

    private func showPreviewRows(for providers: [NSItemProvider]) {
        clearList()
        for provider in providers.prefix(maxSharedFileCount) {
            let rawName = provider.suggestedName ?? ""
            let sanitized = Self.sanitizeFilename(rawName)
            addFileRow(sanitized.isEmpty ? "File" : sanitized)
        }
    }

    private func showFinalRows(_ files: [SharedUploadManifest.File]) {
        clearList()
        for file in files {
            let text = file.role == .obb ? "\(file.filename) · OBB" : file.filename
            addFileRow(text)
        }
    }

    private func showSuccess(files: [SharedUploadManifest.File]) {
        outcome = .success
        countLabel.text = files.count == 1 ? "1 file added" : "\(files.count) files added"
        showFinalRows(files)
        messageLabel.text = "Files added to Stasis"
        messageLabel.textColor = .label
        messageLabel.isHidden = false
        progressView.setProgress(1, animated: false)
        activityIndicator.stopAnimating()
        progressRow.isHidden = true
        setActionButtonTitle("Close")
        actionButton.isHidden = false
    }

    private func showError(_ error: Error) {
        outcome = .failure(error)
        if let shareError = error as? ShareError, let description = shareError.errorDescription {
            messageLabel.text = description
        } else {
            messageLabel.text = "Could not add files: \(error.localizedDescription)"
        }
        messageLabel.textColor = .systemRed
        messageLabel.isHidden = false
        activityIndicator.stopAnimating()
        progressRow.isHidden = true
        setActionButtonTitle("Cancel")
        actionButton.isHidden = false
    }

    private func updateProgress(completed: Int, total: Int) {
        guard total > 0 else { return }
        progressView.setProgress(Float(completed) / Float(total), animated: true)
    }

    @objc private func actionTapped() {
        guard !hasCompleted else { return }
        switch outcome {
        case .working:
            return
        case .success:
            hasCompleted = true
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        case .failure(let error):
            hasCompleted = true
            extensionContext?.cancelRequest(withError: error)
        }
    }

    // MARK: - Processing

    private func processAttachments() async {
        let providers = attachmentProviders()
        showPreviewRows(for: providers)

        if providers.isEmpty {
            countLabel.text = "0 files"
            showError(ShareError.noAttachments)
            return
        }

        countLabel.text = providers.count == 1 ? "1 file" : "\(providers.count) files"

        guard providers.count <= maxSharedFileCount else {
            showError(ShareError.tooManyFiles(providers.count))
            return
        }

        guard let containerURL = AppGroupLayout.containerURL() else {
            showError(ShareError.containerUnavailable)
            return
        }

        let uploadID = UUID()
        let directory: URL
        do {
            directory = try AppGroupLayout.makePendingDirectory(id: uploadID, containerURL: containerURL)
        } catch {
            showError(ShareError.creationFailed(error.localizedDescription))
            return
        }

        do {
            let manifest = try await copyAttachments(providers: providers, id: uploadID, directory: directory)
            try writeManifest(manifest, to: directory)
            showSuccess(files: manifest.files)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            if let shareError = error as? ShareError {
                showError(shareError)
            } else {
                showError(ShareError.copyFailed("", error.localizedDescription))
            }
        }
    }

    private func attachmentProviders() -> [NSItemProvider] {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return [] }
        return items.flatMap { $0.attachments ?? [] }
    }

    private func copyAttachments(providers: [NSItemProvider], id: UUID, directory: URL) async throws -> SharedUploadManifest {
        var files: [SharedUploadManifest.File] = []
        var usedNames: Set<String> = []

        for (index, provider) in providers.enumerated() {
            if Task.isCancelled {
                throw ShareError.fileUnavailable
            }
            countLabel.text = "Copying \(index + 1) of \(providers.count)…"

            let staged = try await stage(provider: provider, into: directory)
            let filename = try resolveFilename(
                suggestedName: provider.suggestedName,
                sourceName: staged.sourceName,
                preferredExtension: staged.preferredExtension
            )
            let normalizedName = filename.lowercased()
            guard !usedNames.contains(normalizedName) else {
                throw ShareError.duplicateFilename(filename)
            }
            let destinationURL = directory.appendingPathComponent(filename, isDirectory: false)
            guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
                throw ShareError.duplicateFilename(filename)
            }

            do {
                try FileManager.default.moveItem(at: staged.stagingURL, to: destinationURL)
            } catch {
                throw ShareError.copyFailed(filename, error.localizedDescription)
            }

            usedNames.insert(normalizedName)
            files.append(
                SharedUploadManifest.File(
                    filename: filename,
                    role: AppGroupLayout.role(for: filename)
                )
            )
            updateProgress(completed: index + 1, total: providers.count)
        }

        return SharedUploadManifest(id: id, files: files, createdAt: Date(), sourceApp: nil)
    }

    private func writeManifest(_ manifest: SharedUploadManifest, to directory: URL) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(manifest)
        } catch {
            throw ShareError.manifestFailed(error.localizedDescription)
        }
        let manifestURL = directory.appendingPathComponent(AppGroupLayout.manifestName, isDirectory: false)
        do {
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            throw ShareError.manifestFailed(error.localizedDescription)
        }
    }

    private func stage(provider: NSItemProvider, into directory: URL) async throws -> StagedFile {
        let identifiers = provider.registeredTypeIdentifiers
        let urlTypeIdentifier = identifiers.first { identifier in
            identifier == UTType.url.identifier
                || identifier == UTType.fileURL.identifier
                || UTType(identifier)?.conforms(to: .url) == true
        }
        let dataTypeIdentifier = identifiers.first { identifier in
            guard identifier != urlTypeIdentifier, let type = UTType(identifier) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .url)
        } ?? identifiers.first { identifier in
            identifier != urlTypeIdentifier
                && identifier != UTType.url.identifier
                && identifier != UTType.fileURL.identifier
        }

        if let urlTypeIdentifier {
            do {
                if let sourceURL = try await loadItemURL(provider: provider, typeIdentifier: urlTypeIdentifier) {
                    guard sourceURL.isFileURL else {
                        throw ShareError.unsupportedItem
                    }
                    let preferredExtension = UTType(urlTypeIdentifier)?.preferredFilenameExtension
                    return try await stageFileURL(sourceURL, preferredExtension: preferredExtension, into: directory)
                }
            } catch let shareError as ShareError {
                throw shareError
            } catch {
                if let dataTypeIdentifier {
                    return try await stageFileRepresentation(
                        provider: provider,
                        typeIdentifier: dataTypeIdentifier,
                        into: directory
                    )
                }
                throw ShareError.fileUnavailable
            }
        }

        if let dataTypeIdentifier {
            return try await stageFileRepresentation(
                provider: provider,
                typeIdentifier: dataTypeIdentifier,
                into: directory
            )
        }

        throw ShareError.unsupportedItem
    }

    private func loadItemURL(provider: NSItemProvider, typeIdentifier: String) async throws -> URL? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL?, Error>) in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let url = item as? NSURL {
                    continuation.resume(returning: url as URL)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func stageFileURL(
        _ sourceURL: URL,
        preferredExtension: String?,
        into directory: URL
    ) async throws -> StagedFile {
        let stagingURL = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: false)
        do {
            try await Task.detached(priority: .userInitiated) {
                try copySecuredRegularFile(at: sourceURL, to: stagingURL)
            }.value
        } catch let shareError as ShareError {
            throw shareError
        } catch {
            throw ShareError.copyFailed(sourceURL.lastPathComponent, error.localizedDescription)
        }
        return StagedFile(
            stagingURL: stagingURL,
            sourceName: sourceURL.lastPathComponent,
            preferredExtension: preferredExtension
        )
    }

    private func stageFileRepresentation(
        provider: NSItemProvider,
        typeIdentifier: String,
        into directory: URL
    ) async throws -> StagedFile {
        let preferredExtension = UTType(typeIdentifier)?.preferredFilenameExtension
        let stagingURL = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: false)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<StagedFile, Error>) in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let url else {
                    continuation.resume(throwing: ShareError.fileUnavailable)
                    return
                }
                do {
                    try copyRegularFile(at: url, to: stagingURL)
                    continuation.resume(
                        returning: StagedFile(
                            stagingURL: stagingURL,
                            sourceName: url.lastPathComponent,
                            preferredExtension: preferredExtension
                        )
                    )
                } catch let shareError as ShareError {
                    continuation.resume(throwing: shareError)
                } catch {
                    continuation.resume(
                        throwing: ShareError.copyFailed(url.lastPathComponent, error.localizedDescription)
                    )
                }
            }
        }
    }

    // MARK: - Filenames

    private func resolveFilename(
        suggestedName: String?,
        sourceName: String?,
        preferredExtension: String?
    ) throws -> String {
        let suggested = suggestedName.map(Self.sanitizeFilename) ?? ""
        let source = sourceName.map(Self.sanitizeFilename) ?? ""

        var candidate: String
        if !suggested.isEmpty, !Self.isGenericName(suggested) {
            candidate = suggested
        } else if !source.isEmpty, !Self.isGenericName(source) {
            candidate = source
        } else if !suggested.isEmpty {
            candidate = suggested
        } else if !source.isEmpty {
            candidate = source
        } else {
            candidate = "File"
        }

        if Self.isGenericName(candidate) {
            let preservedExtension = (candidate as NSString).pathExtension
            candidate = preservedExtension.isEmpty ? "File" : "File.\(preservedExtension)"
        }

        if (candidate as NSString).pathExtension.isEmpty,
           let preferredExtension {
            let extensionName = preferredExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !extensionName.isEmpty {
                candidate += ".\(extensionName)"
            }
        }

        candidate = Self.sanitizeFilename(candidate)
        guard !candidate.isEmpty, AppGroupLayout.isSafeFilename(candidate) else {
            throw ShareError.invalidFilename(candidate.isEmpty ? "File" : candidate)
        }

        candidate = Self.truncateFilename(candidate)
        guard AppGroupLayout.isSafeFilename(candidate) else {
            throw ShareError.invalidFilename(candidate)
        }
        return candidate
    }

    private nonisolated static func sanitizeFilename(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: "\\", with: "/")
        if let lastSlash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: lastSlash)...])
        }

        var cleaned = ""
        cleaned.reserveCapacity(name.count)
        for character in name {
            let isControl = character.unicodeScalars.contains { scalar in
                scalar.value == 0 || CharacterSet.controlCharacters.contains(scalar)
            }
            if character == "/" || character == "\\" || isControl {
                cleaned.append("_")
            } else {
                cleaned.append(character)
            }
        }

        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "." || trimmed == ".." {
            return ""
        }
        return trimmed
    }

    private nonisolated static func isGenericName(_ name: String) -> Bool {
        let base = (name as NSString)
            .deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if base.isEmpty || base == "." || base == ".." || base == "file" {
            return true
        }
        if base == "item" {
            return true
        }
        if base.hasPrefix("item "), Int(base.dropFirst(5)) != nil {
            return true
        }
        return false
    }

    private nonisolated static func truncateFilename(_ name: String, maxCharacters: Int = 200) -> String {
        guard name.count > maxCharacters else { return name }
        let nsName = name as NSString
        let fileExtension = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        let suffix = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        let maxStemLength = max(1, maxCharacters - suffix.count)
        return String(stem.prefix(maxStemLength)) + suffix
    }
}
