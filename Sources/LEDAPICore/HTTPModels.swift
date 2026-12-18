import Foundation
import LEDProtocol

public struct HTTPRequest: Sendable, Equatable {
    public let method: String
    public let path: String
    public let version: String
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, version: String = "HTTP/1.1", headers: [String: String], body: Data = Data()) {
        self.method = method
        self.path = path
        self.version = version
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, reasonPhrase: String, headers: [String: String] = [:], body: Data) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase
        self.headers = headers
        self.body = body
    }

    public static func json<T: Encodable>(
        statusCode: Int,
        reasonPhrase: String,
        extraHeaders: [String: String] = [:],
        payload: T
    ) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(payload)) ?? Data("{\"ok\":false}".utf8)
        return HTTPResponse(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            headers: extraHeaders,
            body: data
        )
    }

    public static func error(
        statusCode: Int,
        reasonPhrase: String,
        code: String,
        message: String,
        extraHeaders: [String: String] = [:]
    ) -> HTTPResponse {
        struct ErrorEnvelope: Encodable {
            struct Inner: Encodable {
                let code: String
                let message: String
            }
            let ok = false
            let error: Inner
        }
        return json(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            extraHeaders: extraHeaders,
            payload: ErrorEnvelope(error: .init(code: code, message: message))
        )
    }

    /// Serializes a strict HTTP/1.1 response without any permissive CORS headers.
    public func serialize() -> Data {
        var lines: [String] = [
            "HTTP/1.1 \(statusCode) \(reasonPhrase)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(body.count)",
            "Connection: close",
            "Cache-Control: no-store",
            "X-Content-Type-Options: nosniff"
        ]
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) {
            lines.append("\(k): \(v)")
        }
        var output = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        output.append(body)
        return output
    }
}

public enum HTTPParseState: Sendable, Equatable {
    case incomplete
    case parsed(HTTPRequest)
    case badRequest(String)
    case payloadTooLarge(String)
}

public enum HTTPRequestParser {
    public static let maxHeaderBytes = 8 * 1024
    public static let maxBodyBytes = ProtocolLimits.maxMessageBytes // 16 KB

    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n

    public static func parse(_ buffer: Data) -> HTTPParseState {
        guard let delimiterRange = buffer.range(of: headerDelimiter) else {
            if buffer.count > maxHeaderBytes {
                return .payloadTooLarge("HTTP headers exceed maximum \(maxHeaderBytes) bytes.")
            }
            return .incomplete
        }

        let headerBytes = buffer[..<delimiterRange.lowerBound]
        if headerBytes.count > maxHeaderBytes {
            return .payloadTooLarge("HTTP headers exceed maximum \(maxHeaderBytes) bytes.")
        }

        guard let headerString = String(data: headerBytes, encoding: .utf8) else {
            return .badRequest("HTTP headers must be valid UTF-8.")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .badRequest("Missing HTTP request line.")
        }

        let reqParts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard reqParts.count == 3 else {
            return .badRequest("Malformed HTTP request line.")
        }

        let method = String(reqParts[0]).uppercased()
        let rawTarget = String(reqParts[1])
        let version = String(reqParts[2]).uppercased()

        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            return .badRequest("Unsupported HTTP version '\(version)'.")
        }

        // Strip query string if present, keep normalized path
        let path = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { continue }
            guard let colonIdx = line.firstIndex(of: ":") else {
                return .badRequest("Malformed HTTP header.")
            }
            let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        if headers["transfer-encoding"] != nil {
            return .badRequest("Chunked transfer encoding is not supported.")
        }

        let contentLength: Int
        if let rawLen = headers["content-length"] {
            guard let parsed = Int(rawLen), parsed >= 0 else {
                return .badRequest("Invalid Content-Length header.")
            }
            if parsed > maxBodyBytes {
                return .payloadTooLarge("Request body exceeds maximum \(maxBodyBytes) bytes.")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = delimiterRange.upperBound
        let availableBodyBytes = buffer.count - bodyStart
        if availableBodyBytes < contentLength {
            return .incomplete
        }

        let body = Data(buffer[bodyStart..<(bodyStart + contentLength)])
        return .parsed(HTTPRequest(method: method, path: path, version: version, headers: headers, body: body))
    }
}
