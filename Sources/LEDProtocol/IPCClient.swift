import Darwin
import Foundation

public enum IPCClientError: Error, LocalizedError, Equatable, Sendable {
    case helperUnavailable(String)
    case payloadTooLarge
    case timeout
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case .helperUnavailable(let msg):
            return msg
        case .payloadTooLarge:
            return "IPC request exceeds maximum allowed size (\(ProtocolLimits.maxMessageBytes) bytes)."
        case .timeout:
            return "Timed out communicating with magsafe-led-helper."
        case .protocolError(let msg):
            return msg
        }
    }

    public var errorCode: IPCErrorCode {
        switch self {
        case .helperUnavailable: return .helperUnavailable
        case .payloadTooLarge: return .payloadTooLarge
        case .timeout: return .internalError
        case .protocolError: return .internalError
        }
    }
}

/// Shared Unix Domain Socket NDJSON client used by `LEDCLI`, `LEDDemo`, and future `LEDAPI`.
public struct IPCClient: Sendable {
    public let socketPath: String
    public let timeoutSeconds: Int

    public init(
        socketPath: String = ProtocolLimits.socketPath,
        timeoutSeconds: Int = ProtocolLimits.socketTimeoutSeconds
    ) {
        self.socketPath = socketPath
        self.timeoutSeconds = timeoutSeconds
    }

    public func isReachable() -> Bool {
        guard let fd = try? connectSocket() else { return false }
        close(fd)
        return true
    }

    public func send(_ request: IPCRequest) throws -> IPCResponse {
        let encoder = JSONEncoder()
        var payload = try encoder.encode(request)
        payload.append(0x0A) // NDJSON newline

        guard payload.count <= ProtocolLimits.maxMessageBytes else {
            throw IPCClientError.payloadTooLarge
        }

        let responseBytes = try sendRawBytes(payload)
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(IPCResponse.self, from: responseBytes)
        } catch {
            throw IPCClientError.protocolError("Failed to decode IPC response: \(error.localizedDescription)")
        }
    }

    /// Low-level raw byte exchange helper (also used by SecurityTests for malformed/oversized payloads).
    public func sendRawBytes(_ data: Data) throws -> Data {
        let fd = try connectSocket()
        defer { close(fd) }

        try writeAll(fd: fd, data: data)
        return try readLine(fd: fd, maxBytes: 64 * 1024)
    }

    private func connectSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCClientError.helperUnavailable("Failed to create Unix socket (\(String(cString: strerror(errno)))).")
        }

        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            close(fd)
            throw IPCClientError.protocolError("Socket path exceeds maximum Unix socket length.")
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            for i in 0..<pathBytes.count {
                buffer[i] = UInt8(bitPattern: pathBytes[i])
            }
        }

        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        guard result == 0 else {
            let err = errno
            close(fd)
            throw IPCClientError.helperUnavailable(
                "Cannot connect to magsafe-led-helper at \(socketPath) (\(String(cString: strerror(err)))). Run `sudo magsafe-led install` or check `magsafe-led service status`."
            )
        }

        return fd
    }

    private func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < rawBuf.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuf.count - offset)
                if written < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK { throw IPCClientError.timeout }
                    throw IPCClientError.protocolError("Socket write failed: \(String(cString: strerror(err))).")
                }
                offset += written
            }
        }
    }

    private func readLine(fd: Int32, maxBytes: Int) throws -> Data {
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)

        while result.count < maxBytes {
            let n = Darwin.read(fd, &chunk, min(chunk.count, maxBytes - result.count))
            if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { throw IPCClientError.timeout }
                throw IPCClientError.protocolError("Socket read failed: \(String(cString: strerror(err))).")
            }
            if n == 0 {
                break
            }
            if let newlineIdx = chunk[0..<n].firstIndex(of: 0x0A) {
                result.append(contentsOf: chunk[0..<newlineIdx])
                return result
            }
            result.append(contentsOf: chunk[0..<n])
        }

        if result.isEmpty {
            throw IPCClientError.protocolError("Empty response from magsafe-led-helper.")
        }
        return result
    }
}
