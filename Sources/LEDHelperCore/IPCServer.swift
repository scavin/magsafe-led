import Darwin
import Foundation
import LEDCore
import LEDProtocol

public enum IPCServerError: Error, LocalizedError, Equatable, Sendable {
    case insecureDirectory(String)
    case socketSetupFailed(String)

    public var errorDescription: String? {
        switch self {
        case .insecureDirectory(let msg): return msg
        case .socketSetupFailed(let msg): return msg
        }
    }
}

/// Secure Unix Domain Socket NDJSON server enforcing kernel peer UID authorization,
/// message size caps, connection limits, and per-UID rate limiting.
public final class IPCServer: @unchecked Sendable {
    public let socketPath: String
    private let enforceRootOwnership: Bool
    private let authorizer: HelperAuthorizer
    private let rateLimiter: TokenBucketRateLimiter
    private let scheduler: TaskScheduler

    private let stateLock = NSLock()
    private var serverFD: Int32 = -1
    private var isRunning = false
    private var activeConnections = 0
    private var acceptThread: Thread?

    public init(
        socketPath: String = ProtocolLimits.socketPath,
        enforceRootOwnership: Bool = true,
        authorizer: HelperAuthorizer,
        rateLimiter: TokenBucketRateLimiter = TokenBucketRateLimiter(),
        scheduler: TaskScheduler
    ) {
        self.socketPath = socketPath
        self.enforceRootOwnership = enforceRootOwnership
        self.authorizer = authorizer
        self.rateLimiter = rateLimiter
        self.scheduler = scheduler
    }

    deinit {
        stop()
    }

    public func start() throws {
        stateLock.lock()
        guard !isRunning else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let parentDir = (socketPath as NSString).deletingLastPathComponent
        try Self.ensureSafeSocketDirectory(parentDir, enforceRootOwnership: enforceRootOwnership)
        try Self.removeStaleSocketSafely(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCServerError.socketSetupFailed("socket() failed: \(String(cString: strerror(errno)))")
        }

        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            close(fd)
            throw IPCServerError.socketSetupFailed("Socket path too long: \(socketPath)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            for i in 0..<pathBytes.count {
                buffer[i] = UInt8(bitPattern: pathBytes[i])
            }
        }

        let bindRc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRc == 0 else {
            let err = errno
            close(fd)
            throw IPCServerError.socketSetupFailed("bind(\(socketPath)) failed: \(String(cString: strerror(err)))")
        }

        // Allow local clients to connect; strict authorization is enforced via LOCAL_PEERCRED UID allowlist.
        _ = chmod(socketPath, 0o666)

        guard listen(fd, Int32(ProtocolLimits.maxConcurrentConnections)) == 0 else {
            let err = errno
            close(fd)
            _ = unlink(socketPath)
            throw IPCServerError.socketSetupFailed("listen() failed: \(String(cString: strerror(err)))")
        }

        stateLock.lock()
        serverFD = fd
        isRunning = true
        let thread = Thread { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        thread.name = "com.appinn.magsafe-led.ipc-accept"
        acceptThread = thread
        stateLock.unlock()

        thread.start()
    }

    public func stop() {
        stateLock.lock()
        let wasRunning = isRunning
        isRunning = false
        let fd = serverFD
        serverFD = -1
        stateLock.unlock()

        if fd >= 0 {
            _ = shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        if wasRunning {
            try? Self.removeStaleSocketSafely(socketPath)
        }
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            stateLock.lock()
            let running = isRunning
            stateLock.unlock()
            if !running { break }

            let clientFD = accept(listenFD, nil, nil)
            if clientFD < 0 {
                let err = errno
                if err == EINTR { continue }
                break
            }

            stateLock.lock()
            let canAccept = activeConnections < ProtocolLimits.maxConcurrentConnections
            if canAccept {
                activeConnections += 1
            }
            stateLock.unlock()

            if !canAccept {
                let resp = IPCResponse.failure(
                    requestId: "none",
                    code: .rateLimited,
                    message: "Too many concurrent IPC connections."
                )
                Self.writeResponse(fd: clientFD, response: resp)
                close(clientFD)
                continue
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                defer {
                    close(clientFD)
                    self?.decrementConnections()
                }
                await self?.handleConnection(clientFD: clientFD)
            }
        }
    }

    private func decrementConnections() {
        stateLock.lock()
        activeConnections = max(0, activeConnections - 1)
        stateLock.unlock()
    }

    private func handleConnection(clientFD: Int32) async {
        var one: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: ProtocolLimits.socketTimeoutSeconds, tv_usec: 0)
        _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // 1. Kernel peer UID verification BEFORE reading any client bytes.
        let creds: PeerCredentials
        do {
            creds = try PeerCredentials.fromSocket(clientFD)
        } catch {
            Self.writeResponse(
                fd: clientFD,
                response: .failure(requestId: "none", code: .unauthorized, message: error.localizedDescription)
            )
            return
        }

        guard authorizer.isAuthorized(uid: creds.uid) else {
            Self.writeResponse(
                fd: clientFD,
                response: .failure(
                    requestId: "none",
                    code: .unauthorized,
                    message: "UID \(creds.uid) is not authorized to control MagSafe LED."
                )
            )
            return
        }

        // 2. Bounded NDJSON read (<= 16 KB).
        let readResult = Self.readBoundedLine(fd: clientFD, maxBytes: ProtocolLimits.maxMessageBytes)
        let lineData: Data
        switch readResult {
        case .success(let data):
            lineData = data
        case .tooLarge:
            Self.writeResponse(
                fd: clientFD,
                response: .failure(
                    requestId: "none",
                    code: .payloadTooLarge,
                    message: "IPC request exceeds maximum \(ProtocolLimits.maxMessageBytes) bytes."
                )
            )
            return
        case .ioError(let msg):
            Self.writeResponse(
                fd: clientFD,
                response: .failure(requestId: "none", code: .invalidArgument, message: msg)
            )
            return
        }

        // 3. Decode JSON request.
        let request: IPCRequest
        do {
            request = try JSONDecoder().decode(IPCRequest.self, from: lineData)
        } catch {
            Self.writeResponse(
                fd: clientFD,
                response: .failure(
                    requestId: "none",
                    code: .invalidArgument,
                    message: "Malformed JSON request: \(error.localizedDescription)"
                )
            )
            return
        }

        // 4. Rate limit per UID (reset & stop remain available as safety escapes).
        let isSafetyEscape = (request.command == .reset || request.command == .stop)
        if !isSafetyEscape && !rateLimiter.allow(uid: creds.uid) {
            Self.writeResponse(
                fd: clientFD,
                response: .failure(
                    requestId: request.requestId,
                    code: .rateLimited,
                    message: "Rate limit exceeded for UID \(creds.uid)."
                )
            )
            return
        }

        // 5. Execute via serialized TaskScheduler.
        let response = await scheduler.handle(request)
        Self.writeResponse(fd: clientFD, response: response)
    }

    private enum LineReadResult {
        case success(Data)
        case tooLarge
        case ioError(String)
    }

    private static func readBoundedLine(fd: Int32, maxBytes: Int) -> LineReadResult {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)

        while true {
            let remaining = (maxBytes + 1) - buffer.count
            if remaining <= 0 {
                return .tooLarge
            }
            let n = Darwin.read(fd, &chunk, min(chunk.count, remaining))
            if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK {
                    return .ioError("Read timed out waiting for newline-delimited JSON.")
                }
                return .ioError("Socket read error: \(String(cString: strerror(err))).")
            }
            if n == 0 {
                if buffer.isEmpty {
                    return .ioError("Empty IPC request.")
                }
                return buffer.count <= maxBytes ? .success(buffer) : .tooLarge
            }

            if let newlineIdx = chunk[0..<n].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<newlineIdx])
                return buffer.count <= maxBytes ? .success(buffer) : .tooLarge
            }

            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > maxBytes {
                return .tooLarge
            }
        }
    }

    private static func writeResponse(fd: Int32, response: IPCResponse) {
        guard var encoded = try? JSONEncoder().encode(response) else { return }
        encoded.append(0x0A)
        encoded.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: offset), rawBuf.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                offset += n
            }
        }
    }

    private static func ensureSafeSocketDirectory(_ dir: String, enforceRootOwnership: Bool) throws {
        var st = stat()
        if lstat(dir, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw IPCServerError.insecureDirectory("Socket directory \(dir) must be a regular directory (symlinks rejected).")
            }
            if enforceRootOwnership {
                guard st.st_uid == 0 else {
                    throw IPCServerError.insecureDirectory("Socket directory \(dir) must be owned by root.")
                }
            }
            return
        }

        if mkdir(dir, 0o755) != 0 && errno != EEXIST {
            throw IPCServerError.insecureDirectory("Failed to create socket directory \(dir): \(String(cString: strerror(errno)))")
        }
    }

    private static func removeStaleSocketSafely(_ path: String) throws {
        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFSOCK else {
                throw IPCServerError.insecureDirectory("Refusing to remove non-socket file at \(path).")
            }
            _ = unlink(path)
        }
    }
}
