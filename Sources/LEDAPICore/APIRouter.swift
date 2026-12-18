import Foundation
import LEDCore
import LEDProtocol

public struct APICapabilitiesData: Sendable, Codable, Equatable {
    public let apiVersion: String
    public let protocolVersion: Int
    public let supportedColors: [LEDColor]
    public let limits: APILimitsInfo
    public let hardware: HardwareProbeResult?

    enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version"
        case protocolVersion = "protocol_version"
        case supportedColors = "supported_colors"
        case limits
        case hardware
    }
}

public struct APILimitsInfo: Sendable, Codable, Equatable {
    public let minIntervalMs: Int
    public let maxIntervalMs: Int
    public let defaultIntervalMs: Int
    public let defaultDurationMs: Int
    public let maxDurationMs: Int
    public let maxPersistDurationMs: Int
    public let maxQueueLength: Int
    public let maxPatternSteps: Int
    public let maxPatternRepeat: Int

    enum CodingKeys: String, CodingKey {
        case minIntervalMs = "min_interval_ms"
        case maxIntervalMs = "max_interval_ms"
        case defaultIntervalMs = "default_interval_ms"
        case defaultDurationMs = "default_duration_ms"
        case maxDurationMs = "max_duration_ms"
        case maxPersistDurationMs = "max_persist_duration_ms"
        case maxQueueLength = "max_queue_length"
        case maxPatternSteps = "max_pattern_steps"
        case maxPatternRepeat = "max_pattern_repeat"
    }

    public static var current: APILimitsInfo {
        APILimitsInfo(
            minIntervalMs: ProtocolLimits.minIntervalMs,
            maxIntervalMs: ProtocolLimits.maxIntervalMs,
            defaultIntervalMs: ProtocolLimits.defaultIntervalMs,
            defaultDurationMs: ProtocolLimits.defaultDurationMs,
            maxDurationMs: ProtocolLimits.maxTemporaryDurationMs,
            maxPersistDurationMs: ProtocolLimits.maxPersistDurationMs,
            maxQueueLength: ProtocolLimits.maxQueueLength,
            maxPatternSteps: ProtocolLimits.maxPatternSteps,
            maxPatternRepeat: ProtocolLimits.maxPatternRepeat
        )
    }
}

/// Pure HTTP -> IPC router used by `HTTPServer` and directly unit-testable.
public struct APIRouter: Sendable {
    public static let apiVersion = "0.3.0"

    private let port: UInt16
    private let expectedToken: String
    private let ipcSender: @Sendable (IPCRequest) throws -> IPCResponse

    public init(
        port: UInt16,
        expectedToken: String,
        ipcClient: IPCClient = IPCClient()
    ) {
        self.port = port
        self.expectedToken = expectedToken
        self.ipcSender = { request in
            try ipcClient.send(request)
        }
    }

    public init(
        port: UInt16,
        expectedToken: String,
        ipcSender: @escaping @Sendable (IPCRequest) throws -> IPCResponse
    ) {
        self.port = port
        self.expectedToken = expectedToken
        self.ipcSender = ipcSender
    }

    public func route(_ request: HTTPRequest) -> HTTPResponse {
        // 1. DNS Rebinding defense: verify Host header.
        guard AuthMiddleware.isAllowedHost(request.header("host"), port: port) else {
            return .error(
                statusCode: 403,
                reasonPhrase: "Forbidden",
                code: "FORBIDDEN_HOST",
                message: "Invalid Host header. Only localhost and 127.0.0.1 are permitted."
            )
        }

        // 2. Reject browser CORS preflight / unsupported methods early.
        if request.method == "OPTIONS" {
            return .error(
                statusCode: 405,
                reasonPhrase: "Method Not Allowed",
                code: "METHOD_NOT_ALLOWED",
                message: "CORS preflight OPTIONS requests are disabled."
            )
        }

        // 3. Bearer Token authentication (constant-time).
        guard AuthMiddleware.isAuthorizedBearer(
            authorizationHeader: request.header("authorization"),
            expectedToken: expectedToken
        ) else {
            return .error(
                statusCode: 401,
                reasonPhrase: "Unauthorized",
                code: "UNAUTHORIZED",
                message: "Missing or invalid Bearer token.",
                extraHeaders: ["WWW-Authenticate": "Bearer"]
            )
        }

        // 4. Route dispatch.
        switch (request.method, request.path) {
        case ("GET", "/v1/status"):
            return forwardToIPC(IPCRequest(command: .status), successStatus: 200, successReason: "OK")

        case ("GET", "/v1/capabilities"):
            return handleCapabilities()

        case ("GET", "/v1/queue"):
            return forwardToIPC(IPCRequest(command: .queue), successStatus: 200, successReason: "OK")

        case ("POST", "/v1/led"):
            return handlePost(request: request, command: .led, allowEmptyBody: false, successStatus: 202, successReason: "Accepted")

        case ("POST", "/v1/blink"):
            return handlePost(request: request, command: .blink, allowEmptyBody: false, successStatus: 202, successReason: "Accepted")

        case ("POST", "/v1/pattern"):
            return handlePost(request: request, command: .pattern, allowEmptyBody: false, successStatus: 202, successReason: "Accepted")

        case ("POST", "/v1/stop"):
            return handlePost(request: request, command: .stop, allowEmptyBody: true, successStatus: 200, successReason: "OK")

        case ("POST", "/v1/reset"):
            return handlePost(request: request, command: .reset, allowEmptyBody: true, successStatus: 200, successReason: "OK")

        default:
            let knownPaths: Set<String> = [
                "/v1/status", "/v1/capabilities", "/v1/queue",
                "/v1/led", "/v1/blink", "/v1/pattern", "/v1/stop", "/v1/reset"
            ]
            if knownPaths.contains(request.path) {
                return .error(
                    statusCode: 405,
                    reasonPhrase: "Method Not Allowed",
                    code: "METHOD_NOT_ALLOWED",
                    message: "HTTP method \(request.method) is not allowed for \(request.path)."
                )
            }
            return .error(
                statusCode: 404,
                reasonPhrase: "Not Found",
                code: "NOT_FOUND",
                message: "Unknown endpoint '\(request.path)'."
            )
        }
    }

    private func handleCapabilities() -> HTTPResponse {
        var hardwareProbe: HardwareProbeResult?
        if let resp = try? ipcSender(IPCRequest(command: .probe)), resp.ok {
            hardwareProbe = resp.data?.probe
        }

        struct CapabilitiesEnvelope: Encodable {
            let ok = true
            let data: APICapabilitiesData
        }

        let data = APICapabilitiesData(
            apiVersion: Self.apiVersion,
            protocolVersion: ProtocolLimits.protocolVersion,
            supportedColors: LEDColor.allCases,
            limits: .current,
            hardware: hardwareProbe
        )
        return .json(statusCode: 200, reasonPhrase: "OK", payload: CapabilitiesEnvelope(data: data))
    }

    private func handlePost(
        request: HTTPRequest,
        command: IPCCommand,
        allowEmptyBody: Bool,
        successStatus: Int,
        successReason: String
    ) -> HTTPResponse {
        let payload: IPCRequestPayload?
        if request.body.isEmpty {
            guard allowEmptyBody else {
                return .error(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    code: IPCErrorCode.invalidArgument.rawValue,
                    message: "JSON request body is required."
                )
            }
            payload = nil
        } else {
            guard isJSONContentType(request.header("content-type")) else {
                return .error(
                    statusCode: 415,
                    reasonPhrase: "Unsupported Media Type",
                    code: "UNSUPPORTED_MEDIA_TYPE",
                    message: "Content-Type must be application/json."
                )
            }
            do {
                payload = try JSONDecoder().decode(IPCRequestPayload.self, from: request.body)
            } catch {
                return .error(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    code: IPCErrorCode.invalidArgument.rawValue,
                    message: "Invalid JSON body: \(error.localizedDescription)"
                )
            }
        }

        let ipcRequest = IPCRequest(command: command, payload: payload)
        do {
            try ipcRequest.validate()
        } catch {
            return .error(
                statusCode: 400,
                reasonPhrase: "Bad Request",
                code: IPCErrorCode.invalidArgument.rawValue,
                message: error.localizedDescription
            )
        }

        return forwardToIPC(ipcRequest, successStatus: successStatus, successReason: successReason)
    }

    private func forwardToIPC(_ ipcRequest: IPCRequest, successStatus: Int, successReason: String) -> HTTPResponse {
        let ipcResp: IPCResponse
        do {
            ipcResp = try ipcSender(ipcRequest)
        } catch let error as IPCClientError {
            return mapIPCError(code: error.errorCode, message: error.localizedDescription)
        } catch {
            return .error(
                statusCode: 500,
                reasonPhrase: "Internal Server Error",
                code: IPCErrorCode.internalError.rawValue,
                message: error.localizedDescription
            )
        }

        if ipcResp.ok {
            return .json(statusCode: successStatus, reasonPhrase: successReason, payload: ipcResp)
        } else {
            let code = ipcResp.error?.code ?? .internalError
            let msg = ipcResp.error?.message ?? "Unknown helper error."
            return mapIPCError(code: code, message: msg)
        }
    }

    private func mapIPCError(code: IPCErrorCode, message: String) -> HTTPResponse {
        let (status, reason): (Int, String) = switch code {
        case .invalidArgument:
            (400, "Bad Request")
        case .unauthorized:
            (401, "Unauthorized")
        case .conflict:
            (409, "Conflict")
        case .payloadTooLarge:
            (413, "Payload Too Large")
        case .rateLimited, .queueFull:
            (429, "Too Many Requests")
        case .helperUnavailable, .hardwareUnsupported, .noPower:
            (503, "Service Unavailable")
        case .internalError, .smcError:
            (500, "Internal Server Error")
        }
        return .error(statusCode: status, reasonPhrase: reason, code: code.rawValue, message: message)
    }

    private func isJSONContentType(_ contentType: String?) -> Bool {
        guard let raw = contentType?.lowercased() else { return false }
        let mediaType = raw.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
        return mediaType == "application/json"
    }
}
