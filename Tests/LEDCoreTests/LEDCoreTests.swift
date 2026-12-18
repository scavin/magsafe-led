import Foundation
import Testing
@testable import LEDCore

@Suite("LEDCore PoC Unit Tests")
struct LEDCoreTests {
    @Test("ACLCMode whitelist parses only valid hex values")
    func aclcModeWhitelist() {
        #expect(ACLCMode(hexString: "00") == .systemControl)
        #expect(ACLCMode(hexString: "0x01") == .off)
        #expect(ACLCMode(hexString: "03") == .green)
        #expect(ACLCMode(hexString: "04") == .amber)
        #expect(ACLCMode(hexString: "06") == .amberBlinkSlow)
        #expect(ACLCMode(hexString: "07") == .amberBlinkFast)
        #expect(ACLCMode(hexString: "25") == .amberBlinkOnceOff)

        // Disallowed raw bytes must be rejected
        #expect(ACLCMode(hexString: "02") == nil)
        #expect(ACLCMode(hexString: "05") == nil)
        #expect(ACLCMode(hexString: "ff") == nil)
        #expect(ACLCMode(hexString: "zz") == nil)
    }

    @Test("Safe software colors exclude hardware fault blink modes")
    func safeSoftwareColors() {
        #expect(ACLCMode.green.isSafeSoftwareColor)
        #expect(ACLCMode.amber.isSafeSoftwareColor)
        #expect(ACLCMode.off.isSafeSoftwareColor)
        #expect(!ACLCMode.systemControl.isSafeSoftwareColor)
        #expect(!ACLCMode.amberBlinkSlow.isSafeSoftwareColor)
        #expect(!ACLCMode.amberBlinkFast.isSafeSoftwareColor)
        #expect(!ACLCMode.amberBlinkOnceOff.isSafeSoftwareColor)
    }

    @Test("setTemporary writes requested mode and restores systemControl on completion")
    func setTemporaryRestoresSystemControl() async throws {
        let mock = MockSMCTransport()
        let controller = DirectLEDController(transport: mock)

        try await controller.setTemporary(mode: .green, durationMs: 250)

        let writes = mock.recordedWrites()
        #expect(writes == [.green, .systemControl])
        #expect(try mock.readACLC() == ACLCMode.systemControl.rawValue)
    }

    @Test("setTemporary rejects out-of-range duration")
    func setTemporaryDurationBounds() async {
        let mock = MockSMCTransport()
        let controller = DirectLEDController(transport: mock)

        await #expect(throws: SMCError.self) {
            try await controller.setTemporary(mode: .green, durationMs: 100)
        }
        await #expect(throws: SMCError.self) {
            try await controller.setTemporary(mode: .green, durationMs: 70_000)
        }
        #expect(mock.recordedWrites().isEmpty)
    }

    @Test("blink alternates green and amber for exact count and restores systemControl")
    func blinkAlternateCount() async throws {
        let mock = MockSMCTransport()
        let controller = DirectLEDController(transport: mock)

        let summary = try await controller.blink(
            colors: [.green, .amber],
            intervalMs: 250,
            count: 2,
            detectExternalChange: false
        )

        #expect(summary.stepsExecuted == 4)
        #expect(!summary.abortedByExternalChange)
        #expect(mock.recordedWrites() == [.green, .amber, .green, .amber, .systemControl])
    }

    @Test("blink aborts cleanly when external ACLC modification is detected")
    func blinkDetectsExternalModification() async throws {
        let mock = MockSMCTransport()
        mock.injectExternalOverride(afterWrites: 2, value: ACLCMode.off.rawValue)
        let controller = DirectLEDController(transport: mock)

        let summary = try await controller.blink(
            colors: [.green, .amber],
            intervalMs: 250,
            count: 4,
            detectExternalChange: true
        )

        #expect(summary.abortedByExternalChange)
        #expect(summary.externalObservedRawValue == ACLCMode.off.rawValue)
        #expect(summary.stepsExecuted == 2)
        #expect(mock.recordedWrites().last == .systemControl)
    }

    @Test("blink rejects interval below 250ms and unsafe hardware blink modes")
    func blinkValidation() async {
        let mock = MockSMCTransport()
        let controller = DirectLEDController(transport: mock)

        await #expect(throws: SMCError.self) {
            _ = try await controller.blink(colors: [.green], intervalMs: 100, count: 2)
        }
        await #expect(throws: SMCError.self) {
            _ = try await controller.blink(colors: [.amberBlinkFast], intervalMs: 500, count: 2)
        }
        await #expect(throws: SMCError.self) {
            _ = try await controller.blink(colors: [.green], intervalMs: 500, count: 2, durationMs: 2000)
        }
        #expect(mock.recordedWrites().isEmpty)
    }

    @Test("probeSystem reports mock key info and current ACLC state")
    func probeSystemWithMock() {
        let mock = MockSMCTransport(initialValue: ACLCMode.amber.rawValue)
        let fakePower = PowerStatus(
            isConnectedToAC: true,
            powerSourceState: "AC Power",
            batteryPercent: 80,
            isCharging: true,
            adapterName: "Mock MagSafe",
            adapterDescription: "pd charger",
            adapterFamilyCode: 0x0000,
            adapterWatts: 67,
            adapterDetailsRaw: ["Watts": "67"]
        )

        let result = DirectLEDController.probeSystem(
            transportFactory: { mock },
            powerStatusProvider: { fakePower }
        )

        #expect(result.smcServiceAvailable)
        #expect(result.aclcSupported)
        #expect(result.aclcReadable)
        #expect(result.currentRawACLC == ACLCMode.amber.rawValue)
        #expect(result.currentModeName == "amber")
        #expect(result.aclcKeyInfo?.dataSize == 1)
        #expect(result.aclcKeyInfo?.dataType == "ui8")
    }
}
