import Foundation

/// Global security limits, protocol constants, and standard filesystem paths.
public enum ProtocolLimits {
    public static let protocolVersion: Int = 1

    // Filesystem paths
    public static let runtimeDirectory = "/var/run/magsafe-led"
    public static let socketPath = "/var/run/magsafe-led/magsafe-led.sock"
    public static let configDirectory = "/Library/Application Support/magsafe-led"
    public static let configFilePath = "/Library/Application Support/magsafe-led/config.json"
    public static let helperInstallPath = "/Library/PrivilegedHelperTools/magsafe-led-helper"
    public static let cliInstallPath = "/usr/local/bin/magsafe-led"
    public static let launchDaemonLabel = "com.appinn.magsafe-led"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.appinn.magsafe-led.plist"

    // IPC & transport limits
    public static let maxMessageBytes = 16 * 1024
    public static let socketTimeoutSeconds: Int = 2
    public static let maxConcurrentConnections = 32

    // Rate limiting (per UID token bucket)
    public static let rateLimitBurst: Double = 10.0
    public static let rateLimitRefillPerSecond: Double = 2.0

    // Task scheduling limits
    public static let minIntervalMs = 250
    public static let maxIntervalMs = 10_000
    public static let defaultIntervalMs = 500
    public static let defaultDurationMs = 5_000
    public static let maxTemporaryDurationMs = 60_000
    public static let maxPersistDurationMs = 3_600_000 // 1 hour safety fuse
    public static let defaultBlinkCount = 3
    public static let maxBlinkCount = 60
    public static let maxPatternSteps = 64
    public static let maxPatternRepeat = 20
    public static let maxQueueLength = 32
    public static let maxDedupeKeyLength = 128
    public static let maxRequestIdLength = 128
}
