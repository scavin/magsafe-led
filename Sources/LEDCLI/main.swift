import Darwin
import Foundation
import LEDAPICore
import LEDCore
import LEDProtocol

@main
struct MagSafeLEDCLI {
    static let version = "0.3.0"

    static func main() async {
        let code = await run(arguments: Array(CommandLine.arguments.dropFirst()))
        exit(code.rawValue)
    }

    static func run(arguments: [String]) async -> CLIExitCode {
        var isDirect = false
        var jsonOutput = false
        var args: [String] = []

        for arg in arguments {
            switch arg {
            case "--direct":
                isDirect = true
            case "--json":
                jsonOutput = true
            default:
                args.append(arg)
            }
        }

        guard let command = args.first else {
            printUsage()
            return .ok
        }
        let rest = Array(args.dropFirst())

        if isDirect {
            return await runDirect(command: command, rest: rest, json: jsonOutput)
        }

        switch command {
        case "-h", "--help", "help":
            printUsage()
            return .ok

        case "-v", "--version", "version":
            print("magsafe-led \(version)")
            return .ok

        case "probe":
            let client = IPCClient()
            if client.isReachable(), let resp = try? client.send(IPCRequest(command: .probe)), resp.ok, let probe = resp.data?.probe {
                printProbeResult(probe, json: jsonOutput, viaHelper: true)
                return (probe.isAppleSilicon && probe.aclcSupported) ? .ok : .hardwareUnsupported
            }
            return DirectRunner.runProbe(json: jsonOutput)

        case "status":
            return sendIPC(IPCRequest(command: .status), json: jsonOutput)

        case "queue":
            return sendIPC(IPCRequest(command: .queue), json: jsonOutput)

        case "stop":
            var clearQueue = false
            for flag in rest {
                if flag == "--clear-queue" {
                    clearQueue = true
                } else {
                    fputs("Unknown option for stop: \(flag)\n", stderr)
                    return .invalidArgument
                }
            }
            return sendIPC(IPCRequest(command: .stop, payload: IPCRequestPayload(clearQueue: clearQueue)), json: jsonOutput)

        case "reset":
            return sendIPC(IPCRequest(command: .reset), json: jsonOutput)

        case "green", "amber", "off":
            guard let color = LEDColor(rawValue: command) else {
                return .invalidArgument
            }
            return handleIPCLed(color: color, args: rest, json: jsonOutput)

        case "blink":
            return handleIPCBlink(args: rest, json: jsonOutput)

        case "pattern":
            return handleIPCPattern(args: rest, json: jsonOutput)

        case "install":
            return handleInstall(args: rest)

        case "uninstall":
            var purge = false
            for flag in rest {
                if flag == "--purge-config" {
                    purge = true
                } else {
                    fputs("Unknown option for uninstall: \(flag)\n", stderr)
                    return .invalidArgument
                }
            }
            return ServiceManager.uninstall(purgeConfig: purge)

        case "service":
            guard rest.first == "status" else {
                fputs("Usage: magsafe-led service status [--json]\n", stderr)
                return .invalidArgument
            }
            return ServiceManager.serviceStatus(json: jsonOutput)

        case "api":
            return handleAPI(args: rest)

        default:
            fputs("Unknown command: \(command)\n\n", stderr)
            printUsage()
            return .invalidArgument
        }
    }

    // MARK: - IPC Handlers

    private static func handleIPCLed(color: LEDColor, args: [String], json: Bool) -> CLIExitCode {
        var durationMs: Int?
        var persist = false
        var priority: TaskPriority?
        var policy: SchedulePolicy?
        var dedupeKey: String?

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--duration":
                guard i + 1 < args.count else {
                    fputs("Missing value for --duration\n", stderr)
                    return .invalidArgument
                }
                do {
                    durationMs = try DurationParser.parseMilliseconds(args[i + 1])
                } catch {
                    fputs("Error: \(error.localizedDescription)\n", stderr)
                    return .invalidArgument
                }
                i += 2
            case "--persist":
                persist = true
                i += 1
            case "--priority":
                guard i + 1 < args.count, let parsed = TaskPriority(rawValue: args[i + 1].lowercased()) else {
                    fputs("Invalid --priority (use low, normal, high, urgent)\n", stderr)
                    return .invalidArgument
                }
                priority = parsed
                i += 2
            case "--policy":
                guard i + 1 < args.count, let parsed = SchedulePolicy(rawValue: args[i + 1].lowercased()) else {
                    fputs("Invalid --policy (use enqueue, replace, coalesce)\n", stderr)
                    return .invalidArgument
                }
                policy = parsed
                i += 2
            case "--dedupe-key":
                guard i + 1 < args.count else {
                    fputs("Missing value for --dedupe-key\n", stderr)
                    return .invalidArgument
                }
                dedupeKey = args[i + 1]
                i += 2
            default:
                fputs("Unknown option: \(args[i])\n", stderr)
                return .invalidArgument
            }
        }

        let req = IPCRequest(
            command: .led,
            payload: IPCRequestPayload(
                priority: priority,
                policy: policy,
                dedupeKey: dedupeKey,
                mode: color,
                durationMs: durationMs,
                persist: persist ? true : nil
            )
        )
        return sendIPC(req, json: json)
    }

    private static func handleIPCBlink(args: [String], json: Bool) -> CLIExitCode {
        guard let target = args.first else {
            fputs("Usage: magsafe-led blink <green|amber|alternate> [--interval 500ms] [--count N | --duration 5s | --persist]\n", stderr)
            return .invalidArgument
        }

        let colors: [LEDColor]
        switch target.lowercased() {
        case "green": colors = [.green]
        case "amber": colors = [.amber]
        case "alternate": colors = [.green, .amber]
        default:
            fputs("Invalid blink target '\(target)'. Expected green, amber, or alternate.\n", stderr)
            return .invalidArgument
        }

        var intervalMs: Int?
        var count: Int?
        var durationMs: Int?
        var persist = false
        var priority: TaskPriority?
        var policy: SchedulePolicy?
        var dedupeKey: String?

        var i = 1
        while i < args.count {
            switch args[i] {
            case "--interval":
                guard i + 1 < args.count else { fputs("Missing value for --interval\n", stderr); return .invalidArgument }
                do {
                    intervalMs = try DurationParser.parseMilliseconds(args[i + 1])
                } catch {
                    fputs("Error: \(error.localizedDescription)\n", stderr)
                    return .invalidArgument
                }
                i += 2
            case "--count":
                guard i + 1 < args.count, let parsed = Int(args[i + 1]) else {
                    fputs("Invalid integer for --count\n", stderr)
                    return .invalidArgument
                }
                count = parsed
                i += 2
            case "--duration":
                guard i + 1 < args.count else { fputs("Missing value for --duration\n", stderr); return .invalidArgument }
                do {
                    durationMs = try DurationParser.parseMilliseconds(args[i + 1])
                } catch {
                    fputs("Error: \(error.localizedDescription)\n", stderr)
                    return .invalidArgument
                }
                i += 2
            case "--persist":
                persist = true
                i += 1
            case "--priority":
                guard i + 1 < args.count, let parsed = TaskPriority(rawValue: args[i + 1].lowercased()) else {
                    fputs("Invalid --priority\n", stderr)
                    return .invalidArgument
                }
                priority = parsed
                i += 2
            case "--policy":
                guard i + 1 < args.count, let parsed = SchedulePolicy(rawValue: args[i + 1].lowercased()) else {
                    fputs("Invalid --policy\n", stderr)
                    return .invalidArgument
                }
                policy = parsed
                i += 2
            case "--dedupe-key":
                guard i + 1 < args.count else { fputs("Missing value for --dedupe-key\n", stderr); return .invalidArgument }
                dedupeKey = args[i + 1]
                i += 2
            default:
                fputs("Unknown option for blink: \(args[i])\n", stderr)
                return .invalidArgument
            }
        }

        let req = IPCRequest(
            command: .blink,
            payload: IPCRequestPayload(
                priority: priority,
                policy: policy,
                dedupeKey: dedupeKey,
                durationMs: durationMs,
                persist: persist ? true : nil,
                colors: colors,
                intervalMs: intervalMs,
                count: count
            )
        )
        return sendIPC(req, json: json)
    }

    private static func handleIPCPattern(args: [String], json: Bool) -> CLIExitCode {
        guard let expression = args.first else {
            fputs("Usage: magsafe-led pattern \"green:500ms,amber:500ms,off:250ms\" [--repeat 3]\n", stderr)
            return .invalidArgument
        }

        let steps: [PatternStep]
        do {
            steps = try PatternParser.parse(expression)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return .invalidArgument
        }

        var repeatCount: Int?
        var priority: TaskPriority?
        var policy: SchedulePolicy?
        var dedupeKey: String?

        var i = 1
        while i < args.count {
            switch args[i] {
            case "--repeat":
                guard i + 1 < args.count, let parsed = Int(args[i + 1]) else {
                    fputs("Invalid integer for --repeat\n", stderr)
                    return .invalidArgument
                }
                repeatCount = parsed
                i += 2
            case "--priority":
                guard i + 1 < args.count, let parsed = TaskPriority(rawValue: args[i + 1].lowercased()) else {
                    fputs("Invalid --priority\n", stderr)
                    return .invalidArgument
                }
                priority = parsed
                i += 2
            case "--policy":
                guard i + 1 < args.count, let parsed = SchedulePolicy(rawValue: args[i + 1].lowercased()) else {
                    fputs("Invalid --policy\n", stderr)
                    return .invalidArgument
                }
                policy = parsed
                i += 2
            case "--dedupe-key":
                guard i + 1 < args.count else { fputs("Missing value for --dedupe-key\n", stderr); return .invalidArgument }
                dedupeKey = args[i + 1]
                i += 2
            default:
                fputs("Unknown option for pattern: \(args[i])\n", stderr)
                return .invalidArgument
            }
        }

        let req = IPCRequest(
            command: .pattern,
            payload: IPCRequestPayload(
                priority: priority,
                policy: policy,
                dedupeKey: dedupeKey,
                steps: steps,
                repeatCount: repeatCount
            )
        )
        return sendIPC(req, json: json)
    }

    private static func handleInstall(args: [String]) -> CLIExitCode {
        var uids: [UInt32] = []
        var helperBin: String?
        var cliBin: String?

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--allow-uid":
                guard i + 1 < args.count, let uid = UInt32(args[i + 1]) else {
                    fputs("Invalid value for --allow-uid\n", stderr)
                    return .invalidArgument
                }
                uids.append(uid)
                i += 2
            case "--helper-bin":
                guard i + 1 < args.count else { fputs("Missing value for --helper-bin\n", stderr); return .invalidArgument }
                helperBin = args[i + 1]
                i += 2
            case "--cli-bin":
                guard i + 1 < args.count else { fputs("Missing value for --cli-bin\n", stderr); return .invalidArgument }
                cliBin = args[i + 1]
                i += 2
            default:
                fputs("Unknown option for install: \(args[i])\n", stderr)
                return .invalidArgument
            }
        }
        return ServiceManager.install(explicitUIDs: uids, helperBinOverride: helperBin, cliBinOverride: cliBin)
    }

    private static func handleAPI(args: [String]) -> CLIExitCode {
        guard args.first == "init" else {
            fputs("Usage: magsafe-led api init [--force] [--token-file <path>]\n", stderr)
            return .invalidArgument
        }
        guard geteuid() != 0 else {
            fputs("Error: run `magsafe-led api init` as your regular user (not sudo).\n", stderr)
            return .permissionDenied
        }
        var force = false
        var tokenFile = TokenManager.defaultTokenFilePath
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--force":
                force = true
                i += 1
            case "--token-file":
                guard i + 1 < args.count else {
                    fputs("Missing value for --token-file\n", stderr)
                    return .invalidArgument
                }
                tokenFile = args[i + 1]
                i += 2
            default:
                fputs("Unknown option for api init: \(args[i])\n", stderr)
                return .invalidArgument
            }
        }
        do {
            let token = try TokenManager.initializeToken(at: tokenFile, force: force)
            print("Initialized API Bearer Token at \(tokenFile) (permissions: 0600).")
            print("Token: \(token)")
            print("Start HTTP API with: magsafe-led-api")
            return .ok
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return .generalError
        }
    }

    private static func sendIPC(_ request: IPCRequest, json: Bool) -> CLIExitCode {
        do {
            try request.validate()
        } catch {
            if json {
                printResponseJSON(.failure(requestId: request.requestId, code: .invalidArgument, message: error.localizedDescription))
            } else {
                fputs("Error: \(error.localizedDescription)\n", stderr)
            }
            return .invalidArgument
        }

        let client = IPCClient()
        let response: IPCResponse
        do {
            response = try client.send(request)
        } catch let error as IPCClientError {
            if json {
                printResponseJSON(.failure(requestId: request.requestId, code: error.errorCode, message: error.localizedDescription))
            } else {
                fputs("Error: \(error.localizedDescription)\n", stderr)
            }
            return CLIExitCode(rawValue: error.errorCode.cliExitCode) ?? .generalError
        } catch {
            if json {
                printResponseJSON(.failure(requestId: request.requestId, code: .internalError, message: error.localizedDescription))
            } else {
                fputs("Error: \(error.localizedDescription)\n", stderr)
            }
            return .generalError
        }

        if json {
            printResponseJSON(response)
            if response.ok {
                return .ok
            }
            return CLIExitCode(rawValue: response.error?.code.cliExitCode ?? 1) ?? .generalError
        }

        guard response.ok else {
            let err = response.error
            fputs("Error [\(err?.code.rawValue ?? "INTERNAL_ERROR")]: \(err?.message ?? "Unknown error")\n", stderr)
            return CLIExitCode(rawValue: err?.code.cliExitCode ?? 1) ?? .generalError
        }

        if let st = response.data?.status {
            print("Helper version    : \(st.helperVersion)")
            print("Current LED mode  : \(st.currentModeName)")
            print("Custom active     : \(st.isControllingLED ? "yes" : "no")")
            if let task = st.activeTask {
                print("Active task       : [\(task.taskId)] \(task.description) (priority=\(task.priority.rawValue))")
            }
            print("Queued tasks      : \(st.queueLength)")
            print("External AC power : \(st.powerConnected ? "connected" : "disconnected")")
            if let pct = st.batteryPercent {
                print("Battery           : \(pct)%")
            }
            if st.externalAbortCount > 0 {
                print("External aborts   : \(st.externalAbortCount)")
            }
        } else if let q = response.data?.queue {
            if let active = q.activeTask {
                print("Active: [\(active.taskId)] \(active.description) (priority=\(active.priority.rawValue))")
            } else {
                print("Active: none")
            }
            if q.queuedTasks.isEmpty {
                print("Queue : empty")
            } else {
                print("Queue (\(q.queuedTasks.count)):")
                for (idx, item) in q.queuedTasks.enumerated() {
                    let dedupe = item.dedupeKey.map { ", dedupe=\($0)" } ?? ""
                    print("  \(idx + 1). [\(item.taskId)] \(item.description) (priority=\(item.priority.rawValue)\(dedupe))")
                }
            }
        } else if let task = response.data?.task {
            let extra = task.coalesced ? " (coalesced)" : ""
            print("Task \(task.taskId): \(task.state) (queue_position=\(task.queuePosition))\(extra)")
        } else if let action = response.data?.action {
            if action.clearedQueueCount > 0 {
                print("\(action.message) (cleared \(action.clearedQueueCount) queued task(s))")
            } else {
                print(action.message)
            }
        }
        return .ok
    }

    private static func printResponseJSON(_ response: IPCResponse) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(response), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }

    private static func printProbeResult(_ result: HardwareProbeResult, json: Bool, viaHelper: Bool) {
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(result), let str = String(data: data, encoding: .utf8) {
                print(str)
            }
            return
        }
        print("MagSafe LED Hardware Probe\(viaHelper ? " (via helper)" : "")")
        print("--------------------------")
        print("Architecture      : \(result.architecture) (Apple Silicon: \(result.isAppleSilicon ? "yes" : "no"))")
        print("macOS Version     : \(result.macOSVersion)")
        print("AppleSMC service  : \(result.smcServiceAvailable ? "available" : "unavailable")")
        print("ACLC supported    : \(result.aclcSupported ? "yes" : "no")")
        if let info = result.aclcKeyInfo {
            print(String(format: "ACLC key info     : type='%@', size=%u byte(s), attrs=0x%02x",
                         info.dataType, info.dataSize, info.dataAttributes))
        }
        if let raw = result.currentRawACLC {
            print(String(format: "Current ACLC      : 0x%02x (%@)", raw, result.currentModeName ?? "unknown"))
        }
        print("External AC power : \(result.powerStatus.isConnectedToAC ? "connected" : "disconnected")")
        print("Helper service    : \(viaHelper ? "running" : "not running")")
    }

    // MARK: - Direct Mode (--direct)

    private static func runDirect(command: String, rest: [String], json: Bool) async -> CLIExitCode {
        switch command {
        case "probe":
            return DirectRunner.runProbe(json: json)
        case "read":
            return DirectRunner.runRead()
        case "reset":
            return DirectRunner.runReset()
        case "verify":
            return await DirectRunner.runVerify()
        case "green", "amber", "off":
            let mode: ACLCMode = (command == "green") ? .green : (command == "amber" ? .amber : .off)
            do {
                let durationMs = try parseDirectDuration(from: rest) ?? DirectLEDController.defaultDurationMs
                return await DirectRunner.runSolid(mode: mode, durationMs: durationMs)
            } catch {
                fputs("Error: \(error.localizedDescription)\n", stderr)
                return .invalidArgument
            }
        case "raw":
            guard let hex = rest.first, let mode = ACLCMode(hexString: hex) else {
                let allowed = ACLCMode.allCases.map(\.hexString).joined(separator: ", ")
                fputs("Error: raw value must be one of whitelisted ACLC values: \(allowed)\n", stderr)
                return .invalidArgument
            }
            if mode == .systemControl {
                return DirectRunner.runReset()
            }
            do {
                let durationMs = try parseDirectDuration(from: Array(rest.dropFirst())) ?? DirectLEDController.defaultDurationMs
                return await DirectRunner.runSolid(mode: mode, durationMs: durationMs)
            } catch {
                fputs("Error: \(error.localizedDescription)\n", stderr)
                return .invalidArgument
            }
        case "blink":
            return await handleDirectBlink(args: rest)
        default:
            fputs("Unsupported command in --direct mode: \(command)\n", stderr)
            return .invalidArgument
        }
    }

    private static func handleDirectBlink(args: [String]) async -> CLIExitCode {
        guard let target = args.first else {
            fputs("Usage: sudo magsafe-led --direct blink <green|amber|alternate> [--interval 500ms] [--count N | --duration 5s]\n", stderr)
            return .invalidArgument
        }
        let colors: [ACLCMode]
        switch target.lowercased() {
        case "green": colors = [.green]
        case "amber": colors = [.amber]
        case "alternate": colors = [.green, .amber]
        default:
            fputs("Invalid blink target '\(target)'. Expected green, amber, or alternate.\n", stderr)
            return .invalidArgument
        }

        var intervalMs = 500
        var count: Int?
        var durationMs: Int?
        var detectExternal = false

        var i = 1
        while i < args.count {
            switch args[i] {
            case "--interval":
                guard i + 1 < args.count else { fputs("Missing value for --interval\n", stderr); return .invalidArgument }
                do { intervalMs = try DurationParser.parseMilliseconds(args[i + 1]) }
                catch { fputs("Error: \(error.localizedDescription)\n", stderr); return .invalidArgument }
                i += 2
            case "--count":
                guard i + 1 < args.count, let parsed = Int(args[i + 1]) else {
                    fputs("Invalid integer for --count\n", stderr); return .invalidArgument
                }
                count = parsed
                i += 2
            case "--duration":
                guard i + 1 < args.count else { fputs("Missing value for --duration\n", stderr); return .invalidArgument }
                do { durationMs = try DurationParser.parseMilliseconds(args[i + 1]) }
                catch { fputs("Error: \(error.localizedDescription)\n", stderr); return .invalidArgument }
                i += 2
            case "--detect-external":
                detectExternal = true
                i += 1
            default:
                fputs("Unknown option for blink: \(args[i])\n", stderr)
                return .invalidArgument
            }
        }

        return await DirectRunner.runBlink(
            colors: colors,
            intervalMs: intervalMs,
            count: count,
            durationMs: durationMs,
            detectExternal: detectExternal
        )
    }

    private static func parseDirectDuration(from args: [String]) throws -> Int? {
        var index = 0
        var durationMs: Int?
        while index < args.count {
            if args[index] == "--duration" {
                guard index + 1 < args.count else {
                    throw ProtocolValidationError.invalidArgument("Missing value for --duration.")
                }
                durationMs = try DurationParser.parseMilliseconds(args[index + 1])
                index += 2
            } else {
                throw ProtocolValidationError.invalidArgument("Unknown option: \(args[index])")
            }
        }
        return durationMs
    }

    private static func printUsage() {
        print("""
        magsafe-led \(version) — Programmable MagSafe 3 LED Controller

        Inspection:
          magsafe-led probe [--json]
          magsafe-led status [--json]
          magsafe-led queue [--json]
          magsafe-led version

        LED Control (via helper IPC; defaults to 5s temporary override):
          magsafe-led green   [--duration 5s | --persist] [--priority low|normal|high|urgent] [--policy enqueue|replace|coalesce] [--dedupe-key <key>] [--json]
          magsafe-led amber   [--duration 5s | --persist] [...]
          magsafe-led off     [--duration 5s | --persist] [...]
          magsafe-led blink   <green|amber|alternate> [--interval 500ms] [--count N | --duration 5s | --persist] [...]
          magsafe-led pattern "green:500ms,amber:500ms,off:250ms" [--repeat 3] [...]
          magsafe-led stop    [--clear-queue] [--json]
          magsafe-led reset   [--json]

        Service & API Management:
          sudo magsafe-led install [--allow-uid <uid>] [--helper-bin <path>]
          sudo magsafe-led uninstall [--purge-config]
          magsafe-led service status [--json]
          magsafe-led api init [--force] [--token-file <path>]

        Direct Hardware Mode (no helper required; requires sudo for writes):
          sudo magsafe-led --direct <probe|read|green|amber|off|blink|reset|raw|verify> [...]
        """)
    }
}
