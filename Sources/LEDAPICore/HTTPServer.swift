import Foundation
import LEDProtocol
import Network

public enum HTTPServerError: Error, LocalizedError, Sendable {
    case invalidPort(UInt16)
    case startFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPort(let p): return "Invalid TCP port: \(p)."
        case .startFailed(let msg): return "Failed to start local HTTP server: \(msg)."
        }
    }
}

/// Lightweight local-only HTTP/1.1 server built directly on Apple's `Network.framework`.
/// Strictly binds to `127.0.0.1` loopback and enforces Host/Bearer/body-size security limits.
public final class LocalHTTPServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 8765

    private let requestedPort: UInt16
    private let expectedToken: String
    private let ipcSender: @Sendable (IPCRequest) throws -> IPCResponse
    private let queue = DispatchQueue(label: "com.appinn.magsafe-led.http-server")

    private let lock = NSLock()
    private var listener: NWListener?
    private var router: APIRouter?
    private var activeSessions: [ObjectIdentifier: ConnectionSession] = [:]
    private var _boundPort: UInt16 = 0

    public var boundPort: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return _boundPort
    }

    public init(
        port: UInt16 = LocalHTTPServer.defaultPort,
        expectedToken: String,
        ipcClient: IPCClient = IPCClient()
    ) {
        self.requestedPort = port
        self.expectedToken = expectedToken
        self.ipcSender = { req in try ipcClient.send(req) }
    }

    public init(
        port: UInt16 = LocalHTTPServer.defaultPort,
        expectedToken: String,
        ipcSender: @escaping @Sendable (IPCRequest) throws -> IPCResponse
    ) {
        self.requestedPort = port
        self.expectedToken = expectedToken
        self.ipcSender = ipcSender
    }

    deinit {
        stop()
    }

    public func start() async throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port
        if requestedPort == 0 {
            nwPort = .any
        } else {
            guard let p = NWEndpoint.Port(rawValue: requestedPort) else {
                throw HTTPServerError.invalidPort(requestedPort)
            }
            nwPort = p
        }
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        let newListener: NWListener
        do {
            newListener = try NWListener(using: params)
        } catch {
            throw HTTPServerError.startFailed(error.localizedDescription)
        }

        let startLatch = StartLatch()

        newListener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard let self else { return }
                let actualPort = newListener.port?.rawValue ?? self.requestedPort
                self.lock.lock()
                self._boundPort = actualPort
                self.router = APIRouter(
                    port: actualPort,
                    expectedToken: self.expectedToken,
                    ipcSender: self.ipcSender
                )
                self.lock.unlock()
                startLatch.succeed()
            case .failed(let error):
                startLatch.fail(HTTPServerError.startFailed(error.localizedDescription))
            case .cancelled:
                startLatch.fail(HTTPServerError.startFailed("Listener was cancelled before becoming ready."))
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.acceptConnection(connection)
        }

        lock.withLock {
            self.listener = newListener
        }

        newListener.start(queue: queue)
        try await startLatch.wait()
    }

    public func stop() {
        let current: NWListener?
        let sessions: [ConnectionSession]
        lock.lock()
        current = listener
        listener = nil
        sessions = Array(activeSessions.values)
        activeSessions.removeAll()
        lock.unlock()
        current?.cancel()
        for session in sessions {
            session.forceCancel()
        }
    }

    private func acceptConnection(_ connection: NWConnection) {
        lock.lock()
        let allowed = activeSessions.count < ProtocolLimits.maxConcurrentConnections
        let currentRouter = router
        guard allowed, let currentRouter else {
            lock.unlock()
            connection.cancel()
            return
        }

        let session = ConnectionSession(
            connection: connection,
            router: currentRouter,
            queue: queue,
            onFinish: { [weak self] finishedId in
                self?.removeSession(id: finishedId)
            }
        )
        activeSessions[session.id] = session
        lock.unlock()

        session.start()
    }

    private func removeSession(id: ObjectIdentifier) {
        lock.lock()
        activeSessions.removeValue(forKey: id)
        lock.unlock()
    }
}

private final class StartLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, Error>?
    private var continuation: CheckedContinuation<Void, Error>?

    func wait() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let existing = result {
                lock.unlock()
                cont.resume(with: existing)
            } else {
                continuation = cont
                lock.unlock()
            }
        }
    }

    func succeed() {
        resolve(.success(()))
    }

    func fail(_ error: Error) {
        resolve(.failure(error))
    }

    private func resolve(_ value: Result<Void, Error>) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = value
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: value)
    }
}

private final class ConnectionSession: @unchecked Sendable {
    var id: ObjectIdentifier { ObjectIdentifier(self) }

    private let connection: NWConnection
    private let router: APIRouter
    private let queue: DispatchQueue
    private let onFinish: @Sendable (ObjectIdentifier) -> Void

    private var buffer = Data()
    private var finished = false
    private var timeoutItem: DispatchWorkItem?

    init(
        connection: NWConnection,
        router: APIRouter,
        queue: DispatchQueue,
        onFinish: @escaping @Sendable (ObjectIdentifier) -> Void
    ) {
        self.connection = connection
        self.router = router
        self.queue = queue
        self.onFinish = onFinish
    }

    func forceCancel() {
        queue.async { [weak self] in
            self?.cleanup()
        }
    }

    func start() {
        let timer = DispatchWorkItem { [weak self] in
            self?.sendAndClose(HTTPResponse.error(
                statusCode: 408,
                reasonPhrase: "Request Timeout",
                code: "REQUEST_TIMEOUT",
                message: "HTTP request timed out."
            ))
        }
        timeoutItem = timer
        queue.asyncAfter(deadline: .now() + .seconds(ProtocolLimits.socketTimeoutSeconds), execute: timer)

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receiveNext()
            case .failed, .cancelled:
                self?.cleanup()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveNext() {
        guard !finished else { return }
        let maxTotal = HTTPRequestParser.maxHeaderBytes + HTTPRequestParser.maxBodyBytes + 64
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] content, _, isComplete, error in
            guard let self, !self.finished else { return }

            if let error {
                _ = error
                self.cleanup()
                return
            }

            if let content, !content.isEmpty {
                self.buffer.append(content)
                if self.buffer.count > maxTotal {
                    self.sendAndClose(HTTPResponse.error(
                        statusCode: 413,
                        reasonPhrase: "Payload Too Large",
                        code: IPCErrorCode.payloadTooLarge.rawValue,
                        message: "HTTP request exceeds maximum allowed size."
                    ))
                    return
                }
            }

            switch HTTPRequestParser.parse(self.buffer) {
            case .incomplete:
                if isComplete {
                    self.sendAndClose(HTTPResponse.error(
                        statusCode: 400,
                        reasonPhrase: "Bad Request",
                        code: IPCErrorCode.invalidArgument.rawValue,
                        message: "Incomplete HTTP request."
                    ))
                } else {
                    self.receiveNext()
                }

            case .badRequest(let msg):
                self.sendAndClose(HTTPResponse.error(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    code: IPCErrorCode.invalidArgument.rawValue,
                    message: msg
                ))

            case .payloadTooLarge(let msg):
                self.sendAndClose(HTTPResponse.error(
                    statusCode: 413,
                    reasonPhrase: "Payload Too Large",
                    code: IPCErrorCode.payloadTooLarge.rawValue,
                    message: msg
                ))

            case .parsed(let request):
                self.timeoutItem?.cancel()
                self.timeoutItem = nil
                let router = self.router
                let session = self
                DispatchQueue.global(qos: .userInitiated).async {
                    let response = router.route(request)
                    session.queue.async {
                        session.sendAndClose(response)
                    }
                }
            }
        }
    }

    private func sendAndClose(_ response: HTTPResponse) {
        guard !finished else { return }
        timeoutItem?.cancel()
        timeoutItem = nil
        let raw = response.serialize()
        connection.send(content: raw, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.cleanup()
        })
    }

    private func cleanup() {
        guard !finished else { return }
        finished = true
        timeoutItem?.cancel()
        timeoutItem = nil
        connection.cancel()
        onFinish(id)
    }
}
