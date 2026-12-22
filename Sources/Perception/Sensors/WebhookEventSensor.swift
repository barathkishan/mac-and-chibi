import Foundation
import Network
import MacAndChibiCore

/// Local HTTP/1.1 webhook listener receiving ambient build, script, and agent events.
/// Disabled by default; binds strictly to loopback (`127.0.0.1`) unless `allowLAN` is enabled.
@MainActor
public final class WebhookEventSensor {
    public struct ParsedHTTPRequest: Sendable, Equatable {
        public let method: String
        public let path: String
        public let headers: [String: String]
        public let body: Data

        public init(method: String, path: String, headers: [String: String], body: Data) {
            self.method = method
            self.path = path
            self.headers = headers
            self.body = body
        }
    }

    private struct NotifyPayload: Decodable {
        let type: String
        let title: String?
        let message: String?
    }

    private struct ListenerConfig: Sendable {
        var allowLAN: Bool = false
        var authToken: String = ""
    }

    private final class ConnectionContext: @unchecked Sendable {
        let connection: NWConnection
        private let lock = NSLock()
        private var buffer = Data()
        private var closed = false

        init(connection: NWConnection) {
            self.connection = connection
        }

        var isClosed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return closed
        }

        func markClosed() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if closed { return false }
            closed = true
            return true
        }

        func appendChunk(_ data: Data, maxBytes: Int) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            if closed || buffer.count + data.count > maxBytes {
                return nil
            }
            buffer.append(data)
            return buffer
        }

        func currentBuffer() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return buffer
        }
    }

    private final class SharedState: @unchecked Sendable {
        private let lock = NSLock()
        private var listener: NWListener?
        private var connections: [ObjectIdentifier: NWConnection] = [:]
        private var config = ListenerConfig()

        func updateConfig(allowLAN: Bool, authToken: String) {
            lock.lock()
            config.allowLAN = allowLAN
            config.authToken = authToken
            lock.unlock()
        }

        func readConfig() -> ListenerConfig {
            lock.lock()
            let snapshot = config
            lock.unlock()
            return snapshot
        }

        func setListener(_ newListener: NWListener?) {
            lock.lock()
            let old = listener
            listener = newListener
            lock.unlock()
            old?.cancel()
        }

        func trackConnection(_ connection: NWConnection) {
            let key = ObjectIdentifier(connection)
            lock.lock()
            connections[key] = connection
            lock.unlock()
        }

        func untrackConnection(_ connection: NWConnection) {
            let key = ObjectIdentifier(connection)
            lock.lock()
            connections.removeValue(forKey: key)
            lock.unlock()
        }

        func invalidateAll() {
            lock.lock()
            let currentListener = listener
            let activeConnections = Array(connections.values)
            listener = nil
            connections.removeAll()
            lock.unlock()

            currentListener?.cancel()
            for connection in activeConnections {
                connection.cancel()
            }
        }
    }

    public nonisolated static let maxRequestBufferBytes = 64 * 1024

    public var onEvent: ((MacEvent) -> Void)?

    private var preferences: WebhookPreferences
    private var isRunning = false
    private var activeListenerSignature: ListenerSignature?
    private let sharedState = SharedState()
    private let listenerQueue = DispatchQueue(label: "com.macandchibi.perception.webhook", qos: .utility)

    private struct ListenerSignature: Equatable {
        let enabled: Bool
        let port: UInt16
        let allowLAN: Bool
    }

    public init(preferences: WebhookPreferences = WebhookPreferences()) {
        self.preferences = preferences
        sharedState.updateConfig(
            allowLAN: preferences.allowLAN,
            authToken: preferences.authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    deinit {
        sharedState.invalidateAll()
    }

    public func configure(_ prefs: WebhookPreferences) {
        let previousSignature = ListenerSignature(
            enabled: preferences.enabled,
            port: preferences.port,
            allowLAN: preferences.allowLAN
        )
        let nextSignature = ListenerSignature(
            enabled: prefs.enabled,
            port: prefs.port,
            allowLAN: prefs.allowLAN
        )

        preferences = prefs
        sharedState.updateConfig(
            allowLAN: prefs.allowLAN,
            authToken: prefs.authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        guard isRunning else { return }

        if previousSignature != nextSignature || activeListenerSignature != nextSignature {
            restartListenerIfNeeded()
        }
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        restartListenerIfNeeded()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        activeListenerSignature = nil
        sharedState.invalidateAll()
    }

    // MARK: - HTTP Parsing & Mapping

    /// Parses a complete HTTP/1.1 request from raw bytes.
    /// Returns `nil` when headers or `Content-Length` body bytes are still incomplete.
    public nonisolated static func parseHTTPRequest(_ data: Data) -> ParsedHTTPRequest? {
        let buffer = Data(data)
        guard let (headerRange, delimiterLength) = findHeaderDelimiter(in: buffer) else {
            return nil
        }

        let headerData = buffer.subdata(in: 0..<headerRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return nil
        }

        let rawLines = headerString
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        guard let requestLine = rawLines.first, !requestLine.isEmpty else {
            return nil
        }

        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard requestParts.count >= 2 else {
            return nil
        }

        let method = String(requestParts[0]).uppercased()
        let rawTarget = String(requestParts[1])
        let path: String
        if let queryIndex = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<queryIndex])
        } else {
            path = rawTarget
        }

        var headers: [String: String] = [:]
        for line in rawLines.dropFirst() {
            if line.isEmpty { continue }
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = value
            }
        }

        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength), parsed >= 0 else {
                return nil
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = headerRange.lowerBound + delimiterLength
        guard buffer.count >= bodyStart + contentLength else {
            return nil
        }

        let body = contentLength > 0
            ? buffer.subdata(in: bodyStart..<(bodyStart + contentLength))
            : Data()

        return ParsedHTTPRequest(
            method: method,
            path: path,
            headers: headers,
            body: body
        )
    }

    public nonisolated static func mapKind(_ raw: String) -> WebhookNotificationKind? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "build_success", "training_complete", "script_done", "buildsuccess":
            return .buildSuccess
        case "build_failed", "build_crashed", "error", "buildfailed":
            return .buildFailed
        case "agent_done", "task_done", "agentdone":
            return .agentDone
        case "agent_waiting", "needs_input", "agentwaiting":
            return .agentWaiting
        default:
            return nil
        }
    }

    // MARK: - Listener Lifecycle

    private func restartListenerIfNeeded() {
        sharedState.invalidateAll()
        activeListenerSignature = nil

        guard isRunning, preferences.enabled else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: preferences.port), preferences.port > 0 else {
            return
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if !preferences.allowLAN {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        }

        let listener: NWListener
        do {
            if preferences.allowLAN {
                listener = try NWListener(using: params, on: nwPort)
            } else {
                listener = try NWListener(using: params)
            }
        } catch {
            return
        }

        let signature = ListenerSignature(
            enabled: preferences.enabled,
            port: preferences.port,
            allowLAN: preferences.allowLAN
        )
        activeListenerSignature = signature
        sharedState.setListener(listener)

        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor [weak self] in
                    guard let self, self.activeListenerSignature == signature else { return }
                    self.activeListenerSignature = nil
                    self.sharedState.invalidateAll()
                }
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            self.acceptConnection(connection)
        }

        listener.start(queue: listenerQueue)
    }

    nonisolated private func acceptConnection(_ connection: NWConnection) {
        let config = sharedState.readConfig()
        if !config.allowLAN && !Self.isLoopbackEndpoint(connection.endpoint) {
            connection.cancel()
            return
        }

        sharedState.trackConnection(connection)
        let context = ConnectionContext(connection: connection)

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                _ = context.markClosed()
                self?.sharedState.untrackConnection(connection)
            default:
                break
            }
        }

        connection.start(queue: listenerQueue)
        receiveNextChunk(context)
    }

    nonisolated private func receiveNextChunk(_ context: ConnectionContext) {
        guard !context.isClosed else { return }

        context.connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !context.isClosed else { return }

            let snapshot: Data
            if let data, !data.isEmpty {
                guard let updated = context.appendChunk(data, maxBytes: Self.maxRequestBufferBytes) else {
                    if !context.isClosed {
                        self.sendResponse(
                            on: context,
                            status: "413 Payload Too Large",
                            body: #"{"error":"payload_too_large"}"#
                        )
                    }
                    return
                }
                snapshot = updated
            } else {
                snapshot = context.currentBuffer()
            }

            if let request = Self.parseHTTPRequest(snapshot) {
                self.handleParsedRequest(request, on: context)
                return
            }

            if Self.hasInvalidHeaderOrOversizedContentLength(in: snapshot) {
                self.sendResponse(
                    on: context,
                    status: "400 Bad Request",
                    body: #"{"error":"bad_request"}"#
                )
                return
            }

            if error != nil || isComplete {
                self.sendResponse(
                    on: context,
                    status: "400 Bad Request",
                    body: #"{"error":"incomplete_request"}"#
                )
                return
            }

            self.receiveNextChunk(context)
        }
    }

    nonisolated private func handleParsedRequest(_ request: ParsedHTTPRequest, on context: ConnectionContext) {
        switch request.path {
        case "/health":
            guard request.method == "GET" else {
                sendResponse(on: context, status: "405 Method Not Allowed", body: #"{"error":"method_not_allowed"}"#)
                return
            }
            sendResponse(on: context, status: "200 OK", body: #"{"ok":true}"#)

        case "/v1/notify":
            guard request.method == "POST" else {
                sendResponse(on: context, status: "405 Method Not Allowed", body: #"{"error":"method_not_allowed"}"#)
                return
            }

            let config = sharedState.readConfig()
            if !config.authToken.isEmpty {
                let authHeader = request.headers["authorization"] ?? ""
                guard Self.isAuthorized(header: authHeader, expectedToken: config.authToken) else {
                    sendResponse(on: context, status: "401 Unauthorized", body: #"{"error":"unauthorized"}"#)
                    return
                }
            }

            guard let payload = try? JSONDecoder().decode(NotifyPayload.self, from: request.body),
                  let kind = Self.mapKind(payload.type)
            else {
                sendResponse(on: context, status: "400 Bad Request", body: #"{"error":"invalid_payload"}"#)
                return
            }

            let title = Self.normalizedOptionalString(payload.title)
            let message = Self.normalizedOptionalString(payload.message)

            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.onEvent?(.webhookEvent(kind: kind, title: title, message: message))
            }

            sendResponse(on: context, status: "200 OK", body: #"{"accepted":true}"#)

        default:
            sendResponse(on: context, status: "404 Not Found", body: #"{"error":"not_found"}"#)
        }
    }

    nonisolated private func sendResponse(on context: ConnectionContext, status: String, body: String) {
        guard context.markClosed() else { return }

        let bodyData = Data(body.utf8)
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json",
            "Content-Length: \(bodyData.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var responseData = Data(header.utf8)
        responseData.append(bodyData)

        let connection = context.connection
        connection.send(content: responseData, completion: .contentProcessed { [weak self] _ in
            connection.cancel()
            self?.sharedState.untrackConnection(connection)
        })
    }

    // MARK: - Helpers

    nonisolated private static func findHeaderDelimiter(in data: Data) -> (Range<Int>, Int)? {
        let crlf = Data([0x0D, 0x0A, 0x0D, 0x0A])
        if let range = data.range(of: crlf) {
            return (range, crlf.count)
        }
        let lf = Data([0x0A, 0x0A])
        if let range = data.range(of: lf) {
            return (range, lf.count)
        }
        return nil
    }

    nonisolated private static func hasInvalidHeaderOrOversizedContentLength(in data: Data) -> Bool {
        guard let (headerRange, _) = findHeaderDelimiter(in: data) else {
            return false
        }
        let headerData = data.subdata(in: 0..<headerRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return true
        }
        let lines = headerString
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first,
              requestLine.split(separator: " ", omittingEmptySubsequences: true).count >= 2
        else {
            return true
        }
        for line in lines.dropFirst() {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "content-length" {
                let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
                guard let parsed = Int(value), parsed >= 0, parsed <= maxRequestBufferBytes else {
                    return true
                }
            }
        }
        return false
    }

    nonisolated private static func isAuthorized(header: String, expectedToken: String) -> Bool {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "bearer "
        guard trimmed.count > prefix.count,
              trimmed.prefix(prefix.count).lowercased() == prefix
        else {
            return false
        }
        let provided = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return constantTimeEquals(provided, expectedToken)
    }

    nonisolated private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let lhsBytes = Array(lhs.utf8)
        let rhsBytes = Array(rhs.utf8)
        guard lhsBytes.count == rhsBytes.count else { return false }
        var diff: UInt8 = 0
        for index in lhsBytes.indices {
            diff |= lhsBytes[index] ^ rhsBytes[index]
        }
        return diff == 0
    }

    nonisolated private static func normalizedOptionalString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    nonisolated private static func isLoopbackEndpoint(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address):
            let bytes = Array(address.rawValue)
            return bytes.count == 4 && bytes[0] == 127
        case .ipv6(let address):
            let bytes = Array(address.rawValue)
            guard bytes.count == 16 else { return false }
            let isIPv6Loopback = bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
            let isIPv4MappedLoopback = bytes.prefix(10).allSatisfy { $0 == 0 }
                && bytes[10] == 0xFF
                && bytes[11] == 0xFF
                && bytes[12] == 127
            return isIPv6Loopback || isIPv4MappedLoopback
        case .name(let hostname, _):
            let normalized = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalized == "localhost" || normalized == "127.0.0.1" || normalized == "::1"
        @unknown default:
            return false
        }
    }
}
