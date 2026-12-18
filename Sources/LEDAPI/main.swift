import Darwin
import Foundation
import LEDAPICore
import LEDProtocol

@main
struct MagSafeLEDAPIMain {
    static let version = "0.3.0"

    static func main() async {
        // Security requirement: HTTP gateway must NEVER run as root.
        guard geteuid() != 0 else {
            fputs("Error: magsafe-led-api must NOT run as root. Run it as your regular user.\n", stderr)
            exit(3)
        }

        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--token") {
            fputs("Error: passing plaintext tokens via --token is disabled for security (visible in ps). Use MAGSAFE_API_TOKEN env var or `magsafe-led-api init`.\n", stderr)
            exit(2)
        }

        let first = args.first ?? "serve"
        switch first {
        case "-h", "--help", "help":
            printUsage()
            exit(0)

        case "-v", "--version", "version":
            print("magsafe-led-api \(version)")
            exit(0)

        case "init":
            runInit(args: Array(args.dropFirst()))

        case "serve":
            await runServe(args: Array(args.dropFirst()))

        default:
            if first.hasPrefix("-") {
                await runServe(args: args)
            } else {
                fputs("Unknown command: \(first)\n\n", stderr)
                printUsage()
                exit(2)
            }
        }
    }

    private static func runInit(args: [String]) -> Never {
        var force = false
        var tokenFile = TokenManager.defaultTokenFilePath

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--force":
                force = true
                i += 1
            case "--token-file":
                guard i + 1 < args.count else {
                    fputs("Missing value for --token-file\n", stderr)
                    exit(2)
                }
                tokenFile = args[i + 1]
                i += 2
            default:
                fputs("Unknown option for init: \(args[i])\n", stderr)
                exit(2)
            }
        }

        do {
            let token = try TokenManager.initializeToken(at: tokenFile, force: force)
            print("Initialized API Bearer Token at \(tokenFile) (permissions: 0600).")
            print("Token: \(token)")
            print("Tip: export MAGSAFE_API_TOKEN=\"$(cat \"\(tokenFile)\")\"")
            exit(0)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runServe(args: [String]) async {
        var port: UInt16 = LocalHTTPServer.defaultPort
        var tokenFile = TokenManager.defaultTokenFilePath

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--port":
                guard i + 1 < args.count, let parsed = UInt16(args[i + 1]), parsed > 0 else {
                    fputs("Invalid --port value (must be 1...65535).\n", stderr)
                    exit(2)
                }
                port = parsed
                i += 2
            case "--token-file":
                guard i + 1 < args.count else {
                    fputs("Missing value for --token-file\n", stderr)
                    exit(2)
                }
                tokenFile = args[i + 1]
                i += 2
            default:
                fputs("Unknown option: \(args[i])\n", stderr)
                exit(2)
            }
        }

        let token: String
        do {
            token = try TokenManager.loadToken(from: tokenFile)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(3)
        }

        let server = LocalHTTPServer(port: port, expectedToken: token)
        do {
            try await server.start()
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }

        fputs("magsafe-led-api \(version) listening on http://127.0.0.1:\(server.boundPort) (Bearer auth enabled)\n", stderr)
        await waitForShutdownSignal()
        fputs("\nmagsafe-led-api shutting down...\n", stderr)
        server.stop()
        exit(0)
    }

    private final class SignalLatch: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private var sources: [DispatchSourceSignal] = []

        func wait() async {
            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)

            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let queue = DispatchQueue(label: "com.appinn.magsafe-led.api.signals")
                lock.lock()
                for sig in [SIGINT, SIGTERM] {
                    let src = DispatchSource.makeSignalSource(signal: sig, queue: queue)
                    src.setEventHandler { [weak self] in
                        self?.trigger(cont)
                    }
                    src.resume()
                    sources.append(src)
                }
                lock.unlock()
            }
        }

        private func trigger(_ cont: CheckedContinuation<Void, Never>) {
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            resumed = true
            let active = sources
            sources.removeAll()
            lock.unlock()
            for s in active { s.cancel() }
            cont.resume()
        }
    }

    private static func waitForShutdownSignal() async {
        let latch = SignalLatch()
        await latch.wait()
    }

    private static func printUsage() {
        print("""
        magsafe-led-api \(version) — Local HTTP/1.1 API Gateway (non-root)

        Usage:
          magsafe-led-api init [--force] [--token-file <path>]
          magsafe-led-api [serve] [--port 8765] [--token-file <path>]
          magsafe-led-api version

        Security:
          - Always binds strictly to 127.0.0.1 loopback
          - Requires Authorization: Bearer <token> on all /v1/* routes
          - Reads token from MAGSAFE_API_TOKEN env var or ~/.config/magsafe-led/api-token (0600)
          - Refuses to run as root
        """)
    }
}
