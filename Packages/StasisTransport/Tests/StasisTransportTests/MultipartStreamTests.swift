import Foundation
import Testing
@testable import StasisTransport

private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("stasis-multipart-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeFile(
    in directory: URL,
    name: String,
    content: Data = Data(),
    subdirectory: String? = nil
) throws -> URL {
    var parent = directory
    if let subdirectory {
        parent = directory.appendingPathComponent(subdirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    }
    let url = parent.appendingPathComponent(name)
    try content.write(to: url)
    return url
}

private func readStream(_ stream: InputStream, chunkSize: Int = 3) throws -> Data {
    stream.open()
    defer { stream.close() }
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    while true {
        let count = stream.read(&buffer, maxLength: chunkSize)
        if count > 0 {
            result.append(contentsOf: buffer[0..<count])
        } else if count == 0 {
            break
        } else {
            throw stream.streamError ?? APIError.invalidUpload
        }
    }
    return result
}

@Suite("MultipartStream")
struct MultipartStreamTests {
    @Test func buildStreamsExactMultipartBytesAndContentLength() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = try makeFile(in: dir, name: "base.apk", content: Data("apk-base".utf8))
        let split = try makeFile(in: dir, name: "split.apk", content: Data("apk-split".utf8))
        let obb = try makeFile(in: dir, name: "main.obb", content: Data("obb-main".utf8))
        let boundary = "----StasisTestBoundary"

        let built = try MultipartFormData.build(files: [base, split], obb: [obb], boundary: boundary)

        let expectedLines: [String] = [
            "--\(boundary)\r\n",
            "Content-Disposition: form-data; name=\"files\"; filename=\"base.apk\"\r\n",
            "Content-Type: application/octet-stream\r\n",
            "\r\n",
            "apk-base\r\n",
            "--\(boundary)\r\n",
            "Content-Disposition: form-data; name=\"files\"; filename=\"split.apk\"\r\n",
            "Content-Type: application/octet-stream\r\n",
            "\r\n",
            "apk-split\r\n",
            "--\(boundary)\r\n",
            "Content-Disposition: form-data; name=\"obb\"; filename=\"main.obb\"\r\n",
            "Content-Type: application/octet-stream\r\n",
            "\r\n",
            "obb-main\r\n",
            "--\(boundary)--\r\n",
        ]
        let expected = Data(expectedLines.joined().utf8)

        #expect(built.contentType == "multipart/form-data; boundary=\(boundary)")
        #expect(built.contentLength == expected.count)
        let actual = try readStream(built.stream, chunkSize: 2)
        #expect(actual == expected)
    }

    @Test func streamCanProduceFreshCopyForNeedNewBodyStream() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let content = Data((0..<4096).map { UInt8($0 % 251) })
        let file = try makeFile(in: dir, name: "base.apk", content: content)
        let built = try MultipartFormData.build(files: [file], obb: [], boundary: "BOUNDARY")

        let first = try readStream(built.stream, chunkSize: 97)
        #expect(first.count == built.contentLength)
        #expect(first.range(of: content) != nil)

        let multipart = try #require(built.stream as? MultipartInputStream)
        let fresh = multipart.makeFreshInputStream()
        let second = try readStream(fresh, chunkSize: 13)
        #expect(second == first)
        #expect(second.count == built.contentLength)
    }

    @Test func rejectsMissingFiles() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let obb = try makeFile(in: dir, name: "main.obb", content: Data("obb".utf8))
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [], obb: [obb], boundary: "BOUNDARY")
        }
    }

    @Test func rejectsTooManyFilesAndOBBs() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var files: [URL] = []
        for index in 0..<MultipartFormData.maxFiles {
            files.append(try makeFile(in: dir, name: "file\(index).apk", content: Data("x".utf8)))
        }
        let extraFile = try makeFile(in: dir, name: "extra.apk", content: Data("x".utf8))
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: files + [extraFile], obb: [], boundary: "BOUNDARY")
        }

        let base = try makeFile(in: dir, name: "base.apk", content: Data("apk".utf8))
        var obbs: [URL] = []
        for index in 0..<MultipartFormData.maxOBBs {
            obbs.append(try makeFile(in: dir, name: "obb\(index).obb", content: Data("o".utf8)))
        }
        let extraOBB = try makeFile(in: dir, name: "extra.obb", content: Data("o".utf8))
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [base], obb: obbs + [extraOBB], boundary: "BOUNDARY")
        }

        let maxFilesBuilt = try MultipartFormData.build(files: files, obb: [], boundary: "BOUNDARY")
        #expect(maxFilesBuilt.contentLength > 0)
        let maxOBBsBuilt = try MultipartFormData.build(files: [base], obb: obbs, boundary: "BOUNDARY")
        #expect(maxOBBsBuilt.contentLength > 0)
    }

    @Test func rejectsDuplicateBasenamesWithinFilesAndWithinOBB() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try makeFile(in: dir, name: "base.apk", content: Data("a".utf8), subdirectory: "one")
        let second = try makeFile(in: dir, name: "base.apk", content: Data("b".utf8), subdirectory: "two")
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [first, second], obb: [], boundary: "BOUNDARY")
        }

        let apk = try makeFile(in: dir, name: "base.apk", content: Data("apk".utf8), subdirectory: "three")
        let obbOne = try makeFile(in: dir, name: "main.obb", content: Data("1".utf8), subdirectory: "four")
        let obbTwo = try makeFile(in: dir, name: "main.obb", content: Data("2".utf8), subdirectory: "five")
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [apk], obb: [obbOne, obbTwo], boundary: "BOUNDARY")
        }
    }

    @Test func rejectsUnsafeFilenames() {
        let badURLs: [URL] = [
            URL(string: "file:///tmp/a%2Fb.apk")!,
            URL(string: "file:///tmp/a%5Cb.apk")!,
            URL(string: "file:///tmp/%2E%2E")!,
            URL(string: "file:///tmp/.")!,
            URL(string: "file://")!,
            URL(string: "file:///tmp/%00.apk")!,
        ]
        for url in badURLs {
            #expect(throws: APIError.invalidUpload) {
                _ = try MultipartFormData.build(files: [url], obb: [], boundary: "BOUNDARY")
            }
        }
    }

    @Test func rejectsQuoteInFilename() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeFile(in: dir, name: "bad\"name.apk", content: Data("x".utf8))
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [file], obb: [], boundary: "BOUNDARY")
        }
    }

    @Test func rejectsBundleMixedWithOtherFiles() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = try makeFile(in: dir, name: "game.apks", content: Data("bundle".utf8))
        let apkm = try makeFile(in: dir, name: "game.apkm", content: Data("bundle".utf8))
        let xapk = try makeFile(in: dir, name: "game.xapk", content: Data("bundle".utf8))
        let upperBundle = try makeFile(in: dir, name: "GAME.APKS", content: Data("bundle".utf8))
        let apk = try makeFile(in: dir, name: "base.apk", content: Data("apk".utf8))
        let obb = try makeFile(in: dir, name: "main.obb", content: Data("obb".utf8))

        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [bundle, apk], obb: [], boundary: "BOUNDARY")
        }
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [apkm, apk], obb: [], boundary: "BOUNDARY")
        }
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [upperBundle, apk], obb: [], boundary: "BOUNDARY")
        }
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [xapk, bundle], obb: [], boundary: "BOUNDARY")
        }

        let single = try MultipartFormData.build(files: [xapk], obb: [obb], boundary: "BOUNDARY")
        let data = try readStream(single.stream, chunkSize: 64)
        #expect(String(decoding: data, as: UTF8.self).contains("filename=\"game.xapk\""))
        #expect(data.count == single.contentLength)
    }

    @Test func rejectsMissingFileAndInvalidBoundary() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("missing.apk")
        #expect(throws: APIError.invalidUpload) {
            _ = try MultipartFormData.build(files: [missing], obb: [], boundary: "BOUNDARY")
        }

        let file = try makeFile(in: dir, name: "base.apk", content: Data("apk".utf8))
        for boundary in ["", "bad boundary", "bad\r\nboundary", "boundary;q=1"] {
            #expect(throws: APIError.invalidUpload) {
                _ = try MultipartFormData.build(files: [file], obb: [], boundary: boundary)
            }
        }
    }
}
