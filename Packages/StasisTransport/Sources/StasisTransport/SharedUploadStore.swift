import Foundation
import StasisShared

public struct SharedUpload: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let manifest: SharedUploadManifest
    public let directoryURL: URL

    public init(id: UUID, manifest: SharedUploadManifest, directoryURL: URL) {
        self.id = id
        self.manifest = manifest
        self.directoryURL = directoryURL
    }
}

public struct SharedUploadStore: @unchecked Sendable {
    private let containerURL: URL?
    private let fileManager: FileManager

    public init(containerURL: URL? = AppGroupLayout.containerURL(), fileManager: FileManager = .default) {
        self.containerURL = containerURL
        self.fileManager = fileManager
    }

    public func pending() -> [SharedUpload] {
        guard let root = AppGroupLayout.pendingRootURL(containerURL: containerURL, fileManager: fileManager),
              let entries = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return [] }

        var result: [SharedUpload] = []
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            let manifestURL = entry.appendingPathComponent(AppGroupLayout.manifestName)
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(SharedUploadManifest.self, from: data),
                  manifest.id == id,
                  !manifest.files.isEmpty
            else { continue }

            let filesValid = manifest.files.allSatisfy { file in
                AppGroupLayout.isSafeFilename(file.filename)
                    && fileManager.fileExists(atPath: entry.appendingPathComponent(file.filename).path)
            }
            guard filesValid else { continue }
            result.append(SharedUpload(id: id, manifest: manifest, directoryURL: entry))
        }
        return result.sorted { $0.manifest.createdAt < $1.manifest.createdAt }
    }

    public func remove(_ upload: SharedUpload) throws {
        try fileManager.removeItem(at: upload.directoryURL)
    }

    @discardableResult
    public func cleanupExpired(olderThan interval: TimeInterval = 7 * 24 * 60 * 60, now: Date = Date()) -> Int {
        var removed = 0
        guard let root = AppGroupLayout.pendingRootURL(containerURL: containerURL, fileManager: fileManager),
              let entries = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return 0 }

        for entry in entries {
            let manifestURL = entry.appendingPathComponent(AppGroupLayout.manifestName)
            let created: Date
            if let data = try? Data(contentsOf: manifestURL),
               let manifest = try? JSONDecoder().decode(SharedUploadManifest.self, from: data) {
                created = manifest.createdAt
            } else if let values = try? entry.resourceValues(forKeys: [.creationDateKey]),
                      let creationDate = values.creationDate {
                created = creationDate
            } else {
                continue
            }
            if now.timeIntervalSince(created) > interval {
                if (try? fileManager.removeItem(at: entry)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }
}
