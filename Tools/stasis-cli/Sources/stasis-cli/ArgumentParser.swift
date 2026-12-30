import Foundation
import StasisTransport

struct ParsedOptions: Sendable {
    var baseURL: String?
    var token: String?
    var pin: String?
    var json = false
    var help = false
    var command: String?
    var positionals: [String] = []
    var obb: [String] = []
    var obbProvided = false
    var seconds: TimeInterval?
    var timeout: TimeInterval?
    var limit: Int?
}

enum CLICommand: String, Sendable {
    case status
    case apps
    case logs
    case pair
    case upload
    case session
}

struct ParsedCommand: Sendable {
    let command: CLICommand
    let options: ParsedOptions
}

enum CLIArgumentParser {
    static func parse(_ args: [String]) throws -> ParsedOptions {
        var options = ParsedOptions()
        var index = 0
        var collectingObb = false
        var endOfOptions = false

        while index < args.count {
            let arg = args[index]
            index += 1

            if endOfOptions {
                if options.command == nil {
                    options.command = arg
                    collectingObb = false
                } else if collectingObb {
                    options.obb.append(arg)
                } else {
                    options.positionals.append(arg)
                }
                continue
            }

            if arg == "--" {
                endOfOptions = true
                collectingObb = false
                continue
            }

            if arg == "--help" || arg == "-h" {
                options.help = true
                continue
            }

            if arg.hasPrefix("--") {
                let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0])
                let inline = parts.count > 1 ? String(parts[1]) : nil
                switch name {
                case "--json":
                    guard inline == nil else {
                        throw CLIError.usage("\(name) does not accept a value", code: "invalid_argument")
                    }
                    options.json = true
                    collectingObb = false
                case "--base-url":
                    options.baseURL = try takeValue(name, inline, args, &index)
                    collectingObb = false
                case "--token":
                    options.token = try takeValue(name, inline, args, &index)
                    collectingObb = false
                case "--pin":
                    options.pin = try takeValue(name, inline, args, &index)
                    collectingObb = false
                case "--seconds":
                    let raw = try takeValue(name, inline, args, &index)
                    options.seconds = try parseTimeInterval(raw, name: name, allowZero: true)
                    collectingObb = false
                case "--timeout":
                    let raw = try takeValue(name, inline, args, &index)
                    options.timeout = try parseTimeInterval(raw, name: name, allowZero: false)
                    collectingObb = false
                case "--limit":
                    let raw = try takeValue(name, inline, args, &index)
                    guard let n = Int(raw), n >= 1, n <= 1000 else {
                        throw CLIError.usage("--limit must be an integer between 1 and 1000", code: "invalid_argument")
                    }
                    options.limit = n
                    collectingObb = false
                case "--obb":
                    options.obbProvided = true
                    if let inline {
                        guard !inline.isEmpty else {
                            throw CLIError.usage("missing value for \(name)", code: "missing_value")
                        }
                        options.obb.append(inline)
                    }
                    collectingObb = true
                default:
                    throw CLIError.usage("unknown option \(name)", code: "unknown_option")
                }
                continue
            }

            if arg.hasPrefix("-") && arg.count > 1 {
                throw CLIError.usage("unknown option \(arg)", code: "unknown_option")
            }

            if options.command == nil {
                options.command = arg
                collectingObb = false
            } else if collectingObb {
                guard options.command == "upload" else {
                    throw CLIError.usage("--obb is only valid for upload", code: "unexpected_argument")
                }
                options.obb.append(arg)
            } else {
                options.positionals.append(arg)
            }
        }

        return options
    }

    static func validate(_ options: ParsedOptions) throws -> ParsedCommand {
        guard let rawCommand = options.command else {
            throw CLIError.usage("missing command", code: "missing_command")
        }
        guard let command = CLICommand(rawValue: rawCommand) else {
            throw CLIError.usage("unknown command \(rawCommand)", code: "unknown_command")
        }

        if options.obbProvided || !options.obb.isEmpty {
            guard command == .upload else {
                throw CLIError.usage("--obb is only valid for upload", code: "unexpected_argument")
            }
        }

        if options.seconds != nil && command != .session {
            throw CLIError.usage("--seconds is only valid for session", code: "unexpected_argument")
        }

        if options.timeout != nil && command != .upload && command != .session {
            throw CLIError.usage("--timeout is only valid for upload or session", code: "unexpected_argument")
        }
        if options.limit != nil && command != .logs {
            throw CLIError.usage("--limit is only valid for logs", code: "unexpected_argument")
        }

        switch command {
        case .status, .apps, .logs, .pair:
            guard options.positionals.isEmpty else {
                throw CLIError.usage(
                    "unexpected argument \(options.positionals[0])",
                    code: "unexpected_argument"
                )
            }
        case .upload:
            guard !options.positionals.isEmpty else {
                throw CLIError.usage("upload requires at least one file", code: "missing_argument")
            }
            if options.obbProvided && options.obb.isEmpty {
                throw CLIError.usage("missing value for --obb", code: "missing_value")
            }
        case .session:
            guard options.positionals.count == 1, !options.positionals[0].isEmpty else {
                let message = options.positionals.isEmpty
                    ? "session requiere <package>"
                    : "session accepts a single <package>"
                throw CLIError.usage(message, code: "missing_argument")
            }
        }

        return ParsedCommand(command: command, options: options)
    }

    private static func takeValue(
        _ name: String,
        _ inline: String?,
        _ args: [String],
        _ index: inout Int
    ) throws -> String {
        if let inline {
            guard !inline.isEmpty else {
                throw CLIError.usage("missing value for \(name)", code: "missing_value")
            }
            return inline
        }
        guard index < args.count else {
            throw CLIError.usage("missing value for \(name)", code: "missing_value")
        }
        let value = args[index]
        if value.hasPrefix("--") || value == "-h" {
            throw CLIError.usage("missing value for \(name)", code: "missing_value")
        }
        index += 1
        return value
    }

    private static func parseTimeInterval(
        _ raw: String,
        name: String,
        allowZero: Bool
    ) throws -> TimeInterval {
        guard let value = Double(raw),
              value.isFinite,
              allowZero ? value >= 0 : value > 0 else {
            throw CLIError.usage("invalid value for \(name): \(raw)", code: "invalid_argument")
        }
        return value
    }
}

struct APIContext: Sendable {
    let profile: ServerProfile
    let token: String
    let api: StasisAPI
}

enum CLIConfiguration {
    static func makeAPIContext(
        from options: ParsedOptions,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> APIContext {
        let rawBase = (options.baseURL ?? environment["STASIS_BASE_URL"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawBase, !rawBase.isEmpty else {
            throw CLIError.usage(
                "missing server URL: use --base-url or STASIS_BASE_URL",
                code: "missing_base_url"
            )
        }

        let rawToken = options.token ?? environment["STASIS_TOKEN"]
        guard let rawToken, !rawToken.isEmpty else {
            throw CLIError.usage(
                "missing bearer token: use --token or STASIS_TOKEN",
                code: "missing_token"
            )
        }

        let rawPin = (options.pin ?? environment["STASIS_PIN"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawPin, !rawPin.isEmpty else {
            throw CLIError.usage(
                "missing TLS pin: use --pin or STASIS_PIN",
                code: "missing_pin"
            )
        }

        guard let url = URL(string: rawBase) else {
            throw CLIError.usage("invalid base URL", code: "invalid_base_url")
        }
        let normalized: URL
        do {
            normalized = try ServerProfile.normalizeBaseURL(url)
        } catch {
            throw CLIError.usage(
                "invalid base URL: \(error.localizedDescription)",
                code: "invalid_base_url"
            )
        }

        let profile = ServerProfile(baseURL: normalized, tlsFingerprint: rawPin)
        let api = StasisAPI(profile: profile, token: rawToken)
        return APIContext(profile: profile, token: rawToken, api: api)
    }
}
