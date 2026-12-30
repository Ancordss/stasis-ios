import Foundation
import StasisTransport

enum CLIURL {
    static func fileURL(_ path: String) -> URL {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        return URL(fileURLWithPath: path, relativeTo: cwd).standardizedFileURL
    }
}

private struct AppsOutput: Encodable {
    let instance_id: UUID
    let apps: [App]
}

private final class UploadProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let output: OutputWriter
    private var lastPercent = -1
    private var lastUnknownBucket = -1

    init(output: OutputWriter) {
        self.output = output
    }

    func update(sent: Int64, total: Int64) {
        if total > 0 {
            let percent = Int((Double(sent) / Double(total) * 100).rounded(.down))
            lock.lock()
            let shouldEmit = percent != lastPercent
            if shouldEmit {
                lastPercent = percent
            }
            lock.unlock()
            guard shouldEmit else { return }
            output.progress("upload_progress: \(percent)% (\(sent)/\(total) bytes)")
        } else {
            let bucket = sent / (256 * 1024)
            lock.lock()
            let shouldEmit = bucket != lastUnknownBucket
            if shouldEmit {
                lastUnknownBucket = Int(bucket)
            }
            lock.unlock()
            guard shouldEmit else { return }
            output.progress("upload_progress: \(sent) bytes")
        }
    }
}

enum Commands {
    static func status(context: APIContext, output: OutputWriter) async throws {
        let status = try await context.api.status()
        if output.jsonMode {
            guard let json = encodeJSONString(status) else {
                throw CLIError.runtime(code: "encode_error", message: "Could not encode state")
            }
            output.out(json)
            return
        }

        output.out("version: \(status.version)")
        output.out("udp_port: \(status.udp_port)")
        output.out("default_instance_id: \(status.default_instance_id.uuidString.lowercased())")
        if let fingerprint = status.tls_fingerprint {
            output.out("tls_fingerprint: \(fingerprint)")
        }
        output.out("limits:")
        output.out("  max_concurrent_sessions: \(status.limits.max_concurrent_sessions)")
        output.out("  session_grace_seconds: \(status.limits.session_grace_seconds)")
        output.out("  inactivity_timeout_seconds: \(status.limits.inactivity_timeout_seconds)")
        output.out("  idle_pause_after_seconds: \(status.limits.idle_pause_after_seconds)")
        output.out("  idle_stop_after_seconds: \(status.limits.idle_stop_after_seconds)")
        output.out("  max_upload_bytes: \(status.limits.max_upload_bytes)")
    }

    static func apps(context: APIContext, output: OutputWriter) async throws {
        let status = try await context.api.status()
        let instanceID = status.default_instance_id
        let apps = try await context.api.apps(instanceID: instanceID)
        if output.jsonMode {
            let payload = AppsOutput(instance_id: instanceID, apps: apps)
            guard let json = encodeJSONString(payload) else {
                throw CLIError.runtime(code: "encode_error", message: "Could not encode app list")
            }
            output.out(json)
            return
        }

        output.out("instance_id: \(instanceID.uuidString.lowercased())")
        if apps.isEmpty {
            output.out("apps: none")
            return
        }
        for app in apps {
            let version = app.version_name.isEmpty
                ? "\(app.version_code)"
                : "\(app.version_name) (\(app.version_code))"
            output.out("\(app.package)\t\(app.label)\t\(version)")
        }
    }

    static func logs(context: APIContext, options: ParsedOptions, output: OutputWriter) async throws {
        let response = try await context.api.fetchServerLogs(limit: options.limit ?? 200)
        if output.jsonMode {
            guard let json = encodeJSONString(response) else {
                throw CLIError.runtime(code: "encode_error", message: "Could not encode logs")
            }
            output.out(json)
            return
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for entry in response.entries {
            var line = "\(formatter.string(from: entry.time)) [\(entry.level)] \(entry.message)"
            if let attrs = entry.attrs, !attrs.isEmpty {
                let rendered = attrs.keys.sorted().map { "\($0)=\(attrs[$0] ?? "")" }.joined(separator: " ")
                line += " \(rendered)"
            }
            output.out(line)
        }
        if response.entries.isEmpty {
            output.log("(no logs)")
        }
    }

    @MainActor
    static func pair(context: APIContext, output: OutputWriter) async throws {
        let pairing = try await context.api.createPairingCode()
        if output.jsonMode {
            guard let json = encodeJSONString(pairing) else {
                throw CLIError.runtime(code: "encode_error", message: "Could not encode pairing")
            }
            output.out(json)
            return
        }
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("stasis-pairing-qr.png")
        do {
            try PairingQRImage.write(uri: pairing.pairing_uri, to: imageURL)
        } catch {
            throw CLIError.runtime(
                code: "qr_render_error",
                message: error.localizedDescription
            )
        }
        if ProcessInfo.processInfo.environment["STASIS_QR_NO_OPEN"] == nil {
            PairingQRImage.open(imageURL)
        }
        output.out("expires_at: \(StasisCoding.formatISO8601(pairing.expires_at))")
        output.out("qr_image: \(imageURL.path)")
        output.out("pairing_uri: \(pairing.pairing_uri)")
    }

    static func upload(
        context: APIContext,
        options: ParsedOptions,
        output: OutputWriter
    ) async throws {
        let fileURLs = options.positionals.map { CLIURL.fileURL($0) }
        let obbURLs = options.obb.map { CLIURL.fileURL($0) }

        for url in fileURLs + obbURLs {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            guard exists, !isDirectory.boolValue else {
                throw CLIError.runtime(
                    code: "file_not_found",
                    message: "File does not exist: \(url.path)"
                )
            }
        }

        let status = try await context.api.status()
        let instanceID = status.default_instance_id

        output.log(
            "upload_start: instance=\(instanceID.uuidString.lowercased()) files=\(fileURLs.count) obb=\(obbURLs.count)"
        )
        let reporter = UploadProgressReporter(output: output)
        var current = try await context.api.uploadInstall(
            instanceID: instanceID,
            files: fileURLs,
            obb: obbURLs,
            progress: { sent, total in
                reporter.update(sent: sent, total: total)
            }
        )

        var lastState: AppInstallState?
        func announce(_ install: AppInstall) {
            guard lastState != install.state else { return }
            lastState = install.state
            output.log("install: id=\(install.id.uuidString.lowercased()) state=\(install.state.rawValue)")
        }

        announce(current)
        if current.state == .installed {
            try outputInstalled(current, output: output)
            return
        }
        if current.state == .failed {
            throw installFailure(current)
        }

        let timeout = options.timeout ?? 600
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                throw CLIError.runtime(
                    code: "install_timeout",
                    message: "Installation did not finish within \(timeout)s"
                )
            }
            let delay = min(1.0, remaining)
            try? await Task<Never, Never>.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            current = try await context.api.install(instanceID: instanceID, installID: current.id)
            announce(current)
            if current.state == .installed {
                try outputInstalled(current, output: output)
                return
            }
            if current.state == .failed {
                throw installFailure(current)
            }
        }
    }

    private static func outputInstalled(_ install: AppInstall, output: OutputWriter) throws {
        if output.jsonMode {
            guard let json = encodeJSONString(install) else {
                throw CLIError.runtime(code: "encode_error", message: "Could not encode result")
            }
            output.out(json)
            return
        }
        output.out("install_id: \(install.id.uuidString.lowercased())")
        output.out("state: \(install.state.rawValue)")
        if let package = install.package {
            output.out("package: \(package)")
        }
        if let label = install.label {
            output.out("label: \(label)")
        }
    }

    private static func installFailure(_ install: AppInstall) -> CLIError {
        let code = install.error?.code ?? "install_failed"
        let message = install.error?.message ?? "Installation failed"
        return .runtime(code: code, message: message)
    }
}
