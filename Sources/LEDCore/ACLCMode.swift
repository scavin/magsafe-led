import Foundation

/// Whitelisted SMC `ACLC` values supported by Apple Silicon MagSafe 3 LEDs.
/// Restricting writes to this enum enforces compile-time protection against
/// writing arbitrary values to the SMC.
public enum ACLCMode: UInt8, Sendable, Codable, CaseIterable, Equatable {
    case systemControl     = 0x00
    case off               = 0x01
    case green             = 0x03
    case amber             = 0x04
    case amberBlinkSlow    = 0x06
    case amberBlinkFast    = 0x07
    case amberBlinkOnceOff = 0x25

    public var hexString: String {
        String(format: "0x%02x", rawValue)
    }

    public var name: String {
        switch self {
        case .systemControl: return "system"
        case .off: return "off"
        case .green: return "green"
        case .amber: return "amber"
        case .amberBlinkSlow: return "amber-blink-slow"
        case .amberBlinkFast: return "amber-blink-fast"
        case .amberBlinkOnceOff: return "amber-blink-once-off"
        }
    }

    /// Modes safe for software-driven solid or blink steps without mimicking
    /// hardware fault blinking patterns.
    public var isSafeSoftwareColor: Bool {
        switch self {
        case .off, .green, .amber:
            return true
        case .systemControl, .amberBlinkSlow, .amberBlinkFast, .amberBlinkOnceOff:
            return false
        }
    }

    /// Parse a two-digit hex string (with or without `0x` prefix) strictly against the whitelist.
    public init?(hexString: String) {
        let cleaned = hexString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "0x", with: "")
        guard let value = UInt8(cleaned, radix: 16),
              let mode = ACLCMode(rawValue: value) else {
            return nil
        }
        self = mode
    }
}
