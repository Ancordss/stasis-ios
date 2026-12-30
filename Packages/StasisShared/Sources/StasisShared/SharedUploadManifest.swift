import Foundation

public struct SharedUploadManifest: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case files, obb
    }

    public struct File: Codable, Equatable, Sendable {
        public let filename: String
        public let role: Role

        public init(filename: String, role: Role) {
            self.filename = filename
            self.role = role
        }
    }

    public let id: UUID
    public let files: [File]
    public let createdAt: Date
    public let sourceApp: String?

    public init(id: UUID, files: [File], createdAt: Date, sourceApp: String? = nil) {
        self.id = id
        self.files = files
        self.createdAt = createdAt
        self.sourceApp = sourceApp
    }
}
