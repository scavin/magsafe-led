import Foundation

public struct ACLCKeyInfo: Sendable, Codable, Equatable {
    public let dataSize: UInt32
    public let dataType: String
    public let dataAttributes: UInt8

    enum CodingKeys: String, CodingKey {
        case dataSize = "data_size"
        case dataType = "data_type"
        case dataAttributes = "data_attributes"
    }

    public init(dataSize: UInt32, dataType: String, dataAttributes: UInt8) {
        self.dataSize = dataSize
        self.dataType = dataType
        self.dataAttributes = dataAttributes
    }
}

public struct PowerStatus: Sendable, Codable, Equatable {
    public let isConnectedToAC: Bool
    public let powerSourceState: String
    public let batteryPercent: Int?
    public let isCharging: Bool?
    public let adapterName: String?
    public let adapterDescription: String?
    public let adapterFamilyCode: Int?
    public let adapterWatts: Int?
    public let adapterDetailsRaw: [String: String]

    enum CodingKeys: String, CodingKey {
        case isConnectedToAC = "is_connected_to_ac"
        case powerSourceState = "power_source_state"
        case batteryPercent = "battery_percent"
        case isCharging = "is_charging"
        case adapterName = "adapter_name"
        case adapterDescription = "adapter_description"
        case adapterFamilyCode = "adapter_family_code"
        case adapterWatts = "adapter_watts"
        case adapterDetailsRaw = "adapter_details_raw"
    }

    public init(
        isConnectedToAC: Bool,
        powerSourceState: String,
        batteryPercent: Int?,
        isCharging: Bool?,
        adapterName: String?,
        adapterDescription: String?,
        adapterFamilyCode: Int?,
        adapterWatts: Int?,
        adapterDetailsRaw: [String: String]
    ) {
        self.isConnectedToAC = isConnectedToAC
        self.powerSourceState = powerSourceState
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.adapterName = adapterName
        self.adapterDescription = adapterDescription
        self.adapterFamilyCode = adapterFamilyCode
        self.adapterWatts = adapterWatts
        self.adapterDetailsRaw = adapterDetailsRaw
    }
}

public struct HardwareProbeResult: Sendable, Codable, Equatable {
    public let architecture: String
    public let isAppleSilicon: Bool
    public let macOSVersion: String
    public let isRoot: Bool
    public let smcServiceAvailable: Bool
    public let aclcSupported: Bool
    public let aclcKeyInfo: ACLCKeyInfo?
    public let aclcReadable: Bool
    public let currentRawACLC: UInt8?
    public let currentModeName: String?
    public let readError: String?
    public let powerStatus: PowerStatus

    enum CodingKeys: String, CodingKey {
        case architecture
        case isAppleSilicon = "is_apple_silicon"
        case macOSVersion = "macos_version"
        case isRoot = "is_root"
        case smcServiceAvailable = "smc_service_available"
        case aclcSupported = "aclc_supported"
        case aclcKeyInfo = "aclc_key_info"
        case aclcReadable = "aclc_readable"
        case currentRawACLC = "current_raw_aclc"
        case currentModeName = "current_mode_name"
        case readError = "read_error"
        case powerStatus = "power_status"
    }

    public init(
        architecture: String,
        isAppleSilicon: Bool,
        macOSVersion: String,
        isRoot: Bool,
        smcServiceAvailable: Bool,
        aclcSupported: Bool,
        aclcKeyInfo: ACLCKeyInfo?,
        aclcReadable: Bool,
        currentRawACLC: UInt8?,
        currentModeName: String?,
        readError: String?,
        powerStatus: PowerStatus
    ) {
        self.architecture = architecture
        self.isAppleSilicon = isAppleSilicon
        self.macOSVersion = macOSVersion
        self.isRoot = isRoot
        self.smcServiceAvailable = smcServiceAvailable
        self.aclcSupported = aclcSupported
        self.aclcKeyInfo = aclcKeyInfo
        self.aclcReadable = aclcReadable
        self.currentRawACLC = currentRawACLC
        self.currentModeName = currentModeName
        self.readError = readError
        self.powerStatus = powerStatus
    }
}

public enum SMCError: Error, LocalizedError, Equatable, Sendable {
    case serviceNotFound
    case openFailed(kernReturn: Int32)
    case callFailed(kernReturn: Int32)
    case smcResultError(code: UInt8)
    case keyNotFound
    case unexpectedKeySize(UInt32)
    case permissionDenied
    case lockConflict(String)
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case .serviceNotFound:
            return "AppleSMC IOKit service not found."
        case .openFailed(let kr):
            return String(format: "Failed to open AppleSMC user client (kern_return=0x%08x).", UInt32(bitPattern: kr))
        case .callFailed(let kr):
            return String(format: "IOConnectCallStructMethod failed (kern_return=0x%08x).", UInt32(bitPattern: kr))
        case .smcResultError(let code):
            return String(format: "AppleSMC returned error code 0x%02x.", code)
        case .keyNotFound:
            return "SMC key 'ACLC' is not supported on this device."
        case .unexpectedKeySize(let size):
            return "Unexpected SMC 'ACLC' data size: \(size) bytes (expected 1)."
        case .permissionDenied:
            return "Permission denied writing to AppleSMC. Run with sudo for --direct mode."
        case .lockConflict(let message):
            return message
        case .invalidArgument(let message):
            return message
        }
    }
}

/// Minimal SMC transport abstraction restricted exclusively to `ACLC`.
public protocol SMCLEDTransport: Sendable {
    func getACLCKeyInfo() throws -> ACLCKeyInfo
    func readACLC() throws -> UInt8
    func writeACLC(_ mode: ACLCMode) throws
}
