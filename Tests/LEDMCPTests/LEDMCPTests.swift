import Darwin
import Foundation
import Testing
@testable import LEDCore
@testable import LEDHelperCore
@testable import LEDMCPCore
@testable import LEDProtocol

final class MCPMockSMC: SMCLEDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var currentValue: UInt8 = 0x03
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
    let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("magsafe-mcp-\(UUID().uuidString.prefix(8))")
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

@Suite("LEDMCP Server Tests")
struct LEDMCPTests {
    @Test("Handles MCP initialize handshake, notifications, ping, and tools/list")
    func protocolHandshakeAndToolListing() throws {
        let server = MCPServer(ipcSender: { req in
            IPCResponse.success(requestId: req.requestId, data: IPCResponseData())
        })

        // 1. initialize
        let initReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#.utf8)
        let initRespData = try #require(server.handleLine(initReq))
        let initResp = try JSONDecoder().decode(JSONValue.self, from: initRespData)
        #expect(initResp.objectValue?["result"]?.objectValue?["protocolVersion"]?.stringValue == "2025-03-26")
        #expect(initResp.objectValue?["result"]?.objectValue?["serverInfo"]?.objectValue?["name"]?.stringValue == "magsafe-led-mcp")

        // 2. notifications/initialized must return nil
        let notif = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        #expect(server.handleLine(notif) == nil)

        // 3. ping
        let pingReq = Data(#"{"jsonrpc":"2.0","id":"p-1","method":"ping"}"#.utf8)
        let pingRespData = try #require(server.handleLine(pingReq))
        let pingResp = try JSONDecoder().decode(JSONValue.self, from: pingRespData)
        #expect(pingResp.objectValue?["id"]?.stringValue == "p-1")
        #expect(pingResp.objectValue?["result"]?.objectValue != nil)

        // 4. tools/list returns all 7 tools
        let listReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
        let listRespData = try #require(server.handleLine(listReq))
        let listResp = try JSONDecoder().decode(JSONValue.self, from: listRespData)
        let tools = listResp.objectValue?["result"]?.objectValue?["tools"]?.arrayValue ?? []
        #expect(tools.count == 7)
        let toolNames = Set(tools.compactMap { $0.objectValue?["name"]?.stringValue })
        #expect(toolNames.contains("magsafe_led_notify"))
        #expect(toolNames.contains("magsafe_led_status"))
        #expect(toolNames.contains("magsafe_led_reset"))
    }

    @Test("Returns proper JSON-RPC 2.0 error codes for malformed JSON, unknown methods, and invalid tool args")
    func errorHandling() throws {
        let server = MCPServer(ipcSender: { req in
            IPCResponse.success(requestId: req.requestId, data: IPCResponseData())
        })

        // Parse error (-32700)
        let badJSON = try #require(server.handleLine(Data("{bad".utf8)))
        let badJSONVal = try JSONDecoder().decode(JSONValue.self, from: badJSON)
        #expect(badJSONVal.objectValue?["error"]?.objectValue?["code"]?.intValue == -32700)

        // Unknown method (-32601)
        let unknownMethod = try #require(server.handleLine(Data(#"{"jsonrpc":"2.0","id":9,"method":"resources/list"}"#.utf8)))
        let unknownMethodVal = try JSONDecoder().decode(JSONValue.self, from: unknownMethod)
        #expect(unknownMethodVal.objectValue?["error"]?.objectValue?["code"]?.intValue == -32601)

        // Invalid tool argument returns MCP tool result with isError=true
        let badArgsReq = Data(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"magsafe_led_notify","arguments":{"event":"rainbow"}}}"#.utf8)
        let badArgsResp = try #require(server.handleLine(badArgsReq))
        let badArgsVal = try JSONDecoder().decode(JSONValue.self, from: badArgsResp)
        #expect(badArgsVal.objectValue?["result"]?.objectValue?["isError"]?.boolValue == true)
    }

    @Test("End-to-end MCPServer -> IPCClient -> IPCServer -> TaskScheduler -> MockSMC")
    func endToEndMCPToIPC() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let sockPath = (dir as NSString).appendingPathComponent("mcp-e2e.sock")
        let smc = MCPMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: mockConnectedPower)
        let ipcServer = IPCServer(
            socketPath: sockPath,
            enforceRootOwnership: false,
            authorizer: HelperAuthorizer(allowedUIDs: [geteuid()]),
            scheduler: scheduler
        )
        try ipcServer.start()
        defer { ipcServer.stop() }

        let mcpServer = MCPServer(ipcClient: IPCClient(socketPath: sockPath))

        // 1. Call magsafe_led_status
        let statusReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"magsafe_led_status","arguments":{}}}"#.utf8)
        let statusRespData = try #require(mcpServer.handleLine(statusReq))
        let statusResp = try JSONDecoder().decode(JSONValue.self, from: statusRespData)
        #expect(statusResp.objectValue?["result"]?.objectValue?["isError"]?.boolValue == false)

        // 2. Call magsafe_led_notify (needs_attention)
        let notifyReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"magsafe_led_notify","arguments":{"event":"needs_attention"}}}"#.utf8)
        let notifyRespData = try #require(mcpServer.handleLine(notifyReq))
        let notifyResp = try JSONDecoder().decode(JSONValue.self, from: notifyRespData)
        #expect(notifyResp.objectValue?["result"]?.objectValue?["isError"]?.boolValue == false)

        try await Task.sleep(for: .milliseconds(80))
        #expect(smc.recordedWrites().contains(.green))

        // 3. Call magsafe_led_pattern
        let patternReq = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"magsafe_led_pattern","arguments":{"steps":[{"color":"amber","duration_ms":250},{"color":"off","duration_ms":250}],"repeat":1,"policy":"replace","priority":"urgent"}}}"#.utf8)
        let patternRespData = try #require(mcpServer.handleLine(patternReq))
        let patternResp = try JSONDecoder().decode(JSONValue.self, from: patternRespData)
        #expect(patternResp.objectValue?["result"]?.objectValue?["isError"]?.boolValue == false)

        try await Task.sleep(for: .milliseconds(80))
        #expect(smc.recordedWrites().contains(.amber))

        // 4. Call magsafe_led_reset
        let resetReq = Data(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"magsafe_led_reset","arguments":{}}}"#.utf8)
        let resetRespData = try #require(mcpServer.handleLine(resetReq))
        let resetResp = try JSONDecoder().decode(JSONValue.self, from: resetRespData)
        #expect(resetResp.objectValue?["result"]?.objectValue?["isError"]?.boolValue == false)
        #expect(smc.recordedWrites().last == .systemControl)
    }
}
