import Foundation
import Testing
@testable import LEDCore
@testable import LEDHelperCore
@testable import LEDProtocol

final class SchedulerMockSMC: SMCLEDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var currentValue: UInt8 = 0x00
    private var writes: [ACLCMode] = []
    private var externalOverride: (afterWrites: Int, value: UInt8)?

    func recordedWrites() -> [ACLCMode] {
        lock.lock()
        defer { lock.unlock() }
        return writes
    }

    func injectExternalOverride(afterWrites: Int, value: UInt8) {
        lock.lock()
        defer { lock.unlock() }
        externalOverride = (afterWrites, value)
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
        if let override = externalOverride, writes.count == override.afterWrites {
            currentValue = override.value
        }
    }
}

private func connectedPowerStatus() -> PowerStatus {
    PowerStatus(
        isConnectedToAC: true,
        powerSourceState: "AC Power",
        batteryPercent: 85,
        isCharging: false,
        adapterName: "Mock MagSafe 3",
        adapterDescription: "pd charger",
        adapterFamilyCode: 0xe000400a,
        adapterWatts: 65,
        adapterDetailsRaw: [:]
    )
}

private func disconnectedPowerStatus() -> PowerStatus {
    PowerStatus(
        isConnectedToAC: false,
        powerSourceState: "Battery Power",
        batteryPercent: 85,
        isCharging: false,
        adapterName: nil,
        adapterDescription: nil,
        adapterFamilyCode: nil,
        adapterWatts: nil,
        adapterDetailsRaw: [:]
    )
}

@Suite("TaskScheduler Tests")
struct SchedulerTests {
    @Test("Executes solid LED task and automatically restores system control")
    func solidAutoRestores() async throws {
        let smc = SchedulerMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: connectedPowerStatus)

        let resp = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(mode: .green, durationMs: 250)
        ))
        #expect(resp.ok)
        #expect(resp.data?.task?.state == "running")

        try await Task.sleep(for: .milliseconds(450))
        #expect(smc.recordedWrites() == [.green, .systemControl])
    }

    @Test("Rejects LED requests when external power is disconnected")
    func rejectsWhenNoPower() async {
        let smc = SchedulerMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: disconnectedPowerStatus)

        let resp = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(mode: .green, durationMs: 500)
        ))
        #expect(!resp.ok)
        #expect(resp.error?.code == .noPower)
        #expect(smc.recordedWrites().isEmpty)
    }

    @Test("High-priority task immediately preempts lower-priority active task")
    func highPriorityPreemptsLow() async throws {
        let smc = SchedulerMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: connectedPowerStatus)

        let lowResp = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(priority: .low, mode: .amber, durationMs: 5_000)
        ))
        #expect(lowResp.ok)
        try await Task.sleep(for: .milliseconds(50))

        let urgentResp = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(priority: .urgent, mode: .green, durationMs: 250)
        ))
        #expect(urgentResp.ok)
        #expect(urgentResp.data?.task?.state == "running")

        try await Task.sleep(for: .milliseconds(450))
        let writes = smc.recordedWrites()
        #expect(writes.first == .amber)
        #expect(writes.contains(.green))
        #expect(writes.last == .systemControl)
    }

    @Test("Replace policy immediately switches active same-priority persist states (Demo Switch workflow)")
    func replacePolicyForDemoSwitch() async throws {
        let smc = SchedulerMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: connectedPowerStatus)

        let r1 = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(policy: .replace, mode: .green, persist: true)
        ))
        #expect(r1.ok)
        try await Task.sleep(for: .milliseconds(60))

        let r2 = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(policy: .replace, mode: .amber, persist: true)
        ))
        #expect(r2.ok)
        #expect(r2.data?.task?.state == "running")
        try await Task.sleep(for: .milliseconds(60))

        let r3 = await scheduler.handle(IPCRequest(command: .reset))
        #expect(r3.ok)

        let writes = smc.recordedWrites()
        #expect(writes == [.green, .amber, .systemControl])
    }

    @Test("Coalesce policy deduplicates queued tasks with the same dedupe_key")
    func coalesceDeduplicatesQueuedTasks() async {
        let smc = SchedulerMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: connectedPowerStatus)

        _ = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(mode: .green, durationMs: 5_000)
        ))
        let q1 = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(policy: .coalesce, dedupeKey: "mail", mode: .amber, durationMs: 1_000)
        ))
        let q2 = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(policy: .coalesce, dedupeKey: "mail", mode: .off, durationMs: 2_000)
        ))

        #expect(q1.ok && q2.ok)
        #expect(q2.data?.task?.coalesced == true)
        #expect(q1.data?.task?.taskId == q2.data?.task?.taskId)

        let queueResp = await scheduler.handle(IPCRequest(command: .queue))
        #expect(queueResp.data?.queue?.queuedTasks.count == 1)
        #expect(queueResp.data?.queue?.queuedTasks.first?.description == "off (2000ms)")

        await scheduler.shutdown()
    }

    @Test("Queue enforces maximum capacity of 32")
    func queueCapacityLimit() async {
        let smc = SchedulerMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: connectedPowerStatus)

        // 1 active task
        _ = await scheduler.handle(IPCRequest(command: .led, payload: IPCRequestPayload(mode: .green, durationMs: 5_000)))
        // 32 queued tasks
        for i in 0..<ProtocolLimits.maxQueueLength {
            let r = await scheduler.handle(IPCRequest(
                requestId: "q-\(i)",
                command: .led,
                payload: IPCRequestPayload(mode: .amber, durationMs: 500)
            ))
            #expect(r.ok)
        }
        // 33rd queued task must fail with QUEUE_FULL
        let overflow = await scheduler.handle(IPCRequest(
            requestId: "overflow",
            command: .led,
            payload: IPCRequestPayload(mode: .amber, durationMs: 500)
        ))
        #expect(!overflow.ok)
        #expect(overflow.error?.code == .queueFull)

        await scheduler.shutdown()
    }

    @Test("Detects external ACLC modification during blink and aborts without overwriting")
    func detectsExternalChangeDuringBlink() async throws {
        let smc = SchedulerMockSMC()
        // After the first blink write (green), simulate external software setting LED to off (0x01)
        smc.injectExternalOverride(afterWrites: 1, value: ACLCMode.off.rawValue)
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: connectedPowerStatus)

        let resp = await scheduler.handle(IPCRequest(
            command: .blink,
            payload: IPCRequestPayload(colors: [.green, .amber], intervalMs: 250, count: 4)
        ))
        #expect(resp.ok)

        try await Task.sleep(for: .milliseconds(450))
        let status = await scheduler.handle(IPCRequest(command: .status))
        #expect(status.data?.status?.externalAbortCount == 1)
        #expect(status.data?.status?.isControllingLED == false)
        // Must NOT overwrite back to 0x00 after external controller took over
        #expect(smc.recordedWrites() == [.green])
    }

    @Test("Sleep and power disconnect events cancel active work and restore system control")
    func sleepAndDisconnectRestoreSystemControl() async throws {
        let smc = SchedulerMockSMC()
        let scheduler = TaskScheduler(transport: smc, powerStatusProvider: connectedPowerStatus)

        _ = await scheduler.handle(IPCRequest(
            command: .led,
            payload: IPCRequestPayload(mode: .green, persist: true)
        ))
        try await Task.sleep(for: .milliseconds(50))

        await scheduler.handlePowerEvent(.systemWillSleep)

        let status = await scheduler.handle(IPCRequest(command: .status))
        #expect(status.data?.status?.isControllingLED == false)
        #expect(smc.recordedWrites().last == .systemControl)
    }
}
