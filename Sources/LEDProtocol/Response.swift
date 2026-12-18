import Foundation
import LEDCore

public enum IPCErrorCode: String, Sendable, Codable, Equatable {
    case internalError = "INTERNAL_ERROR"
    case smcError = "SMC_ERROR"
    case invalidArgument = "INVALID_ARGUMENT"
    case payloadTooLarge = "PAYLOAD_TOO_LARGE"
    case unauthorized = "UNAUTHORIZED"
    case helperUnavailable = "HELPER_UNAVAILABLE"
    case hardwareUnsupported = "HARDWARE_UNSUPPORTED"
    case noPower = "NO_POWER"
    case queueFull = "QUEUE_FULL"
    case rateLimited = "RATE_LIMITED"
    case conflict = "CONFLICT"

    public var cliExitCode: Int32 {
        switch self {
        case .internalError, .smcError:
            return 1
        case .invalidArgument, .payloadTooLarge:
            return 2
        case .unauthorized, .helperUnavailable:
            return 3
        case .hardwareUnsupported, .noPower:
            return 4
        case .queueFull, .rateLimited, .conflict:
            return 5
        }
    }
}

public struct IPCErrorBody: Sendable, Codable, Equatable {
    public let code: IPCErrorCode
    public let message: String

    public init(code: IPCErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

public struct TaskSummary: Sendable, Codable, Equatable {
    public let taskId: String
    public let kind: String
    public let description: String
    public let priority: TaskPriority
    public let dedupeKey: String?
    public let persist: Bool

    enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case kind
        case description
        case priority
        case dedupeKey = "dedupe_key"
        case persist
    }

    public init(
        taskId: String,
        kind: String,
        description: String,
        priority: TaskPriority,
        dedupeKey: String?,
        persist: Bool
    ) {
        self.taskId = taskId
        self.kind = kind
        self.description = description
        self.priority = priority
        self.dedupeKey = dedupeKey
        self.persist = persist
    }
}

public struct TaskAckData: Sendable, Codable, Equatable {
    public let taskId: String
    public let state: String
    public let queuePosition: Int
    public let coalesced: Bool

    enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case state
        case queuePosition = "queue_position"
        case coalesced
    }

    public init(taskId: String, state: String, queuePosition: Int, coalesced: Bool = false) {
        self.taskId = taskId
        self.state = state
        self.queuePosition = queuePosition
        self.coalesced = coalesced
    }
}

public struct HelperStatusData: Sendable, Codable, Equatable {
    public let helperVersion: String
    public let currentRawACLC: UInt8?
    public let currentModeName: String
    public let isControllingLED: Bool
    public let activeTask: TaskSummary?
    public let queueLength: Int
    public let powerConnected: Bool
    public let batteryPercent: Int?
    public let externalAbortCount: Int

    enum CodingKeys: String, CodingKey {
        case helperVersion = "helper_version"
        case currentRawACLC = "current_raw_aclc"
        case currentModeName = "current_mode_name"
        case isControllingLED = "is_controlling_led"
        case activeTask = "active_task"
        case queueLength = "queue_length"
        case powerConnected = "power_connected"
        case batteryPercent = "battery_percent"
        case externalAbortCount = "external_abort_count"
    }

    public init(
        helperVersion: String,
        currentRawACLC: UInt8?,
        currentModeName: String,
        isControllingLED: Bool,
        activeTask: TaskSummary?,
        queueLength: Int,
        powerConnected: Bool,
        batteryPercent: Int?,
        externalAbortCount: Int
    ) {
        self.helperVersion = helperVersion
        self.currentRawACLC = currentRawACLC
        self.currentModeName = currentModeName
        self.isControllingLED = isControllingLED
        self.activeTask = activeTask
        self.queueLength = queueLength
        self.powerConnected = powerConnected
        self.batteryPercent = batteryPercent
        self.externalAbortCount = externalAbortCount
    }
}

public struct QueueData: Sendable, Codable, Equatable {
    public let activeTask: TaskSummary?
    public let queuedTasks: [TaskSummary]

    enum CodingKeys: String, CodingKey {
        case activeTask = "active_task"
        case queuedTasks = "queued_tasks"
    }

    public init(activeTask: TaskSummary?, queuedTasks: [TaskSummary]) {
        self.activeTask = activeTask
        self.queuedTasks = queuedTasks
    }
}

public struct SimpleActionData: Sendable, Codable, Equatable {
    public let message: String
    public let clearedQueueCount: Int

    enum CodingKeys: String, CodingKey {
        case message
        case clearedQueueCount = "cleared_queue_count"
    }

    public init(message: String, clearedQueueCount: Int = 0) {
        self.message = message
        self.clearedQueueCount = clearedQueueCount
    }
}

public struct IPCResponseData: Sendable, Codable, Equatable {
    public let probe: HardwareProbeResult?
    public let status: HelperStatusData?
    public let queue: QueueData?
    public let task: TaskAckData?
    public let action: SimpleActionData?

    public init(
        probe: HardwareProbeResult? = nil,
        status: HelperStatusData? = nil,
        queue: QueueData? = nil,
        task: TaskAckData? = nil,
        action: SimpleActionData? = nil
    ) {
        self.probe = probe
        self.status = status
        self.queue = queue
        self.task = task
        self.action = action
    }
}

public struct IPCResponse: Sendable, Codable, Equatable {
    public let protocolVersion: Int
    public let requestId: String
    public let ok: Bool
    public let data: IPCResponseData?
    public let error: IPCErrorBody?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case requestId = "request_id"
        case ok
        case data
        case error
    }

    public static func success(requestId: String, data: IPCResponseData) -> IPCResponse {
        IPCResponse(
            protocolVersion: ProtocolLimits.protocolVersion,
            requestId: requestId,
            ok: true,
            data: data,
            error: nil
        )
    }

    public static func failure(requestId: String, code: IPCErrorCode, message: String) -> IPCResponse {
        IPCResponse(
            protocolVersion: ProtocolLimits.protocolVersion,
            requestId: requestId,
            ok: false,
            data: nil,
            error: IPCErrorBody(code: code, message: message)
        )
    }
}
