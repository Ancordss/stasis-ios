import Foundation

public enum AppGroupLayout {
    public static let groupIdentifier = "group.app.stasis.ios"
    public static let pendingRoot = "PendingUploads"
    public static let manifestName = "manifest.json"

    public static func containerURL(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)
    }

    public static func pendingRootURL(containerURL: URL? = nil, fileManager: FileManager = .default) -> URL? {
        let base = containerURL ?? self.containerURL(fileManager: fileManager)
        return base?.appendingPathComponent(pendingRoot, isDirectory: true)
    }

    public static func pendingDirectory(id: UUID, containerURL: URL? = nil, fileManager: FileManager = .default) -> URL? {
        pendingRootURL(containerURL: containerURL, fileManager: fileManager)?
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    @discardableResult
    public static func makePendingDirectory(id: UUID, containerURL: URL, fileManager: FileManager = .default) throws -> URL {
        guard let dir = pendingDirectory(id: id, containerURL: containerURL, fileManager: fileManager) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func role(for filename: String) -> SharedUploadManifest.Role {
        filename.lowercased().hasSuffix(".obb") ? .obb : .files
    }

    public static func isSafeFilename(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }
}
