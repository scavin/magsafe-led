import Darwin
import Foundation
import Security

public enum TokenError: Error, LocalizedError, Equatable, Sendable {
    case alreadyExists(String)
    case missingToken(String)
    case insecureFile(String)
    case randomGenerationFailed
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyExists(let path):
            return "API token already exists at \(path). Pass --force to rotate it."
        case .missingToken(let path):
            return "API token not configured. Set \(TokenManager.envTokenKey) or run `magsafe-led api init` to create \(path)."
        case .insecureFile(let msg):
            return msg
        case .randomGenerationFailed:
            return "Failed to generate cryptographically secure random token."
        case .ioFailed(let msg):
            return msg
        }
    }
}

/// Manages the local Bearer Token (`~/.config/magsafe-led/api-token`, mode `0600`)
/// and `MAGSAFE_API_TOKEN` environment lookup.
public enum TokenManager {
    public static let envTokenKey = "MAGSAFE_API_TOKEN"
    public static let minimumTokenLength = 16

    public static var defaultTokenFilePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return (home as NSString).appendingPathComponent(".config/magsafe-led/api-token")
    }

    public static func generateSecureToken(byteCount: Int = 32) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else {
            throw TokenError.randomGenerationFailed
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    public static func initializeToken(
        at path: String = TokenManager.defaultTokenFilePath,
        force: Bool = false
    ) throws -> String {
        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                throw TokenError.insecureFile("Refusing to write token to non-regular path \(path).")
            }
            if !force {
                throw TokenError.alreadyExists(path)
            }
        }

        let parentDir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
        _ = chmod(parentDir, 0o700)

        let token = try generateSecureToken(byteCount: 32)
        let tempPath = path + ".tmp.\(getpid()).\(UUID().uuidString.prefix(8))"
        let fd = open(tempPath, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw TokenError.ioFailed("Failed to create temp token file: \(String(cString: strerror(errno)))")
        }

        let payload = Data((token + "\n").utf8)
        let writeOK = payload.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            var offset = 0
            while offset < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: offset), rawBuf.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
        close(fd)

        guard writeOK else {
            _ = unlink(tempPath)
            throw TokenError.ioFailed("Failed writing token file.")
        }

        _ = chmod(tempPath, 0o600)
        guard rename(tempPath, path) == 0 else {
            let err = errno
            _ = unlink(tempPath)
            throw TokenError.ioFailed("Failed moving token file into place: \(String(cString: strerror(err)))")
        }

        return token
    }

    public static func loadToken(
        from path: String = TokenManager.defaultTokenFilePath,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> String {
        if let envValue = environment[envTokenKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envValue.isEmpty {
            guard envValue.count >= minimumTokenLength else {
                throw TokenError.insecureFile("\(envTokenKey) must be at least \(minimumTokenLength) characters.")
            }
            return envValue
        }

        var st = stat()
        guard lstat(path, &st) == 0 else {
            throw TokenError.missingToken(path)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw TokenError.insecureFile("Token file \(path) must be a regular file (symlinks rejected).")
        }
        guard (st.st_mode & 0o077) == 0 else {
            throw TokenError.insecureFile("Token file \(path) has overly permissive permissions; run `chmod 600 \"\(path)\"`.")
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw TokenError.ioFailed("Failed to open token file \(path): \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 512)
        while data.count <= 1024 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw TokenError.ioFailed("Failed reading token file: \(String(cString: strerror(errno)))")
            }
            if n == 0 { break }
            data.append(contentsOf: buf[0..<n])
        }

        guard let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count >= minimumTokenLength else {
            throw TokenError.insecureFile("Token file \(path) does not contain a valid token (>= \(minimumTokenLength) chars).")
        }

        return raw
    }
}
