import Darwin
import Foundation

public struct BlinkSummary: Sendable, Codable, Equatable {
    public let stepsExecuted: Int
    public let abortedByExternalChange: Bool
    public let externalObservedRawValue: UInt8?
    public let elapsedMs: Int

    public init(
        stepsExecuted: Int,
        abortedByExternalChange: Bool,
        externalObservedRawValue: UInt8?,
        elapsedMs: Int
    ) {
        self.stepsExecuted = stepsExecuted
        self.abortedByExternalChange = abortedByExternalChange
        self.externalObservedRawValue = externalObservedRawValue
        self.elapsedMs = elapsedMs
    }
}

/// Exclusive file lock guarding SMC access against concurrent `--direct` runs or an active Helper.
public final class DirectSessionLock: @unchecked Sendable {
    public static let runtimeDirectory = "/var/run/magsafe-led"
    public static let lockFilePath = "/var/run/magsafe-led/smc.lock"
    public static let helperSocketPath = "/var/run/magsafe-led/magsafe-led.sock"

    private var fd: Int32 = -1

    public init(
        runtimeDirectory: String = DirectSessionLock.runtimeDirectory,
        checkHelperSocket: Bool = true,
        enforceRootOwner: Bool = true
    ) throws {
        let socketPath = (runtimeDirectory as NSString).appendingPathComponent("magsafe-led.sock")
        let lockPath = (runtimeDirectory as NSString).appendingPathComponent("smc.lock")

        if checkHelperSocket {
            try Self.ensureNotHelperRunning(socketPath: socketPath)
        }
        try Self.ensureSafeRuntimeDirectory(runtimeDirectory, enforceRootOwner: enforceRootOwner)

        let opened = open(lockPath, O_CREAT | O_NOFOLLOW | O_RDWR, 0o600)
        guard opened >= 0 else {
            let err = errno
            if err == EACCES || err == EPERM {
                throw SMCError.permissionDenied
            }
            throw SMCError.lockConflict("Failed to open SMC lock file (\(String(cString: strerror(err)))).")
        }

        if flock(opened, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            close(opened)
            if err == EWOULDBLOCK {
                throw SMCError.lockConflict("Another magsafe-led process or Helper is currently controlling the SMC.")
            }
            throw SMCError.lockConflict("Failed to lock SMC (\(String(cString: strerror(err)))).")
        }

        self.fd = opened
    }

    deinit {
        release()
    }

    public func release() {
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
    }

    private static func ensureNotHelperRunning(socketPath: String) throws {
        var st = stat()
        guard lstat(socketPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else {
            return
        }

        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { return }
        defer { close(sock) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else { return }
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            for i in 0..<pathBytes.count {
                buffer[i] = UInt8(bitPattern: pathBytes[i])
            }
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connectResult == 0 {
            throw SMCError.lockConflict("magsafe-led-helper is currently running. Stop the service or use normal IPC mode instead of --direct.")
        }
    }

    private static func ensureSafeRuntimeDirectory(_ runtimeDirectory: String, enforceRootOwner: Bool) throws {
        var st = stat()
        if lstat(runtimeDirectory, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw SMCError.lockConflict("Runtime path \(runtimeDirectory) is not a regular directory.")
            }
            if enforceRootOwner {
                guard st.st_uid == 0 else {
                    throw SMCError.lockConflict("Runtime directory \(runtimeDirectory) must be owned by root.")
                }
            }
            return
        }

        if mkdir(runtimeDirectory, 0o755) != 0 && errno != EEXIST {
            let err = errno
            if err == EACCES || err == EPERM {
                throw SMCError.permissionDenied
            }
            throw SMCError.lockConflict("Failed to create \(runtimeDirectory): \(String(cString: strerror(err))).")
        }
    }
}

/// High-level controller for Phase 1 `--direct` PoC operations and unit-testable scheduling primitives.
public final class DirectLEDController: Sendable {
    public static let minIntervalMs = 250
    public static let maxIntervalMs = 10_000
    public static let defaultDurationMs = 5_000
    public static let maxDurationMs = 60_000

    private let transport: any SMCLEDTransport

    public init(transport: any SMCLEDTransport) {
        self.transport = transport
    }

    public static func probeSystem(
        transportFactory: () throws -> any SMCLEDTransport = { try AppleSMCClient() },
        powerStatusProvider: () -> PowerStatus = { PowerMonitor.currentPowerStatus() }
    ) -> HardwareProbeResult {
        let arch = Self.currentArchitecture()
        let isAppleSilicon = (arch == "arm64")
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let isRoot = (geteuid() == 0)
        let powerStatus = powerStatusProvider()

        let transport: any SMCLEDTransport
        do {
            transport = try transportFactory()
        } catch {
            return HardwareProbeResult(
                architecture: arch,
                isAppleSilicon: isAppleSilicon,
                macOSVersion: osVersion,
                isRoot: isRoot,
                smcServiceAvailable: false,
                aclcSupported: false,
                aclcKeyInfo: nil,
                aclcReadable: false,
                currentRawACLC: nil,
                currentModeName: nil,
                readError: error.localizedDescription,
                powerStatus: powerStatus
            )
        }

        let keyInfo: ACLCKeyInfo?
        var aclcSupported = false
        var readError: String?

        do {
            keyInfo = try transport.getACLCKeyInfo()
            aclcSupported = true
        } catch {
            keyInfo = nil
            readError = error.localizedDescription
        }

        var aclcReadable = false
        var rawValue: UInt8?
        var modeName: String?

        if aclcSupported {
            do {
                let raw = try transport.readACLC()
                aclcReadable = true
                rawValue = raw
                modeName = ACLCMode(rawValue: raw)?.name ?? String(format: "unknown(0x%02x)", raw)
            } catch {
                readError = error.localizedDescription
            }
        }

        return HardwareProbeResult(
            architecture: arch,
            isAppleSilicon: isAppleSilicon,
            macOSVersion: osVersion,
            isRoot: isRoot,
            smcServiceAvailable: true,
            aclcSupported: aclcSupported,
            aclcKeyInfo: keyInfo,
            aclcReadable: aclcReadable,
            currentRawACLC: rawValue,
            currentModeName: modeName,
            readError: readError,
            powerStatus: powerStatus
        )
    }

    public func readACLC() throws -> UInt8 {
        try transport.readACLC()
    }

    public func writeMode(_ mode: ACLCMode) throws {
        try transport.writeACLC(mode)
    }

    public func reset() throws {
        try transport.writeACLC(.systemControl)
    }

    public func setTemporary(mode: ACLCMode, durationMs: Int) async throws {
        guard durationMs >= Self.minIntervalMs && durationMs <= Self.maxDurationMs else {
            throw SMCError.invalidArgument("durationMs must be between \(Self.minIntervalMs) and \(Self.maxDurationMs).")
        }

        try transport.writeACLC(mode)
        defer {
            try? transport.writeACLC(.systemControl)
        }

        try await Task.sleep(for: .milliseconds(durationMs))
    }

    public func blink(
        colors: [ACLCMode],
        intervalMs: Int = 500,
        count: Int? = nil,
        durationMs: Int? = nil,
        detectExternalChange: Bool = false
    ) async throws -> BlinkSummary {
        guard !colors.isEmpty else {
            throw SMCError.invalidArgument("colors must not be empty.")
        }
        guard colors.allSatisfy({ $0.isSafeSoftwareColor }) else {
            throw SMCError.invalidArgument("blink colors must only contain green, amber, or off.")
        }
        guard intervalMs >= Self.minIntervalMs && intervalMs <= Self.maxIntervalMs else {
            throw SMCError.invalidArgument("intervalMs must be between \(Self.minIntervalMs) and \(Self.maxIntervalMs).")
        }
        if count != nil && durationMs != nil {
            throw SMCError.invalidArgument("count and durationMs are mutually exclusive.")
        }

        let sequence: [ACLCMode] = colors.count == 1 ? [colors[0], .off] : colors
        let targetDurationMs: Int?
        let targetSteps: Int?

        if let count {
            guard count >= 1 && count <= 60 else {
                throw SMCError.invalidArgument("count must be between 1 and 60.")
            }
            let totalSteps = count * sequence.count
            let estimatedDuration = totalSteps * intervalMs
            guard estimatedDuration <= Self.maxDurationMs else {
                throw SMCError.invalidArgument("Total blink duration (\(estimatedDuration)ms) exceeds maximum \(Self.maxDurationMs)ms.")
            }
            targetSteps = totalSteps
            targetDurationMs = nil
        } else {
            let effectiveDuration = durationMs ?? Self.defaultDurationMs
            guard effectiveDuration >= Self.minIntervalMs && effectiveDuration <= Self.maxDurationMs else {
                throw SMCError.invalidArgument("durationMs must be between \(Self.minIntervalMs) and \(Self.maxDurationMs).")
            }
            targetDurationMs = effectiveDuration
            targetSteps = nil
        }

        let clock = ContinuousClock()
        let start = clock.now
        var stepsExecuted = 0
        var lastWritten: ACLCMode?
        var abortedExternally = false
        var externalObserved: UInt8?

        defer {
            try? transport.writeACLC(.systemControl)
        }

        while !Task.isCancelled {
            if let targetSteps, stepsExecuted >= targetSteps {
                break
            }
            if let targetDurationMs {
                let elapsed = start.duration(to: clock.now)
                if elapsed >= .milliseconds(targetDurationMs) {
                    break
                }
            }

            if detectExternalChange, let expected = lastWritten {
                let current = try transport.readACLC()
                if current != expected.rawValue {
                    abortedExternally = true
                    externalObserved = current
                    break
                }
            }

            let nextMode = sequence[stepsExecuted % sequence.count]
            try transport.writeACLC(nextMode)
            lastWritten = nextMode
            stepsExecuted += 1

            let sleepMs: Int
            if let targetDurationMs {
                let elapsedMs = Self.durationToMilliseconds(start.duration(to: clock.now))
                let remainingMs = targetDurationMs - elapsedMs
                if remainingMs <= 0 {
                    break
                }
                sleepMs = min(intervalMs, remainingMs)
            } else {
                sleepMs = intervalMs
            }

            do {
                try await Task.sleep(for: .milliseconds(sleepMs))
            } catch is CancellationError {
                break
            }
        }

        let totalElapsed = Self.durationToMilliseconds(start.duration(to: clock.now))
        return BlinkSummary(
            stepsExecuted: stepsExecuted,
            abortedByExternalChange: abortedExternally,
            externalObservedRawValue: externalObserved,
            elapsedMs: totalElapsed
        )
    }

    private static func durationToMilliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }

    private static func currentArchitecture() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
    }
}
