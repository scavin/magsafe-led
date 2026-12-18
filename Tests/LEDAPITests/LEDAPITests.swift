import Darwin
import Foundation
import Testing
@testable import LEDAPICore
@testable import LEDCore
@testable import LEDHelperCore
@testable import LEDProtocol

final class APIMockSMC: SMCLEDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var currentValue: UInt8 = 0x00
    private var writes: [ACLCMode] = []

    func recordedWrites() -> [ACLCMode] {
        lock.lock()
        defer { lock.unlock() }
        return writes
    }

    func getACLCKeyInfo() throws -> ACLCKeyInfo {
        ACLCKeyInfo(dataSize: 1, dataType: "ui8", dataAttributes: 0xd4)
    }

    func readACLC() throws -> UInt8 {
        lock.lock()
        defer { lock.unlock() }
        return currentValue
    }

    func writeACLC(_ mode: ACLCMode) throws {
        lock.lock()
        defer { lock.unlock() }
        writes.append(mode)
        currentValue = mode.rawValue
    }
}

private func makeTempDir() throws -> String {
    let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("magsafe-api-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func mockConnectedPower() -> PowerStatus {
    PowerStatus(
        isConnectedToAC: true,
        powerSourceState: "AC Power",
        batteryPercent: 80,
        isCharging: false,
        adapterName: "Mock MagSafe 3",
        adapterDescription: "pd charger",
        adapterFamilyCode: 0xe000400a,
        adapterWatts: 65,
        adapterDetailsRaw: [:]
    )
}

/// Minimal raw TCP HTTP/1.1 client for testing real socket behavior including custom Host headers.
private func sendRawHTTP(port: UInt16, rawRequest: String) throws -> (statusCode: Int, headers: [String: String], body: Data) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else {
        throw NSError(domain: "TestTCP", code: Int(errno))
    }
    defer { close(fd) }

    var tv = timeval(tv_sec: 3, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let rc = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard rc == 0 else {
        throw NSError(domain: "TestTCPConnect", code: Int(errno))
    }

    let reqData = Data(rawRequest.utf8)
    reqData.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { return }
        var sent = 0
        while sent < rawBuf.count {
            let n = Darwin.write(fd, base.advanced(by: sent), rawBuf.count - sent)
            if n <= 0 { break }
            sent += n
        }
    }

    var response = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = Darwin.read(fd, &buf, buf.count)
        if n <= 0 { break }
        response.append(contentsOf: buf[0..<n])
    }

    let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
    guard let range = response.range(of: delimiter),
          let headStr = String(data: response[..<range.lowerBound], encoding: .utf8) else {
        throw NSError(domain: "TestHTTPParse", code: -1)
    }

    let lines = headStr.components(separatedBy: "\r\n")
    let statusParts = (lines.first ?? "").split(separator: " ")
    let statusCode = statusParts.count >= 2 ? (Int(statusParts[1]) ?? 0) : 0

    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
        if let idx = line.firstIndex(of: ":") {
            let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
    }

    let body = Data(response[range.upperBound...])
    return (statusCode, headers, body)
}

@Suite("LEDAPI Security & Integration Tests")
struct LEDAPITests {
    @Test("TokenManager initializes 0600 token file, rejects overwrite, rejects world-readable and symlink files")
    func tokenManagerSecurity() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let tokenPath = (dir as NSString).appendingPathComponent("api-token")
        let token = try TokenManager.initializeToken(at: tokenPath, force: false)
        #expect(token.count == 64)

        // Duplicate init without --force must fail
        #expect(throws: TokenError.self) {
            _ = try TokenManager.initializeToken(at: tokenPath, force: false)
        }

        // Valid load from 0600 file
        let loaded = try TokenManager.loadToken(from: tokenPath, environment: [:])
        #expect(loaded == token)

        // Environment variable takes precedence
        let envToken = try TokenManager.loadToken(from: tokenPath, environment: [TokenManager.envTokenKey: "0123456789abcdef0123456789abcdef"])
        #expect(envToken == "0123456789abcdef0123456789abcdef")

        // Overly permissive file mode (0644) must be rejected
        _ = chmod(tokenPath, 0o644)
        #expect(throws: TokenError.self) {
            _ = try TokenManager.loadToken(from: tokenPath, environment: [:])
        }

        // Symlink token file must be rejected
        let linkPath = (dir as NSString).appendingPathComponent("link-token")
        _ = chmod(tokenPath, 0o600)
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: tokenPath)
        #expect(throws: TokenError.self) {
            _ = try TokenManager.loadToken(from: linkPath, environment: [:])
        }
    }

    @Test("AuthMiddleware blocks DNS rebinding Host headers and validates Bearer token in constant time")
    func authMiddlewareChecks() {
        #expect(AuthMiddleware.isAllowedHost("127.0.0.1:8765", port: 8765))
        #expect(AuthMiddleware.isAllowedHost("localhost:8765", port: 8765))
        #expect(AuthMiddleware.isAllowedHost("127.0.0.1", port: 8765))
        #expect(!AuthMiddleware.isAllowedHost("evil.example.com", port: 8765))
        #expect(!AuthMiddleware.isAllowedHost("127.0.0.1.evil.com:8765", port: 8765))
        #expect(!AuthMiddleware.isAllowedHost(nil, port: 8765))

        let secret = "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4"
        #expect(AuthMiddleware.isAuthorizedBearer(authorizationHeader: "Bearer \(secret)", expectedToken: secret))
        #expect(AuthMiddleware.isAuthorizedBearer(authorizationHeader: "bearer \(secret)", expectedToken: secret))
        #expect(!AuthMiddleware.isAuthorizedBearer(authorizationHeader: "Bearer wrong", expectedToken: secret))
        #expect(!AuthMiddleware.isAuthorizedBearer(authorizationHeader: "Basic \(secret)", expectedToken: secret))
        #expect(!AuthMiddleware.isAuthorizedBearer(authorizationHeader: nil, expectedToken: secret))
    }

    @Test("HTTPRequestParser enforces 16KB body cap and rejects chunked encoding")
    func httpParserLimits() {
        let oversized = "POST /v1/led HTTP/1.1\r\nHost: 127.0.0.1:8765\r\nContent-Length: 20000\r\n\r\n"
        if case .payloadTooLarge = HTTPRequestParser.parse(Data(oversized.utf8)) {
            // Expected
        } else {
            Issue.record("Expected .payloadTooLarge for >16KB Content-Length")
        }

        let chunked = "POST /v1/led HTTP/1.1\r\nHost: 127.0.0.1:8765\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"
        if case .badRequest = HTTPRequestParser.parse(Data(chunked.utf8)) {
            // Expected
        } else {
            Issue.record("Expected .badRequest for Transfer-Encoding: chunked")
        }
    }

    @Test("End-to-end LocalHTTPServer -> IPCClient -> IPCServer -> TaskScheduler -> MockSMC")
    func endToEndHTTPToIPC() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let sockPath = (dir as NSString).appendingPathComponent("e2e.sock")
        let smc = APIMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: mockConnectedPower)
        let ipcServer = IPCServer(
            socketPath: sockPath,
            enforceRootOwnership: false,
            authorizer: HelperAuthorizer(allowedUIDs: [geteuid()]),
            scheduler: scheduler
        )
        try ipcServer.start()
        defer { ipcServer.stop() }

        let token = try TokenManager.generateSecureToken()
        let httpServer = LocalHTTPServer(
            port: 0, // Ephemeral loopback port
            expectedToken: token,
            ipcClient: IPCClient(socketPath: sockPath)
        )
        try await httpServer.start()
        defer { httpServer.stop() }

        let port = httpServer.boundPort
        #expect(port > 0)

        // 1. DNS Rebinding attempt -> 403 Forbidden, no CORS header
        let badHostResp = try sendRawHTTP(
            port: port,
            rawRequest: "GET /v1/status HTTP/1.1\r\nHost: attacker.evil\r\nAuthorization: Bearer \(token)\r\n\r\n"
        )
        #expect(badHostResp.statusCode == 403)
        #expect(badHostResp.headers["access-control-allow-origin"] == nil)

        // 2. Missing Bearer token -> 401 Unauthorized
        let unauthResp = try sendRawHTTP(
            port: port,
            rawRequest: "GET /v1/status HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
        )
        #expect(unauthResp.statusCode == 401)
        #expect(unauthResp.headers["www-authenticate"] == "Bearer")

        // 3. CORS preflight OPTIONS -> 405 Method Not Allowed, no Access-Control-Allow-Origin
        let optResp = try sendRawHTTP(
            port: port,
            rawRequest: "OPTIONS /v1/led HTTP/1.1\r\nHost: localhost:\(port)\r\nOrigin: https://evil.example\r\n\r\n"
        )
        #expect(optResp.statusCode == 405)
        #expect(optResp.headers["access-control-allow-origin"] == nil)

        // 4. GET /v1/capabilities -> 200 OK
        let capResp = try sendRawHTTP(
            port: port,
            rawRequest: "GET /v1/capabilities HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n\r\n"
        )
        #expect(capResp.statusCode == 200)
        let capText = String(data: capResp.body, encoding: .utf8) ?? ""
        #expect(capText.contains("\"api_version\":\"0.3.0\""))

        // 5. POST /v1/led with wrong Content-Type -> 415 Unsupported Media Type
        let badCTBody = "{\"mode\":\"green\",\"duration_ms\":500}"
        let badCTResp = try sendRawHTTP(
            port: port,
            rawRequest: "POST /v1/led HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\nContent-Type: text/plain\r\nContent-Length: \(badCTBody.utf8.count)\r\n\r\n\(badCTBody)"
        )
        #expect(badCTResp.statusCode == 415)

        // 6. POST /v1/led -> 202 Accepted and writes green (0x03) to MockSMC
        let ledBody = "{\"mode\":\"green\",\"duration_ms\":1500}"
        let ledResp = try sendRawHTTP(
            port: port,
            rawRequest: "POST /v1/led HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\nContent-Type: application/json\r\nContent-Length: \(ledBody.utf8.count)\r\n\r\n\(ledBody)"
        )
        #expect(ledResp.statusCode == 202)
        try await Task.sleep(for: .milliseconds(80))
        #expect(smc.recordedWrites().contains(.green))

        // 7. POST /v1/pattern -> 202 Accepted (queued behind active LED task)
        let patternBody = "{\"steps\":[{\"color\":\"amber\",\"duration_ms\":250}],\"repeat\":1}"
        let patternResp = try sendRawHTTP(
            port: port,
            rawRequest: "POST /v1/pattern HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\nContent-Type: application/json\r\nContent-Length: \(patternBody.utf8.count)\r\n\r\n\(patternBody)"
        )
        #expect(patternResp.statusCode == 202)

        // 8. GET /v1/queue -> 200 OK showing queued task
        let queueResp = try sendRawHTTP(
            port: port,
            rawRequest: "GET /v1/queue HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n\r\n"
        )
        #expect(queueResp.statusCode == 200)
        #expect((String(data: queueResp.body, encoding: .utf8) ?? "").contains("\"queued_tasks\""))

        // 9. POST /v1/reset -> 200 OK and writes systemControl (0x00)
        let resetResp = try sendRawHTTP(
            port: port,
            rawRequest: "POST /v1/reset HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n\r\n"
        )
        #expect(resetResp.statusCode == 200)
        #expect(smc.recordedWrites().last == .systemControl)
    }
}
