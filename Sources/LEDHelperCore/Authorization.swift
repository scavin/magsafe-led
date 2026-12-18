import Darwin
import Foundation
import LEDProtocol

public struct HelperConfig: Sendable, Codable, Equatable {
    public let allowedUIDs: [UInt32]

    enum CodingKeys: String, CodingKey {
        case allowedUIDs = "allowed_uids"
    }

    public init(allowedUIDs: [UInt32]) {
        self.allowedUIDs = allowedUIDs
    }
}

public enum AuthorizationError: Error, LocalizedError, Equatable, Sendable {
    case insecurePath(String)
    case configReadFailed(String)
    case peerCredentialFailed(String)

    public var errorDescription: String? {
        switch self {
        case .insecurePath(let msg): return msg
        case .configReadFailed(let msg): return msg
        case .peerCredentialFailed(let msg): return msg
        }
    }
}

public struct PeerCredentials: Sendable, Equatable {
    public let uid: UInt32
    public let pid: pid_t?

    public init(uid: UInt32, pid: pid_t? = nil) {
        self.uid = uid
        self.pid = pid
    }

    /// Reads kernel-verified peer UID (and optional PID) from a connected Unix Domain Socket.
    public static func fromSocket(_ fd: Int32) throws -> PeerCredentials {
        var cred = xucred()
        var len = socklen_t(MemoryLayout<xucred>.size)
        let rc = getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &cred, &len)
        guard rc == 0 else {
            throw AuthorizationError.peerCredentialFailed(
                "getsockopt(LOCAL_PEERCRED) failed: \(String(cString: strerror(errno)))"
            )
        }
        guard cred.cr_version == XUCRED_VERSION else {
            throw AuthorizationError.peerCredentialFailed("Unexpected xucred version \(cred.cr_version).")
        }

        var pid: pid_t = 0
        var pidLen = socklen_t(MemoryLayout<pid_t>.size)
        let pidRc = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLen)
        return PeerCredentials(uid: cred.cr_uid, pid: pidRc == 0 ? pid : nil)
    }
}

public struct HelperAuthorizer: Sendable {
    public let allowedUIDs: Set<UInt32>

    public init(allowedUIDs: [UInt32]) {
        self.allowedUIDs = Set(allowedUIDs)
    }

    /// Root (UID 0) is always permitted; local users must be explicitly allowlisted.
    public func isAuthorized(uid: UInt32) -> Bool {
        if uid == 0 {
            return true
        }
        return allowedUIDs.contains(uid)
    }

    /// Safely loads `config.json`, refusing symlinks and insecure ownership/permissions.
    public static func loadConfig(
        from path: String = ProtocolLimits.configFilePath,
        enforceRootOwnership: Bool = true
    ) throws -> HelperConfig {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            throw AuthorizationError.configReadFailed(
                "Cannot stat config at \(path): \(String(cString: strerror(errno)))"
            )
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw AuthorizationError.insecurePath("Config path \(path) must be a regular file (symlinks rejected).")
        }
        if enforceRootOwnership {
            guard st.st_uid == 0 else {
                throw AuthorizationError.insecurePath("Config file \(path) must be owned by root.")
            }
            guard (st.st_mode & 0o022) == 0 else {
                throw AuthorizationError.insecurePath("Config file \(path) must not be group- or world-writable.")
            }
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw AuthorizationError.configReadFailed(
                "Failed to open config \(path): \(String(cString: strerror(errno)))"
            )
        }
        defer { close(fd) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= ProtocolLimits.maxMessageBytes {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw AuthorizationError.configReadFailed("Failed reading config: \(String(cString: strerror(errno)))")
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }

        guard data.count <= ProtocolLimits.maxMessageBytes else {
            throw AuthorizationError.configReadFailed("Config file exceeds maximum allowed size.")
        }

        do {
            return try JSONDecoder().decode(HelperConfig.self, from: data)
        } catch {
            throw AuthorizationError.configReadFailed("Invalid config JSON: \(error.localizedDescription)")
        }
    }
}
