import Foundation
import Testing
@testable import LEDProtocol

@Suite("LEDProtocol Tests")
struct LEDProtocolTests {
    @Test("DurationParser parses valid ms, s, m values and rejects invalid input")
    func durationParser() throws {
        #expect(try DurationParser.parseMilliseconds("250ms") == 250)
        #expect(try DurationParser.parseMilliseconds("5s") == 5_000)
        #expect(try DurationParser.parseMilliseconds("1m") == 60_000)

        #expect(throws: ProtocolValidationError.self) { _ = try DurationParser.parseMilliseconds("") }
        #expect(throws: ProtocolValidationError.self) { _ = try DurationParser.parseMilliseconds("0s") }
        #expect(throws: ProtocolValidationError.self) { _ = try DurationParser.parseMilliseconds("-5s") }
        #expect(throws: ProtocolValidationError.self) { _ = try DurationParser.parseMilliseconds("5h") }
        #expect(throws: ProtocolValidationError.self) { _ = try DurationParser.parseMilliseconds("abc") }
    }

    @Test("PatternParser parses valid sequences and rejects invalid colors or sub-250ms steps")
    func patternParser() throws {
        let steps = try PatternParser.parse("green:500ms, amber:1s, off:250ms")
        #expect(steps == [
            PatternStep(color: .green, durationMs: 500),
            PatternStep(color: .amber, durationMs: 1_000),
            PatternStep(color: .off, durationMs: 250)
        ])

        #expect(throws: ProtocolValidationError.self) { _ = try PatternParser.parse("") }
        #expect(throws: ProtocolValidationError.self) { _ = try PatternParser.parse("blue:500ms") }
        #expect(throws: ProtocolValidationError.self) { _ = try PatternParser.parse("green:100ms") }
        #expect(throws: ProtocolValidationError.self) { _ = try PatternParser.parse("green:500ms,invalid") }
    }

    @Test("Request validation enforces duration, blink, pattern, and coalesce constraints")
    func requestValidation() throws {
        // Valid LED temporary & persist
        try IPCRequest(command: .led, payload: IPCRequestPayload(mode: .green, durationMs: 5_000)).validate()
        try IPCRequest(command: .led, payload: IPCRequestPayload(mode: .amber, persist: true)).validate()

        // Invalid: both durationMs and persist
        #expect(throws: ProtocolValidationError.self) {
            try IPCRequest(command: .led, payload: IPCRequestPayload(mode: .green, durationMs: 5_000, persist: true)).validate()
        }

        // Invalid: duration exceeds 60s
        #expect(throws: ProtocolValidationError.self) {
            try IPCRequest(command: .led, payload: IPCRequestPayload(mode: .green, durationMs: 65_000)).validate()
        }

        // Valid blink persist (used by LEDDemo)
        try IPCRequest(
            command: .blink,
            payload: IPCRequestPayload(policy: .replace, persist: true, colors: [.green, .amber], intervalMs: 500)
        ).validate()

        // Invalid: blink interval < 250ms
        #expect(throws: ProtocolValidationError.self) {
            try IPCRequest(command: .blink, payload: IPCRequestPayload(colors: [.green], intervalMs: 100, count: 3)).validate()
        }

        // Invalid: pattern steps * repeat exceeds 60s
        #expect(throws: ProtocolValidationError.self) {
            try IPCRequest(
                command: .pattern,
                payload: IPCRequestPayload(
                    steps: [PatternStep(color: .green, durationMs: 10_000)],
                    repeatCount: 7
                )
            ).validate()
        }

        // Invalid: coalesce without dedupe_key
        #expect(throws: ProtocolValidationError.self) {
            try IPCRequest(
                command: .led,
                payload: IPCRequestPayload(policy: .coalesce, mode: .green, durationMs: 1_000)
            ).validate()
        }
    }

    @Test("IPCRequest and IPCResponse roundtrip through JSON cleanly")
    func jsonRoundTrip() throws {
        let req = IPCRequest(
            requestId: "req-42",
            command: .blink,
            payload: IPCRequestPayload(
                priority: .high,
                policy: .coalesce,
                dedupeKey: "build-status",
                colors: [.green, .amber],
                intervalMs: 500,
                count: 3
            )
        )
        let data = try JSONEncoder().encode(req)
        let decoded = try JSONDecoder().decode(IPCRequest.self, from: data)
        #expect(decoded == req)

        let resp = IPCResponse.success(
            requestId: "req-42",
            data: IPCResponseData(task: TaskAckData(taskId: "t-1", state: "running", queuePosition: 0))
        )
        let respData = try JSONEncoder().encode(resp)
        let decodedResp = try JSONDecoder().decode(IPCResponse.self, from: respData)
        #expect(decodedResp == resp)
    }
}
