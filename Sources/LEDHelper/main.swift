import Darwin
import Foundation
import LEDCore
import LEDHelperCore
import LEDProtocol

@main
struct MagSafeLEDHelperMain {
    static func main() async {
        guard geteuid() == 0 else {
            fputs("magsafe-led-helper must run as root.\n", stderr)
            exit(3)
        }

        // 1. Acquire exclusive SMC lock so `--direct` cannot run concurrently.
        let lock: DirectSessionLock
        do {
            lock = try DirectSessionLock(
                runtimeDirectory: ProtocolLimits.runtimeDirectory,
                checkHelperSocket: false,
                enforceRootOwner: true
            )
        } catch {
            fputs("Helper lock error: \(error.localizedDescription)\n", stderr)
            exit(5)
        }

        // 2. Load authorized UID allowlist (defaulting to root-only if config absent).
        let config: HelperConfig
        if FileManager.default.fileExists(atPath: ProtocolLimits.configFilePath) {
            do {
                config = try HelperAuthorizer.loadConfig(
                    from: ProtocolLimits.configFilePath,
                    enforceRootOwnership: true
                )
            } catch {
                fputs("Helper config error: \(error.localizedDescription)\n", stderr)
                lock.release()
                exit(3)
            }
        } else {
            config = HelperConfig(allowedUIDs: [])
        }
        let authorizer = HelperAuthorizer(allowedUIDs: config.allowedUIDs)

        // 3. Open AppleSMC and perform startup recovery (ACLC = 0x00).
        let smcClient: AppleSMCClient
        do {
            smcClient = try AppleSMCClient()
            try smcClient.writeACLC(.systemControl)
        } catch {
            fputs("Helper SMC initialization failed: \(error.localizedDescription)\n", stderr)
            lock.release()
            exit(4)
        }

        let scheduler = TaskScheduler(transport: smcClient)
        let powerObserver = SystemPowerEventObserver { event in
            Task {
                await scheduler.handlePowerEvent(event)
            }
        }
        powerObserver.start()

        let server = IPCServer(
            socketPath: ProtocolLimits.socketPath,
            enforceRootOwnership: true,
            authorizer: authorizer,
            scheduler: scheduler
        )
        do {
            try server.start()
        } catch {
            fputs("Helper IPC server failed to start: \(error.localizedDescription)\n", stderr)
            powerObserver.stop()
            await scheduler.shutdown()
            lock.release()
            exit(1)
        }

        fputs("magsafe-led-helper \(TaskScheduler.helperVersion) listening on \(ProtocolLimits.socketPath)\n", stderr)

        // 4. Wait for SIGTERM / SIGINT and cleanly restore ACLC = 0x00 on exit.
        await waitForTerminationSignal()

        fputs("magsafe-led-helper shutting down...\n", stderr)
        server.stop()
        powerObserver.stop()
        await scheduler.shutdown()
        smcClient.close()
        lock.release()
        exit(0)
    }

    private final class SignalLatch: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private var sources: [DispatchSourceSignal] = []

        func wait() async {
            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let queue = DispatchQueue(label: "com.appinn.magsafe-led.helper.signals")
                lock.lock()
                for sig in [SIGINT, SIGTERM] {
                    let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
                    source.setEventHandler { [weak self] in
                        self?.trigger(continuation: continuation)
                    }
                    source.resume()
                    sources.append(source)
                }
                lock.unlock()
            }
        }

        private func trigger(continuation: CheckedContinuation<Void, Never>) {
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            resumed = true
            let activeSources = sources
            sources.removeAll()
            lock.unlock()

            for s in activeSources {
                s.cancel()
            }
            continuation.resume()
        }
    }

    private static func waitForTerminationSignal() async {
        let latch = SignalLatch()
        await latch.wait()
    }
}
