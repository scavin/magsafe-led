import Foundation
import LEDCore

final class MockSMCTransport: SMCLEDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var currentValue: UInt8 = 0x00
    private var writeHistory: [ACLCMode] = []
    private var keyInfo: ACLCKeyInfo
    private var readError: Error?
    private var writeError: Error?
    private var externalOverrideAfterWrites: (count: Int, injectedValue: UInt8)?

    init(
        initialValue: UInt8 = 0x00,
        keyInfo: ACLCKeyInfo = ACLCKeyInfo(dataSize: 1, dataType: "ui8", dataAttributes: 0xD0)
    ) {
        self.currentValue = initialValue
        self.keyInfo = keyInfo
    }

    func setReadError(_ error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        readError = error
    }

    func setWriteError(_ error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        writeError = error
    }

    func injectExternalOverride(afterWrites count: Int, value: UInt8) {
        lock.lock()
        defer { lock.unlock() }
        externalOverrideAfterWrites = (count, value)
    }

    func recordedWrites() -> [ACLCMode] {
        lock.lock()
        defer { lock.unlock() }
        return writeHistory
    }

    func getACLCKeyInfo() throws -> ACLCKeyInfo {
        lock.lock()
        defer { lock.unlock() }
        return keyInfo
    }

    func readACLC() throws -> UInt8 {
        lock.lock()
        defer { lock.unlock() }
        if let readError {
            throw readError
        }
        return currentValue
    }

    func writeACLC(_ mode: ACLCMode) throws {
        lock.lock()
        defer { lock.unlock() }
        if let writeError {
            throw writeError
        }
        writeHistory.append(mode)
        currentValue = mode.rawValue
        if let override = externalOverrideAfterWrites, writeHistory.count == override.count {
            currentValue = override.injectedValue
        }
    }
}
