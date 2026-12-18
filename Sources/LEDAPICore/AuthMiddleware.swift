import Foundation

/// Security checks for local HTTP API:
/// - Host header validation (DNS rebinding defense)
/// - Constant-time Bearer Token comparison
public enum AuthMiddleware {
    public static func isAllowedHost(_ hostHeader: String?, port: UInt16) -> Bool {
        guard let raw = hostHeader?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return false
        }
        let allowed: Set<String> = [
            "127.0.0.1",
            "127.0.0.1:\(port)",
            "localhost",
            "localhost:\(port)"
        ]
        return allowed.contains(raw)
    }

    public static func isAuthorizedBearer(authorizationHeader: String?, expectedToken: String) -> Bool {
        guard let raw = authorizationHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expectedToken.isEmpty else {
            return false
        }
        let parts = raw.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else {
            return false
        }
        let presented = String(parts[1])
        return constantTimeEquals(presented, expectedToken)
    }

    /// Constant-time UTF-8 comparison to mitigate timing side-channels.
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let maxLen = max(a.count, b.count)
        var diff: UInt8 = (a.count == b.count) ? 0 : 1
        for i in 0..<maxLen {
            let ca = i < a.count ? a[i] : 0
            let cb = i < b.count ? b[i] : 0
            diff |= (ca ^ cb)
        }
        return diff == 0
    }
}
