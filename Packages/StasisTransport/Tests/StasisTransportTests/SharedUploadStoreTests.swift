import Foundation
import Testing
import StasisShared
@testable import StasisTransport

@Suite("SharedUploadStore")
struct SharedUploadStoreTests {
    private func makeContainer() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("stasis-upload-store-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func writeUpload(root: URL, id: UUID, manifest: SharedUploadManifest, presentFiles: [String]? = nil) throws -> URL {
        let fm = FileManager.default
        let dir = try AppGroupLayout.makePendingDirectory(id: id, containerURL: root, fileManager: fm)
        for filename in presentFiles ?? manifest.files.map(\.filename) {
            try Data("x".utf8).write(to: dir.appendingPathComponent(filename))
        }
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent(AppGroupLayout.manifestName))
        return dir
    }

    @Test func pendingReturnsValidUploadsSorted() throws {
        let root = try makeContainer()
        defer { try? FileManager.default.removeItem(at: root) }
        let older = UUID()
        let newer = UUID()
        let oldManifest = SharedUploadManifest(
            id: older,
            files: [.init(filename: "base.apk", role: .files), .init(filename: "main.obb", role: .obb)],
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let newManifest = SharedUploadManifest(
            id: newer,
            files: [.init(filename: "new.apk", role: .files)],
            createdAt: Date(timeIntervalSince1970: 200)
        )
        _ = try writeUpload(root: root, id: newer, manifest: newManifest)
        _ = try writeUpload(root: root, id: older, manifest: oldManifest)

        let uploads = SharedUploadStore(containerURL: root).pending()
        #expect(uploads.map(\.id) == [older, newer])
        #expect(uploads[0].manifest.files.count == 2)
    }

    @Test func skipsCorruptOrMismatchedManifests() throws {
        let root = try makeContainer()
        defer { try? FileManager.default.removeItem(at: root) }
        let goodID = UUID()
        let badID = UUID()
        let manifest = SharedUploadManifest(id: goodID, files: [.init(filename: "a.apk", role: .files)], createdAt: Date())
        _ = try writeUpload(root: root, id: goodID, manifest: manifest)
        // mismatched manifest id
        _ = try writeUpload(root: root, id: badID, manifest: manifest)
        // missing file
        let missingID = UUID()
        let missingManifest = SharedUploadManifest(id: missingID, files: [.init(filename: "missing.apk", role: .files)], createdAt: Date())
        _ = try writeUpload(root: root, id: missingID, manifest: missingManifest, presentFiles: [])
        // unsafe filename
        let unsafeID = UUID()
        let unsafe = SharedUploadManifest(id: unsafeID, files: [.init(filename: "../x.apk", role: .files)], createdAt: Date())
        _ = try writeUpload(root: root, id: unsafeID, manifest: unsafe, presentFiles: [])

        let uploads = SharedUploadStore(containerURL: root).pending()
        #expect(uploads.map(\.id) == [goodID])
    }

    @Test func removesSingleUpload() throws {
        let root = try makeContainer()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let manifest = SharedUploadManifest(id: id, files: [.init(filename: "a.apk", role: .files)], createdAt: Date())
        _ = try writeUpload(root: root, id: id, manifest: manifest)
        let store = SharedUploadStore(containerURL: root)
        let upload = try #require(store.pending().first)
        try store.remove(upload)
        #expect(store.pending().isEmpty)
    }

    @Test func cleanupRemovesExpiredUploads() throws {
        let root = try makeContainer()
        defer { try? FileManager.default.removeItem(at: root) }
        let oldID = UUID()
        let freshID = UUID()
        let old = SharedUploadManifest(id: oldID, files: [.init(filename: "old.apk", role: .files)], createdAt: Date(timeIntervalSince1970: 0))
        let fresh = SharedUploadManifest(id: freshID, files: [.init(filename: "new.apk", role: .files)], createdAt: Date())
        _ = try writeUpload(root: root, id: oldID, manifest: old)
        _ = try writeUpload(root: root, id: freshID, manifest: fresh)
        let store = SharedUploadStore(containerURL: root)
        let removed = store.cleanupExpired(olderThan: 60, now: Date())
        #expect(removed == 1)
        #expect(store.pending().map(\.id) == [freshID])
    }
}
