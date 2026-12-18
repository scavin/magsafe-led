import Foundation
import LEDCore
import LEDProtocol

/// Zero-dependency stdio JSON-RPC 2.0 MCP Server for controlling the MagSafe 3 LED
/// via the local privileged helper IPC socket.
public struct MCPServer: Sendable {
    public static let serverName = "magsafe-led-mcp"
    public static let serverVersion = "0.3.0"
    public static let supportedProtocolVersions: [String] = ["2025-03-26", "2024-11-05"]
    public static let defaultProtocolVersion = "2024-11-05"

    private let ipcSender: @Sendable (IPCRequest) throws -> IPCResponse

    public init(ipcClient: IPCClient = IPCClient()) {
        self.ipcSender = { req in try ipcClient.send(req) }
    }

    public init(ipcSender: @escaping @Sendable (IPCRequest) throws -> IPCResponse) {
        self.ipcSender = ipcSender
    }

    /// Processes a single JSON-RPC 2.0 NDJSON line. Returns `nil` for notifications (no `id`).
    public func handleLine(_ lineData: Data) -> Data? {
        guard !lineData.isEmpty else { return nil }

        let decoded: JSONValue
        do {
            decoded = try JSONDecoder().decode(JSONValue.self, from: lineData)
        } catch {
            return encodeJSON(jsonRPCError(id: .null, code: -32700, message: "Parse error: \(error.localizedDescription)"))
        }

        guard let obj = decoded.objectValue else {
            return encodeJSON(jsonRPCError(id: .null, code: -32600, message: "Invalid Request: expected JSON object."))
        }

        let id = obj["id"] // nil for notifications
        guard obj["jsonrpc"]?.stringValue == "2.0",
              let method = obj["method"]?.stringValue, !method.isEmpty else {
            return encodeJSON(jsonRPCError(id: id ?? .null, code: -32600, message: "Invalid Request: missing jsonrpc='2.0' or method."))
        }

        // Notifications must not receive a JSON-RPC response.
        if id == nil || method.hasPrefix("notifications/") {
            return nil
        }
        let reqID = id ?? .null
        let params = obj["params"]?.objectValue ?? [:]

        switch method {
        case "initialize":
            return encodeJSON(handleInitialize(id: reqID, params: params))
        case "ping":
            return encodeJSON(jsonRPCResult(id: reqID, result: .object([:])))
        case "tools/list":
            return encodeJSON(jsonRPCResult(id: reqID, result: .object(["tools": .array(Self.toolDefinitions())])))
        case "tools/call":
            return encodeJSON(handleToolsCall(id: reqID, params: params))
        default:
            return encodeJSON(jsonRPCError(id: reqID, code: -32601, message: "Method not found: \(method)"))
        }
    }

    // MARK: - MCP Method Handlers

    private func handleInitialize(id: JSONValue, params: [String: JSONValue]) -> JSONValue {
        let requestedVersion = params["protocolVersion"]?.stringValue
        let negotiatedVersion: String
        if let requestedVersion, Self.supportedProtocolVersions.contains(requestedVersion) {
            negotiatedVersion = requestedVersion
        } else {
            negotiatedVersion = Self.defaultProtocolVersion
        }

        let result: JSONValue = .object([
            "protocolVersion": .string(negotiatedVersion),
            "capabilities": .object([
                "tools": .object([:])
            ]),
            "serverInfo": .object([
                "name": .string(Self.serverName),
                "version": .string(Self.serverVersion)
            ]),
            "instructions": .string(
                "Control the MacBook MagSafe 3 charging cable LED as a physical notification light. " +
                "Prefer `magsafe_led_notify` for semantic agent events (task_done, needs_attention, error, working). " +
                "All temporary overrides automatically restore macOS system control upon completion."
            )
        ])
        return jsonRPCResult(id: id, result: result)
    }

    private func handleToolsCall(id: JSONValue, params: [String: JSONValue]) -> JSONValue {
        guard let toolName = params["name"]?.stringValue, !toolName.isEmpty else {
            return jsonRPCError(id: id, code: -32602, message: "Invalid params: missing tool 'name'.")
        }
        let arguments = params["arguments"]?.objectValue ?? [:]

        let ipcRequest: IPCRequest
        do {
            ipcRequest = try buildIPCRequest(toolName: toolName, arguments: arguments)
            try ipcRequest.validate()
        } catch {
            return jsonRPCResult(
                id: id,
                result: toolResult(text: "Invalid arguments: \(error.localizedDescription)", isError: true)
            )
        }

        do {
            let ipcResponse = try ipcSender(ipcRequest)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonText = (try? encoder.encode(ipcResponse)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return jsonRPCResult(
                id: id,
                result: toolResult(text: jsonText, isError: !ipcResponse.ok)
            )
        } catch {
            return jsonRPCResult(
                id: id,
                result: toolResult(text: "Helper IPC error: \(error.localizedDescription)", isError: true)
            )
        }
    }

    private func buildIPCRequest(toolName: String, arguments: [String: JSONValue]) throws -> IPCRequest {
        let priority = try parsePriority(arguments["priority"])
        let policy = try parsePolicy(arguments["policy"])
        let dedupeKey = arguments["dedupe_key"]?.stringValue

        switch toolName {
        case "magsafe_led_status":
            return IPCRequest(command: .status)

        case "magsafe_led_notify":
            guard let event = arguments["event"]?.stringValue?.lowercased() else {
                throw ProtocolValidationError.invalidArgument("Missing required argument 'event' (task_done, needs_attention, error, working).")
            }
            switch event {
            case "task_done":
                return IPCRequest(
                    command: .blink,
                    payload: IPCRequestPayload(
                        priority: priority ?? .normal,
                        policy: policy ?? .enqueue,
                        dedupeKey: dedupeKey ?? "mcp-task-done",
                        colors: [.green, .amber],
                        intervalMs: 400,
                        count: 10
                    )
                )
            case "needs_attention":
                return IPCRequest(
                    command: .blink,
                    payload: IPCRequestPayload(
                        priority: priority ?? .high,
                        policy: policy ?? .coalesce,
                        dedupeKey: dedupeKey ?? "mcp-needs-attention",
                        durationMs: 5_000,
                        colors: [.green, .amber],
                        intervalMs: 500
                    )
                )
            case "error":
                return IPCRequest(
                    command: .blink,
                    payload: IPCRequestPayload(
                        priority: priority ?? .high,
                        policy: policy ?? .enqueue,
                        dedupeKey: dedupeKey ?? "mcp-error",
                        colors: [.amber],
                        intervalMs: 350,
                        count: 4
                    )
                )
            case "working":
                return IPCRequest(
                    command: .led,
                    payload: IPCRequestPayload(
                        priority: priority ?? .low,
                        policy: policy ?? .coalesce,
                        dedupeKey: dedupeKey ?? "mcp-working",
                        mode: .green,
                        durationMs: 2_000
                    )
                )
            default:
                throw ProtocolValidationError.invalidArgument(
                    "Unknown event '\(event)'. Allowed: task_done, needs_attention, error, working."
                )
            }

        case "magsafe_led_set":
            guard let colorStr = arguments["color"]?.stringValue?.lowercased(),
                  let color = LEDColor(rawValue: colorStr) else {
                throw ProtocolValidationError.invalidArgument("Missing or invalid 'color' (green, amber, off).")
            }
            let persist = arguments["persist"]?.boolValue ?? false
            let durationMs = arguments["duration_ms"]?.intValue
            return IPCRequest(
                command: .led,
                payload: IPCRequestPayload(
                    priority: priority,
                    policy: policy,
                    dedupeKey: dedupeKey,
                    mode: color,
                    durationMs: durationMs,
                    persist: persist ? true : nil
                )
            )

        case "magsafe_led_blink":
            guard let rawColors = arguments["colors"]?.arrayValue, !rawColors.isEmpty else {
                throw ProtocolValidationError.invalidArgument("Missing non-empty 'colors' array (green, amber, off).")
            }
            let colors: [LEDColor] = try rawColors.map { item in
                guard let s = item.stringValue?.lowercased(), let c = LEDColor(rawValue: s) else {
                    throw ProtocolValidationError.invalidArgument("Invalid color in 'colors'. Allowed: green, amber, off.")
                }
                return c
            }
            let intervalMs = arguments["interval_ms"]?.intValue
            let count = arguments["count"]?.intValue
            let durationMs = arguments["duration_ms"]?.intValue
            let persist = arguments["persist"]?.boolValue ?? false
            return IPCRequest(
                command: .blink,
                payload: IPCRequestPayload(
                    priority: priority,
                    policy: policy,
                    dedupeKey: dedupeKey,
                    durationMs: durationMs,
                    persist: persist ? true : nil,
                    colors: colors,
                    intervalMs: intervalMs,
                    count: count
                )
            )

        case "magsafe_led_pattern":
            guard let rawSteps = arguments["steps"]?.arrayValue, !rawSteps.isEmpty else {
                throw ProtocolValidationError.invalidArgument("Missing non-empty 'steps' array.")
            }
            let steps: [PatternStep] = try rawSteps.map { item in
                guard let obj = item.objectValue,
                      let colorStr = obj["color"]?.stringValue?.lowercased(),
                      let color = LEDColor(rawValue: colorStr),
                      let dur = obj["duration_ms"]?.intValue else {
                    throw ProtocolValidationError.invalidArgument("Each step requires {color: green|amber|off, duration_ms: int >= 250}.")
                }
                return PatternStep(color: color, durationMs: dur)
            }
            let repeatCount = arguments["repeat"]?.intValue
            return IPCRequest(
                command: .pattern,
                payload: IPCRequestPayload(
                    priority: priority,
                    policy: policy,
                    dedupeKey: dedupeKey,
                    steps: steps,
                    repeatCount: repeatCount
                )
            )

        case "magsafe_led_stop":
            let clearQueue = arguments["clear_queue"]?.boolValue ?? false
            return IPCRequest(command: .stop, payload: IPCRequestPayload(clearQueue: clearQueue))

        case "magsafe_led_reset":
            return IPCRequest(command: .reset)

        default:
            throw ProtocolValidationError.invalidArgument("Unknown tool '\(toolName)'.")
        }
    }

    private func parsePriority(_ val: JSONValue?) throws -> TaskPriority? {
        guard let val, val != .null else { return nil }
        guard let s = val.stringValue?.lowercased(), let p = TaskPriority(rawValue: s) else {
            throw ProtocolValidationError.invalidArgument("Invalid 'priority'. Allowed: low, normal, high, urgent.")
        }
        return p
    }

    private func parsePolicy(_ val: JSONValue?) throws -> SchedulePolicy? {
        guard let val, val != .null else { return nil }
        guard let s = val.stringValue?.lowercased(), let p = SchedulePolicy(rawValue: s) else {
            throw ProtocolValidationError.invalidArgument("Invalid 'policy'. Allowed: enqueue, replace, coalesce.")
        }
        return p
    }

    // MARK: - Tool Definitions

    public static func toolDefinitions() -> [JSONValue] {
        let colorEnum: JSONValue = .array([.string("green"), .string("amber"), .string("off")])
        let priorityProp: JSONValue = .object([
            "type": .string("string"),
            "enum": .array([.string("low"), .string("normal"), .string("high"), .string("urgent")]),
            "description": .string("Task scheduling priority (default: normal).")
        ])
        let policyProp: JSONValue = .object([
            "type": .string("string"),
            "enum": .array([.string("enqueue"), .string("replace"), .string("coalesce")]),
            "description": .string("Queueing behavior (default: enqueue).")
        ])
        let dedupeProp: JSONValue = .object([
            "type": .string("string"),
            "description": .string("Optional deduplication key (required when policy is coalesce).")
        ])

        return [
            .object([
                "name": .string("magsafe_led_status"),
                "description": .string("Query current MagSafe 3 LED mode, active task, queue length, AC power connection, and battery level."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([:])
                ])
            ]),
            .object([
                "name": .string("magsafe_led_notify"),
                "description": .string("Trigger a semantic physical LED notification on the MacBook MagSafe 3 cable: task_done (green/amber alternate blink 10x), needs_attention (green/amber alternate blink 5s), error (amber blink 4x), working (brief green pulse 2s)."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "event": .object([
                            "type": .string("string"),
                            "enum": .array([.string("task_done"), .string("needs_attention"), .string("error"), .string("working")]),
                            "description": .string("Semantic notification preset.")
                        ]),
                        "priority": priorityProp,
                        "policy": policyProp,
                        "dedupe_key": dedupeProp
                    ]),
                    "required": .array([.string("event")])
                ])
            ]),
            .object([
                "name": .string("magsafe_led_set"),
                "description": .string("Set the MagSafe 3 LED to solid green, amber, or off for a temporary duration (default 5000ms, max 60000ms), then automatically restore macOS control."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "color": .object([
                            "type": .string("string"),
                            "enum": colorEnum,
                            "description": .string("LED color: green, amber, or off.")
                        ]),
                        "duration_ms": .object([
                            "type": .string("integer"),
                            "minimum": .int(ProtocolLimits.minIntervalMs),
                            "maximum": .int(ProtocolLimits.maxTemporaryDurationMs),
                            "description": .string("Duration in milliseconds (250-60000, default 5000).")
                        ]),
                        "persist": .object([
                            "type": .string("boolean"),
                            "description": .string("Keep LED state until stopped/reset (mutually exclusive with duration_ms; 1h safety fuse).")
                        ]),
                        "priority": priorityProp,
                        "policy": policyProp,
                        "dedupe_key": dedupeProp
                    ]),
                    "required": .array([.string("color")])
                ])
            ]),
            .object([
                "name": .string("magsafe_led_blink"),
                "description": .string("Blink the MagSafe 3 LED with one or more alternating colors (green, amber, off), then automatically restore macOS control."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "colors": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("string"), "enum": colorEnum]),
                            "minItems": .int(1),
                            "maxItems": .int(8),
                            "description": .string("Colors to cycle through, e.g. [\"green\", \"amber\"].")
                        ]),
                        "interval_ms": .object([
                            "type": .string("integer"),
                            "minimum": .int(ProtocolLimits.minIntervalMs),
                            "maximum": .int(ProtocolLimits.maxIntervalMs),
                            "description": .string("Interval per step in ms (250-10000, default 500).")
                        ]),
                        "count": .object([
                            "type": .string("integer"),
                            "minimum": .int(1),
                            "maximum": .int(ProtocolLimits.maxBlinkCount),
                            "description": .string("Number of blink cycles (mutually exclusive with duration_ms/persist).")
                        ]),
                        "duration_ms": .object([
                            "type": .string("integer"),
                            "minimum": .int(ProtocolLimits.minIntervalMs),
                            "maximum": .int(ProtocolLimits.maxTemporaryDurationMs),
                            "description": .string("Total blink duration in ms (mutually exclusive with count/persist).")
                        ]),
                        "persist": .object([
                            "type": .string("boolean"),
                            "description": .string("Blink until stopped/reset (1h safety fuse).")
                        ]),
                        "priority": priorityProp,
                        "policy": policyProp,
                        "dedupe_key": dedupeProp
                    ]),
                    "required": .array([.string("colors")])
                ])
            ]),
            .object([
                "name": .string("magsafe_led_pattern"),
                "description": .string("Play a custom timed sequence of MagSafe 3 LED colors, then automatically restore macOS control."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "steps": .object([
                            "type": .string("array"),
                            "minItems": .int(1),
                            "maxItems": .int(ProtocolLimits.maxPatternSteps),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "color": .object(["type": .string("string"), "enum": colorEnum]),
                                    "duration_ms": .object([
                                        "type": .string("integer"),
                                        "minimum": .int(ProtocolLimits.minIntervalMs),
                                        "maximum": .int(ProtocolLimits.maxTemporaryDurationMs)
                                    ])
                                ]),
                                "required": .array([.string("color"), .string("duration_ms")])
                            ])
                        ]),
                        "repeat": .object([
                            "type": .string("integer"),
                            "minimum": .int(1),
                            "maximum": .int(ProtocolLimits.maxPatternRepeat),
                            "description": .string("Number of times to repeat the sequence (default 1).")
                        ]),
                        "priority": priorityProp,
                        "policy": policyProp,
                        "dedupe_key": dedupeProp
                    ]),
                    "required": .array([.string("steps")])
                ])
            ]),
            .object([
                "name": .string("magsafe_led_stop"),
                "description": .string("Stop the active custom MagSafe LED task and optionally clear queued tasks."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "clear_queue": .object([
                            "type": .string("boolean"),
                            "description": .string("Also discard all queued tasks (default: false).")
                        ])
                    ])
                ])
            ]),
            .object([
                "name": .string("magsafe_led_reset"),
                "description": .string("Immediately cancel all custom LED tasks, clear the queue, and hand MagSafe LED control back to macOS."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([:])
                ])
            ])
        ]
    }

    // MARK: - JSON-RPC Helpers

    private func toolResult(text: String, isError: Bool) -> JSONValue {
        .object([
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text)
                ])
            ]),
            "isError": .bool(isError)
        ])
    }

    private func jsonRPCResult(id: JSONValue, result: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ])
    }

    private func jsonRPCError(id: JSONValue, code: Int, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(code),
                "message": .string(message)
            ])
        ])
    }

    private func encodeJSON(_ value: JSONValue) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(value)
    }
}
