import Darwin
import Foundation
import LEDCore
import LEDProtocol

struct ServiceStatusReport: Codable {
    let plistInstalled: Bool
    let helperBinaryInstalled: Bool
    let launchdLoaded: Bool
    let socketReachable: Bool
    let helperStatus: HelperStatusData?

    enum CodingKeys: String, CodingKey {
        case plistInstalled = "plist_installed"
        case helperBinaryInstalled = "helper_binary_installed"
        case launchdLoaded = "launchd_loaded"
        case socketReachable = "socket_reachable"
        case helperStatus = "helper_status"
    }
}

enum ServiceManager {
    static func install(
        explicitUIDs: [UInt32],
        helperBinOverride: String?,
        cliBinOverride: String?
    ) -> CLIExitCode {
        guard geteuid() == 0 else {
            fputs("Error: `magsafe-led install` must be run with sudo.\n", stderr)
            return .permissionDenied
        }

        let currentExecPath = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
        let currentDir = (currentExecPath as NSString).deletingLastPathComponent
        let helperSource = helperBinOverride ?? (currentDir as NSString).appendingPathComponent("magsafe-led-helper")
        let cliSource = cliBinOverride ?? currentExecPath

        guard isRegularFile(helperSource) else {
            fputs("Error: helper binary not found at \(helperSource). Pass --helper-bin <path> or build release binaries first.\n", stderr)
            return .invalidArgument
        }
        guard isRegularFile(cliSource) else {
            fputs("Error: CLI binary not found at \(cliSource).\n", stderr)
            return .invalidArgument
        }

        var allowedUIDs = explicitUIDs
        if allowedUIDs.isEmpty {
            if let sudoUIDStr = ProcessInfo.processInfo.environment["SUDO_UID"],
               let sudoUID = UInt32(sudoUIDStr), sudoUID > 0 {
                allowedUIDs = [sudoUID]
            }
        }

        do {
            // 1. Install root helper into root-only /Library/PrivilegedHelperTools/
            try ensureRootDirectory("/Library/PrivilegedHelperTools", mode: 0o755)
            try installBinary(from: helperSource, to: ProtocolLimits.helperInstallPath)

            // 2. Install CLI into /usr/local/bin/magsafe-led (and optional api/mcp binaries if present alongside it)
            try ensureRootDirectory("/usr/local/bin", mode: 0o755)
            if cliSource != ProtocolLimits.cliInstallPath {
                try installBinary(from: cliSource, to: ProtocolLimits.cliInstallPath)
            }
            let sourceDir = (cliSource as NSString).deletingLastPathComponent
            for companion in ["magsafe-led-api", "magsafe-led-mcp"] {
                let compSource = (sourceDir as NSString).appendingPathComponent(companion)
                let compDest = "/usr/local/bin/\(companion)"
                if isRegularFile(compSource) && compSource != compDest {
                    try installBinary(from: compSource, to: compDest)
                }
            }

            // 3. Write authorized UID allowlist config (root:wheel 0644)
            try ensureRootDirectory(ProtocolLimits.configDirectory, mode: 0o755)
            let configPayload: [String: [UInt32]] = ["allowed_uids": Array(Set(allowedUIDs)).sorted()]
            let configData = try JSONSerialization.data(withJSONObject: configPayload, options: [.prettyPrinted, .sortedKeys])
            try writeRootFile(data: configData, to: ProtocolLimits.configFilePath, mode: 0o644)

            // 4. Write LaunchDaemon plist (root:wheel 0644)
            let plistContent = launchDaemonPlistXML()
            guard let plistData = plistContent.data(using: .utf8) else {
                throw SMCError.invalidArgument("Failed to encode LaunchDaemon plist.")
            }
            try writeRootFile(data: plistData, to: ProtocolLimits.launchDaemonPlistPath, mode: 0o644)

            // 5. Reload LaunchDaemon cleanly using modern launchctl bootstrap/bootout
            _ = runProcess("/bin/launchctl", arguments: ["bootout", "system/\(ProtocolLimits.launchDaemonLabel)"])
            let bootstrapCode = runProcess("/bin/launchctl", arguments: ["bootstrap", "system", ProtocolLimits.launchDaemonPlistPath])
            guard bootstrapCode == 0 else {
                fputs("Error: launchctl bootstrap failed with exit code \(bootstrapCode).\n", stderr)
                return .generalError
            }

            // 6. Wait briefly for helper socket
            let client = IPCClient()
            var ready = false
            for _ in 0..<20 {
                if client.isReachable() {
                    ready = true
                    break
                }
                usleep(100_000)
            }

            print("Installed magsafe-led service successfully.")
            print("  Helper binary : \(ProtocolLimits.helperInstallPath)")
            print("  CLI binary    : \(ProtocolLimits.cliInstallPath)")
            print("  LaunchDaemon  : \(ProtocolLimits.launchDaemonPlistPath)")
            print("  Allowed UIDs  : \(allowedUIDs.isEmpty ? "root only (pass --allow-uid <uid> to authorize a user)" : allowedUIDs.map(String.init).joined(separator: ", "))")
            print("  Service state : \(ready ? "running" : "bootstrapped (waiting for socket)")")
            return .ok
        } catch {
            fputs("Install failed: \(error.localizedDescription)\n", stderr)
            return .generalError
        }
    }

    static func uninstall(purgeConfig: Bool) -> CLIExitCode {
        guard geteuid() == 0 else {
            fputs("Error: `magsafe-led uninstall` must be run with sudo.\n", stderr)
            return .permissionDenied
        }

        // 1. Restore system LED control first
        let client = IPCClient()
        if client.isReachable() {
            _ = try? client.send(IPCRequest(command: .reset))
        } else if let smc = try? AppleSMCClient() {
            try? smc.writeACLC(.systemControl)
            smc.close()
        }

        // 2. Unload LaunchDaemon
        _ = runProcess("/bin/launchctl", arguments: ["bootout", "system/\(ProtocolLimits.launchDaemonLabel)"])

        // 3. Remove installed artifacts
        let fm = FileManager.default
        let pathsToRemove = [
            ProtocolLimits.launchDaemonPlistPath,
            ProtocolLimits.helperInstallPath,
            ProtocolLimits.runtimeDirectory
        ]
        for path in pathsToRemove {
            if fm.fileExists(atPath: path) {
                try? fm.removeItem(atPath: path)
            }
        }
        if purgeConfig && fm.fileExists(atPath: ProtocolLimits.configDirectory) {
            try? fm.removeItem(atPath: ProtocolLimits.configDirectory)
        }

        print("Uninstalled magsafe-led helper service and restored system LED control.")
        if !purgeConfig && fm.fileExists(atPath: ProtocolLimits.configFilePath) {
            print("Config preserved at \(ProtocolLimits.configFilePath) (use --purge-config to remove).")
        }
        return .ok
    }

    static func serviceStatus(json: Bool) -> CLIExitCode {
        let fm = FileManager.default
        let plistInstalled = fm.fileExists(atPath: ProtocolLimits.launchDaemonPlistPath)
        let helperInstalled = fm.fileExists(atPath: ProtocolLimits.helperInstallPath)
        let launchdLoaded = (runProcess("/bin/launchctl", arguments: ["print", "system/\(ProtocolLimits.launchDaemonLabel)"], quiet: true) == 0)

        let client = IPCClient()
        let reachable = client.isReachable()
        var helperStatus: HelperStatusData?
        if reachable, let resp = try? client.send(IPCRequest(command: .status)), resp.ok {
            helperStatus = resp.data?.status
        }

        let report = ServiceStatusReport(
            plistInstalled: plistInstalled,
            helperBinaryInstalled: helperInstalled,
            launchdLoaded: launchdLoaded,
            socketReachable: reachable,
            helperStatus: helperStatus
        )

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let str = String(data: data, encoding: .utf8) {
                print(str)
            }
        } else {
            print("MagSafe LED Service Status")
            print("--------------------------")
            print("LaunchDaemon plist : \(plistInstalled ? "installed" : "missing") (\(ProtocolLimits.launchDaemonPlistPath))")
            print("Helper binary      : \(helperInstalled ? "installed" : "missing") (\(ProtocolLimits.helperInstallPath))")
            print("launchd job        : \(launchdLoaded ? "loaded" : "not loaded")")
            print("IPC socket         : \(reachable ? "reachable" : "unavailable") (\(ProtocolLimits.socketPath))")
            if let st = helperStatus {
                print("Helper version     : \(st.helperVersion)")
                print("Current LED mode   : \(st.currentModeName)")
                print("Active task        : \(st.activeTask?.description ?? "none")")
                print("Queued tasks       : \(st.queueLength)")
            }
        }

        return reachable ? .ok : .permissionDenied
    }

    // MARK: - Helpers

    private static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func ensureRootDirectory(_ path: String, mode: mode_t) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        guard chown(path, 0, 0) == 0 else {
            throw SMCError.permissionDenied
        }
        guard chmod(path, mode) == 0 else {
            throw SMCError.permissionDenied
        }
    }

    private static func installBinary(from source: String, to destination: String) throws {
        let fm = FileManager.default
        let tempDest = destination + ".tmp.\(getpid())"
        if fm.fileExists(atPath: tempDest) {
            try fm.removeItem(atPath: tempDest)
        }
        try fm.copyItem(atPath: source, toPath: tempDest)
        guard chown(tempDest, 0, 0) == 0, chmod(tempDest, 0o755) == 0 else {
            try? fm.removeItem(atPath: tempDest)
            throw SMCError.permissionDenied
        }
        guard rename(tempDest, destination) == 0 else {
            try? fm.removeItem(atPath: tempDest)
            throw SMCError.lockConflict("Failed to atomically install \(destination): \(String(cString: strerror(errno)))")
        }
    }

    private static func writeRootFile(data: Data, to path: String, mode: mode_t) throws {
        let tempPath = path + ".tmp.\(getpid())"
        try data.write(to: URL(fileURLWithPath: tempPath), options: .atomic)
        guard chown(tempPath, 0, 0) == 0, chmod(tempPath, mode) == 0 else {
            try? FileManager.default.removeItem(atPath: tempPath)
            throw SMCError.permissionDenied
        }
        guard rename(tempPath, path) == 0 else {
            try? FileManager.default.removeItem(atPath: tempPath)
            throw SMCError.lockConflict("Failed to install \(path): \(String(cString: strerror(errno)))")
        }
    }

    private static func runProcess(_ launchPath: String, arguments: [String], quiet: Bool = false) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = arguments
        if quiet {
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
        }
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }

    static func launchDaemonPlistXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(ProtocolLimits.launchDaemonLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(ProtocolLimits.helperInstallPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <dict>
                <key>Crashed</key>
                <true/>
            </dict>
            <key>ProcessType</key>
            <string>Background</string>
            <key>StandardErrorPath</key>
            <string>/var/log/magsafe-led-helper.log</string>
            <key>StandardOutPath</key>
            <string>/var/log/magsafe-led-helper.log</string>
        </dict>
        </plist>
        """
    }
}
