import Darwin
import Foundation
import Testing
@testable import LEDCore
@testable import LEDHelperCore
@testable import LEDProtocol

final class SecurityMockSMC: SMCLEDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var currentValue: UInt8 = 0x03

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
        currentValue = mode.rawValue
    }
}

private func makeTempDir() throws -> String {
    let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("magsafe-sec-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func mockConnectedPower() -> PowerStatus {
    PowerStatus(
        isConnectedToAC: true,
        powerSourceState: "AC Power",
        batteryPercent: 90,
        isCharging: false,
        adapterName: "Mock",
        adapterDescription: "pd charger",
        adapterFamilyCode: 0,
        adapterWatts: 65,
        adapterDetailsRaw: [:]
    )
}

@Suite("Security & IPC Hardening Tests")
struct SecurityTests {
    @Test("Rejects unauthorized UID over live Unix Domain Socket before processing payload")
    func rejectsUnauthorizedUID() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let sockPath = (dir as NSString).appendingPathComponent("test.sock")
        let scheduler = TaskScheduler(transport: SecurityMockSMC(), powerStatusProvider: mockConnectedPower)
        // Allow only a non-matching UID (unless running tests as root, in which case UID 0 is always allowed)
        let currentUID = geteuid()
        guard currentUID != 0 else { return }

        let server = IPCServer(
            socketPath: sockPath,
            enforceRootOwnership: false,
            authorizer: HelperAuthorizer(allowedUIDs: [currentUID + 1]),
            scheduler: scheduler
        )
        try server.start()
        defer { server.stop() }

        let client = IPCClient(socketPath: sockPath)
        let resp = try client.send(IPCRequest(command: .status))
        #expect(!resp.ok)
        #expect(resp.error?.code == .unauthorized)
    }

    @Test("Rejects oversized (>16KB) and malformed JSON requests cleanly")
    func rejectsOversizedAndMalformedPayloads() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let sockPath = (dir as NSString).appendingPathComponent("test.sock")
        let scheduler = TaskScheduler(transport: SecurityMockSMC(), powerStatusProvider: mockConnectedPower)
        let server = IPCServer(
            socketPath: sockPath,
            enforceRootOwnership: false,
            authorizer: HelperAuthorizer(allowedUIDs: [geteuid()]),
            scheduler: scheduler
        )
        try server.start()
        defer { server.stop() }

        let client = IPCClient(socketPath: sockPath)

        // 1. Oversized payload (> 16 KB)
        var oversized = Data(repeating: 0x41, count: ProtocolLimits.maxMessageBytes + 128)
        oversized.append(0x0A)
        let rawResp1 = try client.sendRawBytes(oversized)
        let resp1 = try JSONDecoder().decode(IPCResponse.self, from: rawResp1)
        #expect(!resp1.ok)
        #expect(resp1.error?.code == .payloadTooLarge)

        // 2. Malformed JSON
        let badJSON = Data("{not-valid-json}\n".utf8)
        let rawResp2 = try client.sendRawBytes(badJSON)
        let resp2 = try JSONDecoder().decode(IPCResponse.self, from: rawResp2)
        #expect(!resp2.ok)
        #expect(resp2.error?.code == .invalidArgument)
    }

    @Test("Rate limiter enforces burst limit while keeping reset available as safety escape")
    func rateLimiterAndResetEscape() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let sockPath = (dir as NSString).appendingPathComponent("test.sock")
        let scheduler = TaskScheduler(transport: SecurityMockSMC(), powerStatusProvider: mockConnectedPower)
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let limiter = TokenBucketRateLimiter(capacity: 2, refillPerSecond: 0.0, nowProvider: { fixedNow })

        let server = IPCServer(
            socketPath: sockPath,
            enforceRootOwnership: false,
            authorizer: HelperAuthorizer(allowedUIDs: [geteuid()]),
            rateLimiter: limiter,
            scheduler: scheduler
        )
        try server.start()
        defer { server.stop() }

        let client = IPCClient(socketPath: sockPath)
        #expect(try client.send(IPCRequest(command: .status)).ok)
        #expect(try client.send(IPCRequest(command: .status)).ok)

        // 3rd request hits rate limit
        let limited = try client.send(IPCRequest(command: .status))
        #expect(!limited.ok)
        #expect(limited.error?.code == .rateLimited)

        // Safety escape `reset` must still succeed
        let resetResp = try client.send(IPCRequest(command: .reset))
        #expect(resetResp.ok)
    }

    @Test("Rejects symlinked config file and symlinked socket directory")
    func rejectsSymlinkAttacks() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }

        // 1. Symlink config file
        let realConfig = (dir as NSString).appendingPathComponent("real-config.json")
        let symlinkConfig = (dir as NSString).appendingPathComponent("symlink-config.json")
        try Data("{\"allowed_uids\":[501]}".utf8).write(to: URL(fileURLWithPath: realConfig))
        try FileManager.default.createSymbolicLink(atPath: symlinkConfig, withDestinationPath: realConfig)

        #expect(throws: AuthorizationError.self) {
            _ = try HelperAuthorizer.loadConfig(from: symlinkConfig, enforceRootOwnership: false)
        }

        // 2. Symlink socket parent directory
        let realDir = (dir as NSString).appendingPathComponent("real-dir")
        let linkDir = (dir as NSString).appendingPathComponent("link-dir")
        try FileManager.default.createDirectory(atPath: realDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkDir, withDestinationPath: realDir)

        let scheduler = TaskScheduler(transport: SecurityMockSMC(), powerStatusProvider: mockConnectedPower)
        let server = IPCServer(
            socketPath: (linkDir as NSString).appendingPathComponent("test.sock"),
            enforceRootOwnership: false,
            authorizer: HelperAuthorizer(allowedUIDs: [geteuid()]),
            scheduler: scheduler
        )
        #expect(throws: IPCServerError.self) {
            try server.start()
        }
    }
}
