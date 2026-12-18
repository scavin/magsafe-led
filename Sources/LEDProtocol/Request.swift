import Foundation

public enum TaskPriority: String, Sendable, Codable, CaseIterable, Comparable {
    case low
    case normal
    case high
    case urgent

    public var rank: Int {
        switch self {
        case .low: return 0
        case .normal: return 1
        case .high: return 2
        case .urgent: return 3
        }
    }

    public static func < (lhs: TaskPriority, rhs: TaskPriority) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum SchedulePolicy: String, Sendable, Codable, CaseIterable, Equatable {
    case enqueue
    case replace
    case coalesce
}

public enum IPCCommand: String, Sendable, Codable, Equatable {
    case probe
    case status
    case led
    case blink
    case pattern
    case queue
    case stop
    case reset
}

public struct IPCRequestPayload: Sendable, Codable, Equatable {
    // Shared scheduling options
    public let priority: TaskPriority?
    public let policy: SchedulePolicy?
    public let dedupeKey: String?

    // `led` options
    public let mode: LEDColor?
    public let durationMs: Int?
    public let persist: Bool?

    // `blink` options
    public let colors: [LEDColor]?
    public let intervalMs: Int?
    public let count: Int?

    // `pattern` options
    public let steps: [PatternStep]?
    public let `repeat`: Int?

    // `stop` options
    public let clearQueue: Bool?

    enum CodingKeys: String, CodingKey {
        case priority
        case policy
        case dedupeKey = "dedupe_key"
        case mode
        case durationMs = "duration_ms"
        case persist
        case colors
        case intervalMs = "interval_ms"
        case count
        case steps
        case `repeat`
        case clearQueue = "clear_queue"
    }

    public init(
        priority: TaskPriority? = nil,
        policy: SchedulePolicy? = nil,
        dedupeKey: String? = nil,
        mode: LEDColor? = nil,
        durationMs: Int? = nil,
        persist: Bool? = nil,
        colors: [LEDColor]? = nil,
        intervalMs: Int? = nil,
        count: Int? = nil,
        steps: [PatternStep]? = nil,
        repeatCount: Int? = nil,
        clearQueue: Bool? = nil
    ) {
        self.priority = priority
        self.policy = policy
        self.dedupeKey = dedupeKey
        self.mode = mode
        self.durationMs = durationMs
        self.persist = persist
        self.colors = colors
        self.intervalMs = intervalMs
        self.count = count
        self.steps = steps
        self.repeat = repeatCount
        self.clearQueue = clearQueue
    }
}

public struct IPCRequest: Sendable, Codable, Equatable {
    public let protocolVersion: Int
    public let requestId: String
    public let command: IPCCommand
    public let payload: IPCRequestPayload?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case requestId = "request_id"
        case command
        case payload
    }

    public init(
        protocolVersion: Int = ProtocolLimits.protocolVersion,
        requestId: String = UUID().uuidString,
        command: IPCCommand,
        payload: IPCRequestPayload? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.requestId = requestId
        self.command = command
        self.payload = payload
    }

    /// Validates all protocol fields and security bounds before scheduling.
    public func validate() throws {
        guard protocolVersion == ProtocolLimits.protocolVersion else {
            throw ProtocolValidationError.invalidArgument(
                "Unsupported protocol_version \(protocolVersion). Expected \(ProtocolLimits.protocolVersion)."
            )
        }
        guard !requestId.isEmpty && requestId.count <= ProtocolLimits.maxRequestIdLength else {
            throw ProtocolValidationError.invalidArgument(
                "request_id must be 1...\(ProtocolLimits.maxRequestIdLength) characters."
            )
        }

        if let dedupeKey = payload?.dedupeKey {
            guard !dedupeKey.isEmpty && dedupeKey.count <= ProtocolLimits.maxDedupeKeyLength else {
                throw ProtocolValidationError.invalidArgument(
                    "dedupe_key must be 1...\(ProtocolLimits.maxDedupeKeyLength) characters."
                )
            }
        }

        if payload?.policy == .coalesce && (payload?.dedupeKey == nil || payload?.dedupeKey?.isEmpty == true) {
            throw ProtocolValidationError.invalidArgument("policy 'coalesce' requires a non-empty dedupe_key.")
        }

        switch command {
        case .probe, .status, .queue, .stop, .reset:
            return

        case .led:
            guard let payload, payload.mode != nil else {
                throw ProtocolValidationError.invalidArgument("led command requires payload.mode (green, amber, or off).")
            }
            let isPersist = payload.persist ?? false
            if isPersist && payload.durationMs != nil {
                throw ProtocolValidationError.invalidArgument("duration_ms and persist=true are mutually exclusive.")
            }
            if !isPersist {
                let dur = payload.durationMs ?? ProtocolLimits.defaultDurationMs
                guard dur >= ProtocolLimits.minIntervalMs && dur <= ProtocolLimits.maxTemporaryDurationMs else {
                    throw ProtocolValidationError.invalidArgument(
                        "duration_ms must be between \(ProtocolLimits.minIntervalMs) and \(ProtocolLimits.maxTemporaryDurationMs)."
                    )
                }
            }

        case .blink:
            guard let payload, let colors = payload.colors, !colors.isEmpty else {
                throw ProtocolValidationError.invalidArgument("blink command requires non-empty payload.colors.")
            }
            guard colors.count <= 8 else {
                throw ProtocolValidationError.invalidArgument("blink colors must contain at most 8 entries.")
            }
            let interval = payload.intervalMs ?? ProtocolLimits.defaultIntervalMs
            guard interval >= ProtocolLimits.minIntervalMs && interval <= ProtocolLimits.maxIntervalMs else {
                throw ProtocolValidationError.invalidArgument(
                    "interval_ms must be between \(ProtocolLimits.minIntervalMs) and \(ProtocolLimits.maxIntervalMs)."
                )
            }

            let isPersist = payload.persist ?? false
            let specifiedModes = (isPersist ? 1 : 0) + (payload.count != nil ? 1 : 0) + (payload.durationMs != nil ? 1 : 0)
            guard specifiedModes <= 1 else {
                throw ProtocolValidationError.invalidArgument("count, duration_ms, and persist=true are mutually exclusive.")
            }

            if let count = payload.count {
                guard count >= 1 && count <= ProtocolLimits.maxBlinkCount else {
                    throw ProtocolValidationError.invalidArgument("count must be between 1 and \(ProtocolLimits.maxBlinkCount).")
                }
                let cycleLen = colors.count == 1 ? 2 : colors.count
                let totalSteps = count * cycleLen
                let (estimatedMs, overflow) = totalSteps.multipliedReportingOverflow(by: interval)
                guard !overflow && estimatedMs <= ProtocolLimits.maxTemporaryDurationMs else {
                    throw ProtocolValidationError.invalidArgument(
                        "Total blink duration exceeds maximum \(ProtocolLimits.maxTemporaryDurationMs)ms."
                    )
                }
            } else if let durationMs = payload.durationMs {
                guard durationMs >= ProtocolLimits.minIntervalMs && durationMs <= ProtocolLimits.maxTemporaryDurationMs else {
                    throw ProtocolValidationError.invalidArgument(
                        "duration_ms must be between \(ProtocolLimits.minIntervalMs) and \(ProtocolLimits.maxTemporaryDurationMs)."
                    )
                }
            }

        case .pattern:
            guard let payload, let steps = payload.steps, !steps.isEmpty else {
                throw ProtocolValidationError.invalidArgument("pattern command requires non-empty payload.steps.")
            }
            guard steps.count <= ProtocolLimits.maxPatternSteps else {
                throw ProtocolValidationError.invalidArgument(
                    "pattern steps cannot exceed \(ProtocolLimits.maxPatternSteps)."
                )
            }
            let repeatCount = payload.repeat ?? 1
            guard repeatCount >= 1 && repeatCount <= ProtocolLimits.maxPatternRepeat else {
                throw ProtocolValidationError.invalidArgument(
                    "repeat must be between 1 and \(ProtocolLimits.maxPatternRepeat)."
                )
            }

            var singleCycleMs = 0
            for step in steps {
                guard step.durationMs >= ProtocolLimits.minIntervalMs && step.durationMs <= ProtocolLimits.maxTemporaryDurationMs else {
                    throw ProtocolValidationError.invalidArgument(
                        "Each pattern step duration_ms must be between \(ProtocolLimits.minIntervalMs) and \(ProtocolLimits.maxTemporaryDurationMs)."
                    )
                }
                let (sum, overflow) = singleCycleMs.addingReportingOverflow(step.durationMs)
                guard !overflow && sum <= ProtocolLimits.maxTemporaryDurationMs else {
                    throw ProtocolValidationError.invalidArgument(
                        "Pattern total duration exceeds maximum \(ProtocolLimits.maxTemporaryDurationMs)ms."
                    )
                }
                singleCycleMs = sum
            }

            let (totalMs, overflow) = singleCycleMs.multipliedReportingOverflow(by: repeatCount)
            guard !overflow && totalMs <= ProtocolLimits.maxTemporaryDurationMs else {
                throw ProtocolValidationError.invalidArgument(
                    "Pattern total duration (\(totalMs)ms) exceeds maximum \(ProtocolLimits.maxTemporaryDurationMs)ms."
                )
            }
        }
    }
}
