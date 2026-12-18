import Foundation
import LEDCore
import LEDProtocol

public enum ScheduledTaskSpec: Sendable, Equatable {
    case solid(color: LEDColor, durationMs: Int, persist: Bool)
    case blink(colors: [LEDColor], intervalMs: Int, count: Int?, durationMs: Int?, persist: Bool)
    case pattern(steps: [PatternStep], repeatCount: Int)

    public var kind: String {
        switch self {
        case .solid: return "led"
        case .blink: return "blink"
        case .pattern: return "pattern"
        }
    }

    public var isPersist: Bool {
        switch self {
        case .solid(_, _, let persist): return persist
        case .blink(_, _, _, _, let persist): return persist
        case .pattern: return false
        }
    }

    public var summaryDescription: String {
        switch self {
        case .solid(let color, let durationMs, let persist):
            return persist ? "\(color.rawValue) (persist)" : "\(color.rawValue) (\(durationMs)ms)"
        case .blink(let colors, let intervalMs, let count, let durationMs, let persist):
            let cs = colors.map(\.rawValue).joined(separator: "/")
            if persist {
                return "blink \(cs) @\(intervalMs)ms (persist)"
            } else if let count {
                return "blink \(cs) @\(intervalMs)ms x\(count)"
            } else {
                return "blink \(cs) @\(intervalMs)ms (\(durationMs ?? ProtocolLimits.defaultDurationMs)ms)"
            }
        case .pattern(let steps, let repeatCount):
            return "pattern \(steps.count) steps x\(repeatCount)"
        }
    }
}

public struct ScheduledTask: Sendable, Equatable {
    public let taskId: String
    public let sequence: UInt64
    public let spec: ScheduledTaskSpec
    public let priority: TaskPriority
    public let dedupeKey: String?

    public func toSummary() -> TaskSummary {
        TaskSummary(
            taskId: taskId,
            kind: spec.kind,
            description: spec.summaryDescription,
            priority: priority,
            dedupeKey: dedupeKey,
            persist: spec.isPersist
        )
    }
}

/// Serialized actor controlling all SMC LED writes, queueing, preemption, external-change detection, and recovery.
public actor TaskScheduler {
    public static let helperVersion = "0.3.0"

    private struct ActiveExecution {
        let executionId: UUID
        let task: ScheduledTask
        let runner: Task<Void, Never>
    }

    private let transport: any SMCLEDTransport
    private let powerStatusProvider: @Sendable () -> PowerStatus
    private let requireACPower: Bool
    private let persistFuseDurationMs: Int

    private var activeExecution: ActiveExecution?
    private var queuedTasks: [ScheduledTask] = []
    private var nextSequence: UInt64 = 1
    private var lastWrittenMode: ACLCMode?
    private var externalAbortCount: Int = 0

    public init(
        transport: any SMCLEDTransport,
        powerStatusProvider: @escaping @Sendable () -> PowerStatus = { PowerMonitor.currentPowerStatus() },
        requireACPower: Bool = true,
        persistFuseDurationMs: Int = ProtocolLimits.maxPersistDurationMs
    ) {
        self.transport = transport
        self.powerStatusProvider = powerStatusProvider
        self.requireACPower = requireACPower
        self.persistFuseDurationMs = persistFuseDurationMs
    }

    public func handle(_ request: IPCRequest) async -> IPCResponse {
        do {
            try request.validate()
        } catch {
            return .failure(requestId: request.requestId, code: .invalidArgument, message: error.localizedDescription)
        }

        switch request.command {
        case .probe:
            let probe = DirectLEDController.probeSystem(
                transportFactory: { [transport] in transport },
                powerStatusProvider: powerStatusProvider
            )
            return .success(requestId: request.requestId, data: IPCResponseData(probe: probe))

        case .status:
            let status = buildStatus()
            return .success(requestId: request.requestId, data: IPCResponseData(status: status))

        case .queue:
            let data = QueueData(
                activeTask: activeExecution?.task.toSummary(),
                queuedTasks: queuedTasks.map { $0.toSummary() }
            )
            return .success(requestId: request.requestId, data: IPCResponseData(queue: data))

        case .stop:
            let clearQueue = request.payload?.clearQueue ?? false
            let cleared = stopActive(clearQueue: clearQueue)
            return .success(
                requestId: request.requestId,
                data: IPCResponseData(action: SimpleActionData(message: "Stopped active task.", clearedQueueCount: cleared))
            )

        case .reset:
            let cleared = resetAll()
            return .success(
                requestId: request.requestId,
                data: IPCResponseData(action: SimpleActionData(message: "Restored system control.", clearedQueueCount: cleared))
            )

        case .led, .blink, .pattern:
            if requireACPower && !powerStatusProvider().isConnectedToAC {
                return .failure(
                    requestId: request.requestId,
                    code: .noPower,
                    message: "External power is disconnected; MagSafe LED cannot be controlled."
                )
            }
            guard let spec = buildSpec(from: request) else {
                return .failure(requestId: request.requestId, code: .invalidArgument, message: "Invalid task payload.")
            }
            let priority = request.payload?.priority ?? .normal
            let policy = request.payload?.policy ?? .enqueue
            let dedupeKey = request.payload?.dedupeKey
            return submit(requestId: request.requestId, spec: spec, priority: priority, policy: policy, dedupeKey: dedupeKey)
        }
    }

    /// Cancels active work and restores system control upon sleep or power disconnect.
    public func handlePowerEvent(_ event: SystemPowerEvent) {
        switch event {
        case .systemWillSleep, .powerDisconnected:
            _ = resetAll()
        case .systemDidWake, .powerConnected:
            // Remain under macOS control on wake/reconnect.
            break
        }
    }

    /// Cleanly cancels everything and writes `ACLC = 0x00` during daemon shutdown.
    public func shutdown() {
        _ = resetAll()
    }

    // MARK: - Scheduling Internals

    private func buildSpec(from request: IPCRequest) -> ScheduledTaskSpec? {
        guard let payload = request.payload else { return nil }
        switch request.command {
        case .led:
            guard let mode = payload.mode else { return nil }
            let persist = payload.persist ?? false
            let durationMs = persist ? persistFuseDurationMs : (payload.durationMs ?? ProtocolLimits.defaultDurationMs)
            return .solid(color: mode, durationMs: durationMs, persist: persist)

        case .blink:
            guard let colors = payload.colors, !colors.isEmpty else { return nil }
            let intervalMs = payload.intervalMs ?? ProtocolLimits.defaultIntervalMs
            let persist = payload.persist ?? false
            if persist {
                return .blink(colors: colors, intervalMs: intervalMs, count: nil, durationMs: persistFuseDurationMs, persist: true)
            } else if let count = payload.count {
                return .blink(colors: colors, intervalMs: intervalMs, count: count, durationMs: nil, persist: false)
            } else if let durationMs = payload.durationMs {
                return .blink(colors: colors, intervalMs: intervalMs, count: nil, durationMs: durationMs, persist: false)
            } else {
                return .blink(colors: colors, intervalMs: intervalMs, count: ProtocolLimits.defaultBlinkCount, durationMs: nil, persist: false)
            }

        case .pattern:
            guard let steps = payload.steps, !steps.isEmpty else { return nil }
            let repeatCount = payload.repeat ?? 1
            return .pattern(steps: steps, repeatCount: repeatCount)

        default:
            return nil
        }
    }

    private func submit(
        requestId: String,
        spec: ScheduledTaskSpec,
        priority: TaskPriority,
        policy: SchedulePolicy,
        dedupeKey: String?
    ) -> IPCResponse {
        // Handle coalesce policy first: update matching queued task in place.
        if policy == .coalesce, let dedupeKey {
            if let existingIdx = queuedTasks.firstIndex(where: { $0.dedupeKey == dedupeKey }) {
                let existing = queuedTasks[existingIdx]
                let updated = ScheduledTask(
                    taskId: existing.taskId,
                    sequence: existing.sequence,
                    spec: spec,
                    priority: max(existing.priority, priority),
                    dedupeKey: dedupeKey
                )
                queuedTasks[existingIdx] = updated
                sortQueue()
                let pos = (queuedTasks.firstIndex(where: { $0.taskId == updated.taskId }) ?? existingIdx) + 1
                return .success(
                    requestId: requestId,
                    data: IPCResponseData(task: TaskAckData(taskId: updated.taskId, state: "queued", queuePosition: pos, coalesced: true))
                )
            }
            if let active = activeExecution, active.task.dedupeKey == dedupeKey {
                let task = makeTask(spec: spec, priority: priority, dedupeKey: dedupeKey)
                cancelActiveExecutionOnly()
                start(task: task)
                return .success(
                    requestId: requestId,
                    data: IPCResponseData(task: TaskAckData(taskId: task.taskId, state: "running", queuePosition: 0, coalesced: true))
                )
            }
        }

        let task = makeTask(spec: spec, priority: priority, dedupeKey: dedupeKey)

        guard let active = activeExecution else {
            start(task: task)
            return .success(
                requestId: requestId,
                data: IPCResponseData(task: TaskAckData(taskId: task.taskId, state: "running", queuePosition: 0))
            )
        }

        // Preemption check: strictly higher priority, OR `replace` with equal-or-higher priority.
        let shouldPreempt = (task.priority > active.task.priority)
            || (policy == .replace && task.priority >= active.task.priority)

        if shouldPreempt {
            cancelActiveExecutionOnly()
            start(task: task)
            return .success(
                requestId: requestId,
                data: IPCResponseData(task: TaskAckData(taskId: task.taskId, state: "running", queuePosition: 0))
            )
        }

        // Queue task
        guard queuedTasks.count < ProtocolLimits.maxQueueLength else {
            return .failure(
                requestId: requestId,
                code: .queueFull,
                message: "Task queue is full (maximum \(ProtocolLimits.maxQueueLength))."
            )
        }

        queuedTasks.append(task)
        sortQueue()
        let pos = (queuedTasks.firstIndex(where: { $0.taskId == task.taskId }) ?? (queuedTasks.count - 1)) + 1
        return .success(
            requestId: requestId,
            data: IPCResponseData(task: TaskAckData(taskId: task.taskId, state: "queued", queuePosition: pos))
        )
    }

    private func makeTask(spec: ScheduledTaskSpec, priority: TaskPriority, dedupeKey: String?) -> ScheduledTask {
        let seq = nextSequence
        nextSequence += 1
        return ScheduledTask(
            taskId: "t-\(seq)",
            sequence: seq,
            spec: spec,
            priority: priority,
            dedupeKey: dedupeKey
        )
    }

    private func sortQueue() {
        queuedTasks.sort { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            return lhs.sequence < rhs.sequence
        }
    }

    private func cancelActiveExecutionOnly() {
        activeExecution?.runner.cancel()
        activeExecution = nil
    }

    private func stopActive(clearQueue: Bool) -> Int {
        cancelActiveExecutionOnly()
        var cleared = 0
        if clearQueue {
            cleared = queuedTasks.count
            queuedTasks.removeAll()
        }
        if queuedTasks.isEmpty {
            restoreSystemControl()
        } else {
            let next = queuedTasks.removeFirst()
            start(task: next)
        }
        return cleared
    }

    private func resetAll() -> Int {
        cancelActiveExecutionOnly()
        let cleared = queuedTasks.count
        queuedTasks.removeAll()
        restoreSystemControl()
        return cleared
    }

    private func restoreSystemControl() {
        try? transport.writeACLC(.systemControl)
        lastWrittenMode = nil
    }

    private func start(task: ScheduledTask) {
        let executionId = UUID()
        let runner = Task { [weak self] in
            guard let self else { return }
            let abortedExternally = await self.executeTask(task, executionId: executionId)
            await self.finishExecution(executionId: executionId, abortedExternally: abortedExternally)
        }
        activeExecution = ActiveExecution(executionId: executionId, task: task, runner: runner)
    }

    private func isStillActive(_ executionId: UUID) -> Bool {
        activeExecution?.executionId == executionId && !Task.isCancelled
    }

    private func writeStep(_ mode: ACLCMode, executionId: UUID, checkExternalBeforeWrite: Bool) -> (ok: Bool, externalAbort: Bool) {
        guard isStillActive(executionId) else {
            return (false, false)
        }

        if checkExternalBeforeWrite, let expected = lastWrittenMode {
            if let observed = try? transport.readACLC(), observed != expected.rawValue {
                externalAbortCount += 1
                lastWrittenMode = nil
                return (false, true)
            }
        }

        do {
            try transport.writeACLC(mode)
            lastWrittenMode = mode
            return (true, false)
        } catch {
            return (false, false)
        }
    }

    private func executeTask(_ task: ScheduledTask, executionId: UUID) async -> Bool {
        switch task.spec {
        case .solid(let color, let durationMs, _):
            let result = writeStep(color.aclcMode, executionId: executionId, checkExternalBeforeWrite: false)
            guard result.ok else { return result.externalAbort }
            try? await Task.sleep(for: .milliseconds(durationMs))
            return false

        case .blink(let colors, let intervalMs, let count, let durationMs, _):
            let sequence: [LEDColor] = colors.count == 1 ? [colors[0], .off] : colors
            let targetSteps = count.map { $0 * sequence.count }
            let clock = ContinuousClock()
            let startTime = clock.now
            var stepIndex = 0

            while isStillActive(executionId) {
                if let targetSteps, stepIndex >= targetSteps {
                    break
                }
                if let durationMs {
                    if startTime.duration(to: clock.now) >= .milliseconds(durationMs) {
                        break
                    }
                }

                let color = sequence[stepIndex % sequence.count]
                let writeResult = writeStep(
                    color.aclcMode,
                    executionId: executionId,
                    checkExternalBeforeWrite: stepIndex > 0
                )
                if writeResult.externalAbort {
                    return true
                }
                guard writeResult.ok else {
                    return false
                }
                stepIndex += 1

                let sleepMs: Int
                if let durationMs {
                    let elapsedMs = Self.durationToMs(startTime.duration(to: clock.now))
                    let remaining = durationMs - elapsedMs
                    if remaining <= 0 { break }
                    sleepMs = min(intervalMs, remaining)
                } else {
                    sleepMs = intervalMs
                }

                do {
                    try await Task.sleep(for: .milliseconds(sleepMs))
                } catch {
                    break
                }
            }
            return false

        case .pattern(let steps, let repeatCount):
            var isFirstWrite = true
            for _ in 0..<repeatCount {
                for step in steps {
                    guard isStillActive(executionId) else { return false }
                    let writeResult = writeStep(
                        step.color.aclcMode,
                        executionId: executionId,
                        checkExternalBeforeWrite: !isFirstWrite
                    )
                    if writeResult.externalAbort {
                        return true
                    }
                    guard writeResult.ok else {
                        return false
                    }
                    isFirstWrite = false

                    do {
                        try await Task.sleep(for: .milliseconds(step.durationMs))
                    } catch {
                        return false
                    }
                }
            }
            return false
        }
    }

    private func finishExecution(executionId: UUID, abortedExternally: Bool) {
        guard activeExecution?.executionId == executionId else {
            return
        }
        activeExecution = nil

        if abortedExternally {
            // Respect external controller; do not overwrite ACLC back to 0x00.
            return
        }

        if !queuedTasks.isEmpty {
            let next = queuedTasks.removeFirst()
            start(task: next)
        } else {
            restoreSystemControl()
        }
    }

    private func buildStatus() -> HelperStatusData {
        let rawACLC = try? transport.readACLC()
        let modeName: String
        if let rawACLC {
            modeName = ACLCMode(rawValue: rawACLC)?.name ?? String(format: "unknown(0x%02x)", rawACLC)
        } else {
            modeName = "unavailable"
        }
        let power = powerStatusProvider()
        return HelperStatusData(
            helperVersion: Self.helperVersion,
            currentRawACLC: rawACLC,
            currentModeName: modeName,
            isControllingLED: activeExecution != nil,
            activeTask: activeExecution?.task.toSummary(),
            queueLength: queuedTasks.count,
            powerConnected: power.isConnectedToAC,
            batteryPercent: power.batteryPercent,
            externalAbortCount: externalAbortCount
        )
    }

    private static func durationToMs(_ duration: Duration) -> Int {
        let (sec, atto) = duration.components
        return Int(sec) * 1000 + Int(atto / 1_000_000_000_000_000)
    }
}
