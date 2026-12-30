import Darwin
import Foundation

@main
struct CLIMain {
    static func main() async {
        let code = await CLIRunner.run(arguments: Array(CommandLine.arguments.dropFirst()))
        exit(code)
    }
}

enum CLIRunner {
    @MainActor
    static func run(arguments: [String]) async -> Int32 {
        let parsed: ParsedOptions
        do {
            parsed = try CLIArgumentParser.parse(arguments)
        } catch {
            let cliError = CLIErrorMapper.map(error)
            let output = OutputWriter(jsonMode: false)
            output.reportError(cliError)
            output.err(CLIUsage.text)
            return cliError.exitCode
        }

        if parsed.help || parsed.command == "help" {
            OutputWriter(jsonMode: false).out(CLIUsage.text)
            return 0
        }

        let output = OutputWriter(jsonMode: parsed.json)
        do {
            let prepared = try CLIArgumentParser.validate(parsed)
            let context = try CLIConfiguration.makeAPIContext(from: parsed)
            switch prepared.command {
            case .status:
                try await Commands.status(context: context, output: output)
                return 0
            case .apps:
                try await Commands.apps(context: context, output: output)
                return 0
            case .logs:
                try await Commands.logs(context: context, options: prepared.options, output: output)
                return 0
            case .pair:
                try await Commands.pair(context: context, output: output)
                return 0
            case .upload:
                try await Commands.upload(
                    context: context,
                    options: prepared.options,
                    output: output
                )
                return 0
            case .session:
                return await SessionHarness.run(
                    context: context,
                    options: prepared.options,
                    output: output
                )
            }
        } catch {
            let cliError = CLIErrorMapper.map(error)
            output.reportError(cliError)
            if cliError.exitCode == 2 {
                output.err(CLIUsage.text)
            }
            return cliError.exitCode
        }
    }
}
