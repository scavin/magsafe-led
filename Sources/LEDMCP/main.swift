import Darwin
import Foundation
import LEDMCPCore
import LEDProtocol

@main
struct MagSafeLEDMCPMain {
    static let maxLineBytes = 64 * 1024

    static func main() {
        guard geteuid() != 0 else {
            fputs("Error: magsafe-led-mcp must NOT run as root.\n", stderr)
            exit(3)
        }

        let args = Array(CommandLine.arguments.dropFirst())
        if let first = args.first {
            switch first {
            case "-h", "--help", "help":
                printUsage()
                exit(0)
            case "-v", "--version", "version":
                print("\(MCPServer.serverName) \(MCPServer.serverVersion)")
                exit(0)
            default:
                fputs("Unknown argument: \(first)\n", stderr)
                printUsage()
                exit(2)
            }
        }

        let server = MCPServer(ipcClient: IPCClient())
        runStdioLoop(server: server)
    }

    private static func runStdioLoop(server: MCPServer) {
        let stdinFD = STDIN_FILENO
        let stdoutFD = STDOUT_FILENO
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let n = Darwin.read(stdinFD, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 {
                if !pending.isEmpty {
                    processLine(pending, server: server, stdoutFD: stdoutFD)
                }
                break
            }

            pending.append(contentsOf: chunk[0..<n])

            while let newlineIdx = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[..<newlineIdx])
                pending.removeSubrange(...newlineIdx)
                processLine(line, server: server, stdoutFD: stdoutFD)
            }

            if pending.count > maxLineBytes {
                fputs("Warning: discarded oversized MCP stdin line (> \(maxLineBytes) bytes).\n", stderr)
                pending.removeAll(keepingCapacity: false)
            }
        }
    }

    private static func processLine(_ rawLine: Data, server: MCPServer, stdoutFD: Int32) {
        let trimmed = rawLine.last == 0x0D ? rawLine.dropLast() : rawLine[...]
        guard !trimmed.isEmpty else { return }

        if let response = server.handleLine(Data(trimmed)) {
            var frame = response
            frame.append(0x0A)
            writeAll(fd: stdoutFD, data: frame)
        }
    }

    private static func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < rawBuf.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuf.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    break
                }
                offset += written
            }
        }
    }

    private static func printUsage() {
        print("""
        \(MCPServer.serverName) \(MCPServer.serverVersion) — Native MCP Server (stdio JSON-RPC 2.0)

        Usage:
          magsafe-led-mcp            Start MCP server over stdin/stdout
          magsafe-led-mcp --version  Show version

        Runs as your regular user and communicates with magsafe-led-helper over local Unix IPC.
        """)
    }
}
