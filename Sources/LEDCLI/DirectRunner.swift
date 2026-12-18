import Darwin
import Foundation
import LEDCore

enum CLIExitCode: Int32 {
    case ok = 0
    case generalError = 1
    case invalidArgument = 2
    case permissionDenied = 3
    case hardwareUnsupported = 4
    case conflict = 5
}

final class SignalGuard: @unchecked Sendable {
    private var sources: [DispatchSourceSignal] = []

    func install(onSignal: @escaping @Sendable () -> Void) {
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)

        let queue = DispatchQueue(label: "com.appinn.magsafe-led.signals")
        for sig in [SIGINT, SIGTERM] {
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler {
                onSignal()
            }
            source.resume()
            sources.append(source)
        }
    }

    func disarm() {
        for source in sources {
            source.cancel()
        }
        sources.removeAll()
        signal(SIGINT, SIG_DFL)
        signal(SIGTERM, SIG_DFL)
    }
}

enum DirectRunner {
    static func runProbe(json: Bool) -> CLIExitCode {
        let result = DirectLEDController.probeSystem()
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(result),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } else {
            print("MagSafe LED Hardware Probe")
            print("--------------------------")
            print("Architecture      : \(result.architecture) (Apple Silicon: \(result.isAppleSilicon ? "yes" : "no"))")
            print("macOS Version     : \(result.macOSVersion)")
            print("Running as root   : \(result.isRoot ? "yes" : "no")")
            print("AppleSMC service  : \(result.smcServiceAvailable ? "available" : "unavailable")")
            print("ACLC supported    : \(result.aclcSupported ? "yes" : "no")")
            if let info = result.aclcKeyInfo {
                print(String(format: "ACLC key info     : type='%@', size=%u byte(s), attrs=0x%02x",
                             info.dataType, info.dataSize, info.dataAttributes))
            }
            print("ACLC readable     : \(result.aclcReadable ? "yes" : "no")")
            if let raw = result.currentRawACLC {
                print(String(format: "Current ACLC      : 0x%02x (%@)", raw, result.currentModeName ?? "unknown"))
            }
            if let err = result.readError {
                print("SMC note/error    : \(err)")
            }
            print("External AC power : \(result.powerStatus.isConnectedToAC ? "connected" : "disconnected") (\(result.powerStatus.powerSourceState))")
            if let pct = result.powerStatus.batteryPercent {
                let chargingStr = result.powerStatus.isCharging.map { $0 ? "charging" : "not charging" } ?? "unknown"
                print("Battery           : \(pct)% (\(chargingStr))")
            }
            if let name = result.powerStatus.adapterName ?? result.powerStatus.adapterDescription {
                let watts = result.powerStatus.adapterWatts.map { "\($0)W" } ?? "unknown W"
                let fam = result.powerStatus.adapterFamilyCode.map { String(format: "0x%x", $0) } ?? "n/a"
                print("Power adapter     : \(name) (\(watts), family=\(fam))")
            }
            if !result.powerStatus.adapterDetailsRaw.isEmpty {
                print("Adapter details   :")
                for key in result.powerStatus.adapterDetailsRaw.keys.sorted() {
                    print("  - \(key): \(result.powerStatus.adapterDetailsRaw[key] ?? "")")
                }
            }
        }

        if !result.isAppleSilicon || !result.aclcSupported {
            return .hardwareUnsupported
        }
        return .ok
    }

    static func runRead() -> CLIExitCode {
        do {
            let client = try AppleSMCClient()
            let info = try client.getACLCKeyInfo()
            let raw = try client.readACLC()
            let name = ACLCMode(rawValue: raw)?.name ?? "unknown"
            print(String(format: "ACLC = 0x%02x (%@) [type='%@', size=%u, attrs=0x%02x]",
                         raw, name, info.dataType, info.dataSize, info.dataAttributes))
            return .ok
        } catch let error as SMCError {
            return reportSMCError(error)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return .generalError
        }
    }

    static func runReset() -> CLIExitCode {
        do {
            let lock = try DirectSessionLock()
            defer { lock.release() }
            let client = try AppleSMCClient()
            let controller = DirectLEDController(transport: client)
            try controller.reset()
            let after = try? client.readACLC()
            if let after {
                print(String(format: "Restored system control (wrote 0x00, readback=0x%02x).", after))
            } else {
                print("Restored system control (wrote 0x00).")
            }
            return .ok
        } catch let error as SMCError {
            return reportSMCError(error)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return .generalError
        }
    }

    static func runSolid(mode: ACLCMode, durationMs: Int) async -> CLIExitCode {
        do {
            let lock = try DirectSessionLock()
            defer { lock.release() }
            let client = try AppleSMCClient()
            let controller = DirectLEDController(transport: client)

            let guardObj = SignalGuard()
            let work = Task {
                try await controller.setTemporary(mode: mode, durationMs: durationMs)
            }
            guardObj.install {
                work.cancel()
            }
            defer { guardObj.disarm() }

            print("Setting LED to \(mode.name) (\(mode.hexString)) for \(durationMs)ms...")
            do {
                try await work.value
            } catch is CancellationError {
                try? controller.reset()
                print("\nInterrupted. Restored system control (0x00).")
                return .ok
            }
            print("Done. Restored system control (0x00).")
            return .ok
        } catch let error as SMCError {
            return reportSMCError(error)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return .generalError
        }
    }

    static func runBlink(
        colors: [ACLCMode],
        intervalMs: Int,
        count: Int?,
        durationMs: Int?,
        detectExternal: Bool
    ) async -> CLIExitCode {
        do {
            let lock = try DirectSessionLock()
            defer { lock.release() }
            let client = try AppleSMCClient()
            let controller = DirectLEDController(transport: client)

            let guardObj = SignalGuard()
            let work = Task {
                try await controller.blink(
                    colors: colors,
                    intervalMs: intervalMs,
                    count: count,
                    durationMs: durationMs,
                    detectExternalChange: detectExternal
                )
            }
            guardObj.install {
                work.cancel()
            }
            defer { guardObj.disarm() }

            let colorDesc = colors.map(\.name).joined(separator: ",")
            print("Blinking [\(colorDesc)] interval=\(intervalMs)ms...")
            let summary = try await work.value
            if summary.abortedByExternalChange {
                let hex = summary.externalObservedRawValue.map { String(format: "0x%02x", $0) } ?? "unknown"
                print("Stopped early: external ACLC change detected (observed \(hex)) after \(summary.stepsExecuted) steps (\(summary.elapsedMs)ms).")
            } else {
                print("Done: \(summary.stepsExecuted) steps in \(summary.elapsedMs)ms. Restored system control (0x00).")
            }
            return .ok
        } catch let error as SMCError {
            return reportSMCError(error)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return .generalError
        }
    }

    /// Runs a structured, bounded Phase 1 hardware verification sequence (H1, H3, H4, H5, H6).
    static func runVerify() async -> CLIExitCode {
        do {
            let lock = try DirectSessionLock()
            defer { lock.release() }
            let client = try AppleSMCClient()
            let controller = DirectLEDController(transport: client)

            let guardObj = SignalGuard()
            let work = Task {
                try await performVerification(client: client, controller: controller)
            }
            guardObj.install {
                work.cancel()
            }
            defer {
                guardObj.disarm()
                try? controller.reset()
            }

            try await work.value
            return .ok
        } catch is CancellationError {
            print("\nVerification cancelled. Restored system control (0x00).")
            return .ok
        } catch let error as SMCError {
            return reportSMCError(error)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return .generalError
        }
    }

    private static func performVerification(client: AppleSMCClient, controller: DirectLEDController) async throws {
        print("=== Phase 1 Hardware Verification (H1 / H3 / H4 / H5 / H6) ===")

        let info = try client.getACLCKeyInfo()
        let initial = try client.readACLC()
        print(String(format: "[H1] ACLC keyInfo: type='%@', size=%u, attrs=0x%02x",
                     info.dataType, info.dataSize, info.dataAttributes))
        print(String(format: "[H3] Initial ACLC before override: 0x%02x (%@)",
                     initial, ACLCMode(rawValue: initial)?.name ?? "unknown"))

        print("\n[H3/H4] Testing whitelisted ACLC values (2.0s each — watch MagSafe LED):")
        let modesToTest: [ACLCMode] = [
            .green, .amber, .off, .amberBlinkSlow, .amberBlinkFast, .amberBlinkOnceOff, .systemControl
        ]
        for mode in modesToTest {
            try Task.checkCancellation()
            try client.writeACLC(mode)
            try await Task.sleep(for: .milliseconds(150))
            let readback = try client.readACLC()
            let matched = (readback == mode.rawValue)
            let paddedName = mode.name.padding(toLength: 19, withPad: " ", startingAt: 0)
            print(String(format: "  - wrote %@ (%@) -> readback=0x%02x (exact_match=%@)",
                         paddedName, mode.hexString, readback, matched ? "yes" : "no"))
            try await Task.sleep(for: .milliseconds(1850))
        }

        print("\n[H5] Testing green/amber alternating blink @ 500ms for 4s...")
        let blink500 = try await controller.blink(
            colors: [.green, .amber],
            intervalMs: 500,
            durationMs: 4000,
            detectExternalChange: false
        )
        print("  - 500ms blink: \(blink500.stepsExecuted) steps in \(blink500.elapsedMs)ms")

        print("\n[H5] Testing green/amber alternating blink @ 250ms for 3s...")
        let blink250 = try await controller.blink(
            colors: [.green, .amber],
            intervalMs: 250,
            durationMs: 3000,
            detectExternalChange: false
        )
        print("  - 250ms blink: \(blink250.stepsExecuted) steps in \(blink250.elapsedMs)ms")

        try controller.reset()
        try await Task.sleep(for: .milliseconds(200))
        let finalRead = try client.readACLC()
        print(String(format: "\n[H6] Final restore (0x00) -> readback=0x%02x (%@)",
                     finalRead, ACLCMode(rawValue: finalRead)?.name ?? "unknown"))
        print("=== Verification Complete ===")
    }

    static func reportSMCError(_ error: SMCError) -> CLIExitCode {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        switch error {
        case .permissionDenied:
            return .permissionDenied
        case .serviceNotFound, .keyNotFound, .unexpectedKeySize:
            return .hardwareUnsupported
        case .lockConflict:
            return .conflict
        case .invalidArgument:
            return .invalidArgument
        case .openFailed, .callFailed, .smcResultError:
            return .generalError
        }
    }
}
