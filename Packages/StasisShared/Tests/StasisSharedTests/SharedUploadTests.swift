import Foundation
import Testing
@testable import StasisShared

@Suite("SharedUploadManifest")
struct SharedUploadManifestTests {
    @Test func roundTripsJSON() throws {
        let manifest = SharedUploadManifest(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            files: [
                .init(filename: "base.apk", role: .files),
                .init(filename: "main.obb", role: .obb),
            ],
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            sourceApp: "com.apple.DocumentsApp"
        )
        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(SharedUploadManifest.self, from: data)
        #expect(decoded == manifest)
    }

    @Test func roleForFilename() {
        #expect(AppGroupLayout.role(for: "game.obb") == .obb)
        #expect(AppGroupLayout.role(for: "GAME.OBB") == .obb)
        #expect(AppGroupLayout.role(for: "base.apk") == .files)
        #expect(AppGroupLayout.role(for: "bundle.xapk") == .files)
        #expect(AppGroupLayout.role(for: "noext") == .files)
    }

    @Test func pendingDirectoryUsesInjectedContainer() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("stasis-shared-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let id = UUID()
        let dir = try AppGroupLayout.makePendingDirectory(id: id, containerURL: root, fileManager: fm)
        #expect(dir.path.hasSuffix("PendingUploads/\(id.uuidString)"))
        #expect(fm.fileExists(atPath: dir.path))
        #expect(AppGroupLayout.pendingDirectory(id: id, containerURL: root, fileManager: fm)?.path == dir.path)
    }

    @Test func rejectsUnsafeFilenames() {
        #expect(AppGroupLayout.isSafeFilename("base.apk"))
        #expect(!AppGroupLayout.isSafeFilename("../escape.apk"))
        #expect(!AppGroupLayout.isSafeFilename("a/b.apk"))
        #expect(!AppGroupLayout.isSafeFilename(""))
    }
}
