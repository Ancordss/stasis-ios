import Foundation
import StasisShared

/// Builds the multipart/form-data body lazily (`InputStream`) without reading
/// whole files into memory.
public enum MultipartFormData {
    public static let maxFiles = 64
    public static let maxOBBs = 64

    public static func makeBoundary() -> String {
        "StasisBoundary-\(UUID().uuidString)"
    }

    public static func build(
        files: [URL],
        obb: [URL] = [],
        boundary: String = MultipartFormData.makeBoundary()
    ) throws -> (stream: InputStream, contentType: String, contentLength: Int) {
        guard isValidBoundary(boundary) else {
            throw APIError.invalidUpload
        }
        guard !files.isEmpty else {
            throw APIError.invalidUpload
        }
        guard files.count <= maxFiles, obb.count <= maxOBBs else {
            throw APIError.invalidUpload
        }

        let fileParts = try validatedParts(files, role: "files")
        let obbParts = try validatedParts(obb, role: "obb")
        try validateBundleMixing(fileParts)

        var segments: [MultipartSegment] = []
        var totalLength: Int64 = 0

        for part in fileParts + obbParts {
            let header = partHeader(boundary: boundary, field: part.field, filename: part.filename)
            segments.append(.data(header))
            totalLength += Int64(header.count)
            segments.append(.file(part.url))
            totalLength += part.size
            let separator = Data("\r\n".utf8)
            segments.append(.data(separator))
            totalLength += Int64(separator.count)
        }

        let closing = Data("--\(boundary)--\r\n".utf8)
        segments.append(.data(closing))
        totalLength += Int64(closing.count)

        guard totalLength >= 0, totalLength <= Int64(Int.max) else {
            throw APIError.invalidUpload
        }
        let stream = MultipartInputStream(segments: segments)
        return (
            stream: stream,
            contentType: "multipart/form-data; boundary=\(boundary)",
            contentLength: Int(totalLength)
        )
    }

    // MARK: - Validation

    private struct Part {
        let field: String
        let filename: String
        let url: URL
        let size: Int64
    }

    private static let bundleExtensions: Set<String> = ["apks", "xapk", "apkm"]

    private static func validatedParts(_ urls: [URL], role: String) throws -> [Part] {
        var seen = Set<String>()
        var parts: [Part] = []
        parts.reserveCapacity(urls.count)
        for url in urls {
            let filename = try validatedFilename(for: url)
            guard seen.insert(filename).inserted else {
                throw APIError.invalidUpload
            }
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            } catch {
                throw APIError.invalidUpload
            }
            guard (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let number = attributes[.size] as? NSNumber else {
                throw APIError.invalidUpload
            }
            parts.append(
                Part(
                    field: role,
                    filename: filename,
                    url: url,
                    size: number.int64Value
                )
            )
        }
        return parts
    }

    private static func validatedFilename(for url: URL) throws -> String {
        let raw = url.lastPathComponent
        guard isSafeFilename(raw) else {
            throw APIError.invalidUpload
        }
        if let decoded = raw.removingPercentEncoding, decoded != raw, !isSafeFilename(decoded) {
            throw APIError.invalidUpload
        }
        return raw
    }

    private static func isSafeFilename(_ name: String) -> Bool {
        guard AppGroupLayout.isSafeFilename(name) else { return false }
        guard name != ".", name != ".." else { return false }
        for scalar in name.unicodeScalars {
            if scalar == "\"" || scalar == "\r" || scalar == "\n" {
                return false
            }
        }
        return true
    }

    private static func validateBundleMixing(_ parts: [Part]) throws {
        guard parts.count > 1 else { return }
        let hasBundle = parts.contains { part in
            let ext = (part.filename as NSString).pathExtension.lowercased()
            return bundleExtensions.contains(ext)
        }
        if hasBundle {
            throw APIError.invalidUpload
        }
    }

    private static func isValidBoundary(_ boundary: String) -> Bool {
        guard !boundary.isEmpty, boundary.utf8.count <= 70 else { return false }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.+")
        return boundary.allSatisfy { allowed.contains($0) }
    }

    private static func partHeader(boundary: String, field: String, filename: String) -> Data {
        let text = "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(filename)\"\r\n"
            + "Content-Type: application/octet-stream\r\n"
            + "\r\n"
        return Data(text.utf8)
    }
}

enum MultipartSegment {
    case data(Data)
    case file(URL)
}

/// Lazy InputStream that walks data and file segments via `InputStream(url:)`.
final class MultipartInputStream: InputStream, @unchecked Sendable {
    private let segments: [MultipartSegment]
    private var index = 0
    private var dataOffset = 0
    private var currentFile: InputStream?
    private var opened = false
    private var closed = false
    private var atEnd = false
    private var failure: Error?
    private var streamDelegate: StreamDelegate?
    private var scheduledRunLoop: RunLoop?
    private var scheduledMode: RunLoop.Mode?

    override var delegate: StreamDelegate? {
        get { streamDelegate }
        set { streamDelegate = newValue }
    }

    override func schedule(in aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {
        scheduledRunLoop = aRunLoop
        scheduledMode = mode
        scheduleReport()
    }

    override func remove(from aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {
        if scheduledLockMatches(aRunLoop, mode: mode) {
            scheduledRunLoop = nil
            scheduledMode = nil
        }
    }

    override func property(forKey key: Stream.PropertyKey) -> Any? {
        nil
    }

    override func setProperty(_ property: Any?, forKey key: Stream.PropertyKey) -> Bool {
        false
    }

    private func scheduledLockMatches(_ runLoop: RunLoop, mode: RunLoop.Mode) -> Bool {
        guard let scheduledRunLoop, let scheduledMode else { return false }
        return scheduledRunLoop === runLoop && scheduledMode == mode
    }

    private func scheduleReport() {
        guard let scheduledRunLoop else { return }
        scheduledRunLoop.perform { [weak self] in
            self?.notifyDelegate()
        }
    }

    private func notifyDelegate() {
        guard let streamDelegate else { return }
        streamDelegate.stream?(self, handle: .openCompleted)
        if failure != nil {
            streamDelegate.stream?(self, handle: .errorOccurred)
        } else if hasBytesAvailable {
            streamDelegate.stream?(self, handle: .hasBytesAvailable)
        } else {
            streamDelegate.stream?(self, handle: .endEncountered)
        }
    }

    init(segments: [MultipartSegment]) {
        self.segments = segments
        super.init(data: Data())
    }

    func makeFreshInputStream() -> InputStream {
        MultipartInputStream(segments: segments)
    }

    override func open() {
        opened = true
        closed = false
        atEnd = false
        scheduleReport()
    }

    override func close() {
        currentFile?.close()
        currentFile = nil
        opened = false
        closed = true
    }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard !closed else { return -1 }
        if !opened {
            opened = true
        }
        guard len > 0 else { return 0 }
        var written = 0

        while written < len {
            if let file = currentFile {
                let count = file.read(buffer.advanced(by: written), maxLength: len - written)
                if count > 0 {
                    written += count
                    continue
                }
                if count < 0 {
                    failure = file.streamError
                    file.close()
                    currentFile = nil
                    if written > 0 {
                        return written
                    }
                    return -1
                }
                file.close()
                currentFile = nil
                continue
            }

            guard index < segments.count else {
                atEnd = true
                break
            }

            switch segments[index] {
            case .data(let data):
                let remaining = data.count - dataOffset
                if remaining <= 0 {
                    index += 1
                    dataOffset = 0
                    continue
                }
                let count = min(remaining, len - written)
                data.withUnsafeBytes { raw in
                    guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                    buffer.advanced(by: written).update(from: base.advanced(by: dataOffset), count: count)
                }
                dataOffset += count
                written += count
                if dataOffset >= data.count {
                    index += 1
                    dataOffset = 0
                }

            case .file(let url):
                guard let stream = InputStream(url: url) else {
                    failure = APIError.invalidUpload
                    if written > 0 {
                        return written
                    }
                    return -1
                }
                stream.open()
                currentFile = stream
                index += 1
            }
        }

        if written == 0, index >= segments.count, currentFile == nil {
            atEnd = true
        }
        if written > 0 {
            scheduleReport()
        }
        return written
    }

    override var hasBytesAvailable: Bool {
        if closed || atEnd || failure != nil {
            return false
        }
        if index < segments.count {
            return true
        }
        return currentFile?.hasBytesAvailable ?? false
    }

    override var streamStatus: Stream.Status {
        if failure != nil {
            return .error
        }
        if closed {
            return .closed
        }
        if !opened {
            return .notOpen
        }
        if atEnd || (index >= segments.count && currentFile == nil) {
            return .atEnd
        }
        return .open
    }

    override var streamError: Error? {
        failure ?? currentFile?.streamError
    }
}
