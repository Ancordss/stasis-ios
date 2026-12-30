import Foundation
import StasisTransport

struct CLIErrorReport: Encodable, Sendable {
    let code: String
    let message: String
}

private struct CLIErrorEnvelope: Encodable, Sendable {
    let error: CLIErrorReport
}

final class OutputWriter: @unchecked Sendable {
    let jsonMode: Bool
    private let lock = NSLock()

    init(jsonMode: Bool) {
        self.jsonMode = jsonMode
    }

    func out(_ line: String) {
        write(line, toStandardOutput: true)
    }

    func err(_ line: String) {
        write(line, toStandardOutput: false)
    }

    /// Diagnostic/progress line: stdout in human mode, stderr in JSON mode so
    /// stdout remains a single valid JSON document.
    func log(_ line: String) {
        if jsonMode {
            err(line)
        } else {
            out(line)
        }
    }

    func progress(_ line: String) {
        log(line)
    }

    func reportError(_ error: CLIError) {
        if jsonMode {
            let envelope = CLIErrorEnvelope(
                error: CLIErrorReport(code: error.code, message: error.message)
            )
            if let encoded = encodeJSONString(envelope, pretty: false) {
                err(encoded)
                return
            }
        }
        err("error [\(error.code)]: \(error.message)")
    }

    private func write(_ line: String, toStandardOutput: Bool) {
        let data = Data((line + "\n").utf8)
        lock.lock()
        defer { lock.unlock() }
        if toStandardOutput {
            FileHandle.standardOutput.write(data)
        } else {
            FileHandle.standardError.write(data)
        }
    }
}

func encodeJSONString<T: Encodable>(_ value: T, pretty: Bool = true) -> String? {
    let encoder = StasisCoding.makeEncoder()
    encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
    guard let data = try? encoder.encode(value) else {
        return nil
    }
    return String(data: data, encoding: .utf8)
}

enum CLIUsage {
    static let text = """
    Usage: stasis-cli [global options] <command> [command options]

    Global options:
      --base-url <https://host:port>  Server base URL (env STASIS_BASE_URL)
      --token <bearer>                Bearer token (env STASIS_TOKEN)
      --pin <sha256hex>               Pinned TLS leaf SHA-256 hex; use "system-ca:" for public CA proxy (env STASIS_PIN)
      --json                          Emit JSON output
      -h, --help                      Show this help

    Commands:
      status                          Show server status
      apps                            List apps on the default instance
      logs [--limit <n>]              Tail recent Server logs (1..1000)
      pair                            Create a one-time pairing code and open its QR image
      upload <file...> [--obb <file...>] [--timeout <seconds>]
                                      Upload and install an app (default poll timeout 600s)
      session <package> [--seconds <N>] [--timeout <seconds>]
                                      Run a full app session E2E (default 8s)

    Exit codes: 0 success, 1 runtime error, 2 usage error.
    """
}
