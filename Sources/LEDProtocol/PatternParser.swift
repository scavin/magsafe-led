import Foundation
import LEDCore

/// Production-safe LED colors (strictly excludes firmware-quirky `0x25` and hardware fault blink codes).
public enum LEDColor: String, Sendable, Codable, CaseIterable, Equatable {
    case green
    case amber
    case off

    public var aclcMode: ACLCMode {
        switch self {
        case .green: return .green
        case .amber: return .amber
        case .off: return .off
        }
    }
}

public struct PatternStep: Sendable, Codable, Equatable {
    public let color: LEDColor
    public let durationMs: Int

    enum CodingKeys: String, CodingKey {
        case color
        case durationMs = "duration_ms"
    }

    public init(color: LEDColor, durationMs: Int) {
        self.color = color
        self.durationMs = durationMs
    }
}

public enum ProtocolValidationError: Error, LocalizedError, Equatable, Sendable {
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArgument(let msg):
            return msg
        }
    }
}

public enum DurationParser {
    /// Parse strings such as `250ms`, `500ms`, `5s`, `1m` into milliseconds.
    public static func parseMilliseconds(_ input: String) throws -> Int {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            throw ProtocolValidationError.invalidArgument("Duration must not be empty.")
        }

        let multiplier: Int
        let numberPart: Substring

        if trimmed.hasSuffix("ms") {
            multiplier = 1
            numberPart = trimmed.dropLast(2)
        } else if trimmed.hasSuffix("s") {
            multiplier = 1_000
            numberPart = trimmed.dropLast(1)
        } else if trimmed.hasSuffix("m") {
            multiplier = 60_000
            numberPart = trimmed.dropLast(1)
        } else {
            throw ProtocolValidationError.invalidArgument("Invalid duration '\(input)'. Use suffixes like 250ms, 5s, or 1m.")
        }

        guard !numberPart.isEmpty,
              numberPart.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(numberPart),
              value > 0 else {
            throw ProtocolValidationError.invalidArgument("Invalid duration value '\(input)'. Must be a positive integer.")
        }

        let (result, overflow) = value.multipliedReportingOverflow(by: multiplier)
        guard !overflow else {
            throw ProtocolValidationError.invalidArgument("Duration '\(input)' overflows supported range.")
        }
        return result
    }
}

public enum PatternParser {
    /// Parse patterns like `"green:500ms,amber:500ms,off:250ms"`.
    public static func parse(_ expression: String) throws -> [PatternStep] {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ProtocolValidationError.invalidArgument("Pattern must not be empty.")
        }

        let rawParts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
        guard rawParts.count <= ProtocolLimits.maxPatternSteps else {
            throw ProtocolValidationError.invalidArgument(
                "Pattern exceeds maximum of \(ProtocolLimits.maxPatternSteps) steps."
            )
        }

        var steps: [PatternStep] = []
        steps.reserveCapacity(rawParts.count)

        for rawPart in rawParts {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens = part.split(separator: ":", omittingEmptySubsequences: false)
            guard tokens.count == 2 else {
                throw ProtocolValidationError.invalidArgument(
                    "Invalid pattern step '\(part)'. Expected '<color>:<duration>' such as 'green:500ms'."
                )
            }

            let colorRaw = tokens[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let color = LEDColor(rawValue: colorRaw) else {
                throw ProtocolValidationError.invalidArgument(
                    "Invalid color '\(colorRaw)' in pattern. Allowed colors: green, amber, off."
                )
            }

            let durationMs = try DurationParser.parseMilliseconds(String(tokens[1]))
            guard durationMs >= ProtocolLimits.minIntervalMs && durationMs <= ProtocolLimits.maxTemporaryDurationMs else {
                throw ProtocolValidationError.invalidArgument(
                    "Pattern step duration \(durationMs)ms must be between \(ProtocolLimits.minIntervalMs)ms and \(ProtocolLimits.maxTemporaryDurationMs)ms."
                )
            }

            steps.append(PatternStep(color: color, durationMs: durationMs))
        }

        return steps
    }
}
