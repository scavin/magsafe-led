import CSMCBridge
import Foundation
import IOKit

/// Clean-room IOKit / AppleSMC client strictly scoped to the `ACLC` key.
public final class AppleSMCClient: SMCLEDTransport, @unchecked Sendable {
    private static let smcResultSuccess: UInt8 = 0x00
    private static let smcResultKeyNotFound: UInt8 = 0x84
    private static let smcResultNotWritable: UInt8 = 0x85

    private let lock = NSLock()
    private var connection: io_connect_t = 0

    public init() throws {
        guard let matching = IOServiceMatching("AppleSMC") else {
            throw SMCError.serviceNotFound
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else {
            throw SMCError.serviceNotFound
        }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == KERN_SUCCESS else {
            if kr == kIOReturnNotPrivileged {
                throw SMCError.permissionDenied
            }
            throw SMCError.openFailed(kernReturn: kr)
        }
        self.connection = conn
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    public func getACLCKeyInfo() throws -> ACLCKeyInfo {
        lock.lock()
        defer { lock.unlock() }
        return try fetchACLCKeyInfoLocked()
    }

    public func readACLC() throws -> UInt8 {
        lock.lock()
        defer { lock.unlock() }

        let keyInfo = try fetchACLCKeyInfoLocked()
        guard keyInfo.dataSize == 1 else {
            throw SMCError.unexpectedKeySize(keyInfo.dataSize)
        }

        var input = SMCKeyData_t()
        input.key = SMC_KEY_ACLC
        input.keyInfo.dataSize = keyInfo.dataSize
        input.data8 = UInt8(SMC_CMD_READ_BYTES)

        let output = try callSMCLocked(input)
        return output.bytes.0
    }

    public func writeACLC(_ mode: ACLCMode) throws {
        lock.lock()
        defer { lock.unlock() }

        let keyInfo = try fetchACLCKeyInfoLocked()
        guard keyInfo.dataSize == 1 else {
            throw SMCError.unexpectedKeySize(keyInfo.dataSize)
        }

        var input = SMCKeyData_t()
        input.key = SMC_KEY_ACLC
        input.keyInfo.dataSize = keyInfo.dataSize
        input.data8 = UInt8(SMC_CMD_WRITE_BYTES)
        input.bytes.0 = mode.rawValue

        _ = try callSMCLocked(input)
    }

    private func fetchACLCKeyInfoLocked() throws -> ACLCKeyInfo {
        var input = SMCKeyData_t()
        input.key = SMC_KEY_ACLC
        input.data8 = UInt8(SMC_CMD_READ_KEYINFO)

        let output = try callSMCLocked(input)
        return ACLCKeyInfo(
            dataSize: output.keyInfo.dataSize,
            dataType: Self.decodeFourCC(output.keyInfo.dataType),
            dataAttributes: output.keyInfo.dataAttributes
        )
    }

    private func callSMCLocked(_ input: SMCKeyData_t) throws -> SMCKeyData_t {
        guard connection != 0 else {
            throw SMCError.serviceNotFound
        }

        var inputCopy = input
        var output = SMCKeyData_t()
        let inputSize = MemoryLayout<SMCKeyData_t>.stride
        var outputSize = MemoryLayout<SMCKeyData_t>.stride

        let kr = IOConnectCallStructMethod(
            connection,
            SMC_SELECTOR_HANDLE_YPC_EVENT,
            &inputCopy,
            inputSize,
            &output,
            &outputSize
        )

        if kr == kIOReturnNotPrivileged {
            throw SMCError.permissionDenied
        }
        guard kr == KERN_SUCCESS else {
            throw SMCError.callFailed(kernReturn: kr)
        }

        switch output.result {
        case Self.smcResultSuccess:
            return output
        case Self.smcResultKeyNotFound:
            throw SMCError.keyNotFound
        case Self.smcResultNotWritable:
            throw SMCError.permissionDenied
        default:
            throw SMCError.smcResultError(code: output.result)
        }
    }

    private static func decodeFourCC(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? String(format: "0x%08x", value)
    }
}
