import AppKit
import Foundation
import MacAndChibiCore

/// Character-agnostic LAN worker client for "Drop-to-Do" remote actions.
/// Sends dropped files/screenshots/audio/URLs asynchronously to the user's configured
/// worker server (e.g. Windows PC running Ollama Vision + Speaches + Python workers),
/// applies safe in-place PDF renames or output saves, writes processed text straight to
/// the macOS clipboard (zero history), and gracefully falls back to local copy when offline.
public final class RemoteDropActionRouter: @unchecked Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let maxUploadBytes = 50 * 1024 * 1024
    public static let maxBubbleCharacters = 44
    public static let clientVersionHeaderValue = "2.0.0"

    private let injectedTransport: Transport?
    private let fileManager: FileManager

    public init(
        transport: Transport? = nil,
        fileManager: FileManager = .default
    ) {
        self.injectedTransport = transport
        self.fileManager = fileManager
    }

    // MARK: - Eligibility & URL Parsing

    /// Returns `true` when `payload` should be dispatched asynchronously to the Drop-to-Do server.
    public func shouldRouteRemotely(
        payload: DropPayload,
        preferences: DropToDoPreferences,
        isRemoteGamingMode: Bool = false
    ) -> Bool {
        guard !isRemoteGamingMode,
              preferences.enabled,
              !payload.bypassRemoteActions,
              Self.normalizedBaseURL(from: preferences.serverURL) != nil else {
            return false
        }

        switch payload.kind {
        case .pdf:
            return true
        case .image:
            return preferences.processImages
        case .audio:
            return preferences.processAudio
        case .url:
            return preferences.processURLs
        case .file, .text:
            return true
        case .generic:
            return false
        }
    }

    /// Normalizes a user-typed LAN server string (e.g. `192.168.1.50:8787` or `http://pc.local:8787/`).
    public static func normalizedBaseURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme: String
        if trimmed.contains("://") {
            withScheme = trimmed
        } else {
            withScheme = "http://\(trimmed)"
        }
        guard var components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.url
    }

    // MARK: - Health Check

    /// Probes `GET <server>/health` with a short timeout to display live capabilities in Settings.
    public func checkHealth(preferences: DropToDoPreferences) async -> DropServerHealth {
        guard let baseURL = Self.normalizedBaseURL(from: preferences.serverURL) else {
            return DropServerHealth(
                isReachable: false,
                message: "Enter a valid LAN server URL (e.g. http://192.168.1.50:8787)"
            )
        }

        let endpoint = baseURL.appendingPathComponent("health")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 3.5
        request.setValue(Self.clientVersionHeaderValue, forHTTPHeaderField: "X-MacAndChibi-Client")
        applyAuthHeader(to: &request, token: preferences.authToken)

        do {
            let (data, response) = try await performRequest(request, timeout: 3.5)
            guard let http = response as? HTTPURLResponse else {
                return DropServerHealth(isReachable: false, message: "Invalid response from server")
            }
            guard (200...299).contains(http.statusCode) else {
                if http.statusCode == 401 || http.statusCode == 403 {
                    return DropServerHealth(isReachable: false, message: "Authentication failed (check Bearer token)")
                }
                return DropServerHealth(isReachable: false, message: "Server returned HTTP \(http.statusCode)")
            }

            if let decoded = try? JSONDecoder().decode(DropServerHealth.self, from: data) {
                var enriched = decoded
                enriched.isReachable = true
                return enriched
            }
            return DropServerHealth(isReachable: true, message: "Connected")
        } catch {
            return DropServerHealth(
                isReachable: false,
                message: "Unreachable: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Drop Processing

    /// Sends `payload` to `POST <server>/v1/drop` and applies any returned rename, output file, or clipboard text.
    public func process(
        payload: DropPayload,
        preferences: DropToDoPreferences,
        isRemoteGamingMode: Bool = false,
        onBeforePasteboardWrite: (@MainActor @Sendable () -> Void)? = nil
    ) async -> DropActionResult {
        if isRemoteGamingMode {
            return DropActionResult(status: .fallbackLocal, kind: payload.kind, bubbleText: nil)
        }
        guard shouldRouteRemotely(payload: payload, preferences: preferences, isRemoteGamingMode: isRemoteGamingMode),
              let baseURL = Self.normalizedBaseURL(from: preferences.serverURL) else {
            return DropActionResult(status: .fallbackLocal, kind: payload.kind)
        }

        // Load binary data off the main thread with strict 50 MB memory cap
        let binaryPayload: (data: Data, filename: String, mimeType: String)?
        do {
            binaryPayload = try loadBinaryPayload(from: payload)
        } catch DropRouterError.fileTooLarge {
            return DropActionResult(
                status: .fallbackLocal,
                kind: payload.kind,
                bubbleText: "Too large — copied!",
                detail: "File exceeds \(Self.maxUploadBytes / (1024 * 1024)) MB limit"
            )
        } catch {
            return DropActionResult(
                status: .fallbackLocal,
                kind: payload.kind,
                bubbleText: "Copied locally!",
                detail: error.localizedDescription
            )
        }

        let boundary = "MacAndChibi-\(UUID().uuidString)"
        let body = buildMultipartBody(
            boundary: boundary,
            payload: payload,
            preferences: preferences,
            binary: binaryPayload
        )

        let timeout = min(max(preferences.timeoutSeconds, 3.0), 60.0)
        let endpoint = baseURL
            .appendingPathComponent("v1")
            .appendingPathComponent("drop")

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.clientVersionHeaderValue, forHTTPHeaderField: "X-MacAndChibi-Client")
        applyAuthHeader(to: &request, token: preferences.authToken)
        request.httpBody = body

        do {
            let (data, response) = try await performRequest(request, timeout: timeout)
            guard let http = response as? HTTPURLResponse else {
                return DropActionResult(
                    status: .fallbackLocal,
                    kind: payload.kind,
                    bubbleText: "Server offline — copied!"
                )
            }
            guard (200...299).contains(http.statusCode) else {
                let bubble = (http.statusCode == 401 || http.statusCode == 403)
                    ? "Check token — copied!"
                    : "Server error — copied!"
                return DropActionResult(
                    status: .error,
                    kind: payload.kind,
                    bubbleText: bubble,
                    detail: "HTTP \(http.statusCode)"
                )
            }

            let decoded = try JSONDecoder().decode(DropWorkerResponse.self, from: data)
            if decoded.status?.lowercased() == "gaming_mode" {
                return DropActionResult(
                    status: .fallbackLocal,
                    kind: payload.kind,
                    bubbleText: nil
                )
            }
            if decoded.status?.lowercased() == "fallback" {
                return DropActionResult(
                    status: .fallbackLocal,
                    kind: payload.kind,
                    bubbleText: Self.clampBubble(decoded.bubbleText)
                )
            }

            return await applyWorkerResponse(
                decoded,
                for: payload,
                preferences: preferences,
                onBeforePasteboardWrite: onBeforePasteboardWrite
            )
        } catch {
            return DropActionResult(
                status: .fallbackLocal,
                kind: payload.kind,
                bubbleText: "Server offline — copied!",
                detail: error.localizedDescription
            )
        }
    }

    // MARK: - Safe Local Application (Rename, Output Save, Clipboard Write)

    private func applyWorkerResponse(
        _ response: DropWorkerResponse,
        for payload: DropPayload,
        preferences: DropToDoPreferences,
        onBeforePasteboardWrite: (@MainActor @Sendable () -> Void)?
    ) async -> DropActionResult {
        var renamedURL: URL?
        var savedOutputURL: URL?

        // 1. Safe in-place rename (confined strictly to original file's parent directory)
        if let requestedName = response.renameTo,
           let sourceURL = payload.fileURL,
           fileManager.fileExists(atPath: sourceURL.path) {
            let allowRename = (payload.kind != .pdf) || preferences.autoRenamePDF
            if allowRename {
                let defaultExt = sourceURL.pathExtension
                if let sanitized = Self.sanitizeFilename(requestedName, defaultExtension: defaultExt) {
                    let parentDir = sourceURL.deletingLastPathComponent()
                    let targetURL = Self.uniqueFileURL(in: parentDir, preferredFilename: sanitized, excluding: sourceURL, fileManager: fileManager)
                    if targetURL.standardizedFileURL != sourceURL.standardizedFileURL {
                        do {
                            try fileManager.moveItem(at: sourceURL, to: targetURL)
                            renamedURL = targetURL
                        } catch {
                            // Keep going so clipboard text still succeeds even if file is read-only
                        }
                    } else {
                        renamedURL = sourceURL
                    }
                }
            }
        }

        // 2. Safe output file write (confined strictly to source parent dir or ~/Downloads)
        if preferences.saveOutputFiles,
           let output = response.outputFile,
           let rawData = Data(base64Encoded: output.base64Data),
           rawData.count <= Self.maxUploadBytes,
           let sanitized = Self.sanitizeFilename(output.filename, defaultExtension: nil) {
            let destinationDir: URL
            if let sourceURL = renamedURL ?? payload.fileURL {
                destinationDir = sourceURL.deletingLastPathComponent()
            } else {
                destinationDir = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
            }
            let targetURL = Self.uniqueFileURL(in: destinationDir, preferredFilename: sanitized, excluding: nil, fileManager: fileManager)
            do {
                try rawData.write(to: targetURL, options: .atomic)
                savedOutputURL = targetURL
            } catch {
                // Non-fatal: still apply clipboard text if returned
            }
        }

        // 3. Clipboard update (zero history stored)
        let clipboardText = response.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let text = clipboardText, !text.isEmpty {
            await MainActor.run {
                onBeforePasteboardWrite?()
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.declareTypes([.string], owner: nil)
                pb.setString(text, forType: .string)
            }
        } else if let finalFileURL = savedOutputURL ?? renamedURL {
            await MainActor.run {
                onBeforePasteboardWrite?()
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([finalFileURL as NSURL])
            }
        }

        let fallbackBubble: String
        if let renamed = renamedURL {
            fallbackBubble = "Renamed: \(renamed.lastPathComponent)"
        } else if savedOutputURL != nil {
            fallbackBubble = "Saved & copied!"
        } else if clipboardText != nil {
            switch payload.kind {
            case .image: fallbackBubble = "Vision -> Clipboard!"
            case .audio: fallbackBubble = "Transcribed!"
            case .url: fallbackBubble = "Summarized!"
            case .pdf: fallbackBubble = "PDF ready!"
            default: fallbackBubble = "Done & copied!"
            }
        } else {
            fallbackBubble = "Done!"
        }

        return DropActionResult(
            status: .processed,
            kind: payload.kind,
            clipboardText: clipboardText,
            renamedFileURL: renamedURL,
            savedOutputURL: savedOutputURL,
            bubbleText: Self.clampBubble(response.bubbleText ?? fallbackBubble),
            detail: response.detail
        )
    }

    // MARK: - Safety Utilities

    /// Strictly sanitizes a server-suggested filename into a safe single-segment macOS basename.
    /// Rejects path traversal (`..`, `/`, `\`), strips illegal characters (`:`, control bytes),
    /// and enforces a 180-character cap.
    public static func sanitizeFilename(_ raw: String, defaultExtension: String?) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        // Keep only the final path component if server accidentally returned a path
        name = name.replacingOccurrences(of: "\\", with: "/")
        if let lastSegment = name.split(separator: "/").last {
            name = String(lastSegment)
        }

        // Strip macOS colon separator, control characters, and traversal dots
        let forbidden = CharacterSet(charactersIn: ":/\\*?\"<>|\0").union(.controlCharacters)
        name = name.unicodeScalars.map { forbidden.contains($0) ? " " : String($0) }.joined()
        name = name.replacingOccurrences(of: "..", with: "")
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s+\."#, with: ".", options: .regularExpression)
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ."))

        guard !name.isEmpty else { return nil }

        if let defaultExt = defaultExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")),
           !defaultExt.isEmpty {
            let currentExt = (name as NSString).pathExtension
            if currentExt.isEmpty {
                name += ".\(defaultExt)"
            }
        }

        if name.count > 180 {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            let maxStem = max(8, 180 - suffix.count)
            name = String(stem.prefix(maxStem)).trimmingCharacters(in: .whitespacesAndNewlines) + suffix
        }

        return name.isEmpty ? nil : name
    }

    /// Resolves a collision-free file URL inside `directory` without ever overwriting another file.
    public static func uniqueFileURL(
        in directory: URL,
        preferredFilename: String,
        excluding sourceURL: URL?,
        fileManager: FileManager = .default
    ) -> URL {
        let candidate = directory.appendingPathComponent(preferredFilename, isDirectory: false)
        if let sourceURL, candidate.standardizedFileURL == sourceURL.standardizedFileURL {
            return candidate
        }
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }

        let ext = (preferredFilename as NSString).pathExtension
        let stem = (preferredFilename as NSString).deletingPathExtension
        for index in 2...999 {
            let nextName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName, isDirectory: false)
            if !fileManager.fileExists(atPath: nextURL.path) {
                return nextURL
            }
        }
        let fallbackName = ext.isEmpty ? "\(stem)-\(UUID().uuidString.prefix(6))" : "\(stem)-\(UUID().uuidString.prefix(6)).\(ext)"
        return directory.appendingPathComponent(fallbackName, isDirectory: false)
    }

    public static func clampBubble(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let singleLine = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return nil }
        if singleLine.count <= maxBubbleCharacters {
            return singleLine
        }
        return String(singleLine.prefix(maxBubbleCharacters - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: - Private Networking & Multipart

    private enum DropRouterError: Error {
        case fileTooLarge
    }

    private func loadBinaryPayload(from payload: DropPayload) throws -> (data: Data, filename: String, mimeType: String)? {
        if let fileURL = payload.fileURL {
            let values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile != false else { return nil }
            if let size = values.fileSize, size > Self.maxUploadBytes {
                throw DropRouterError.fileTooLarge
            }
            let data = try Data(contentsOf: fileURL)
            if data.count > Self.maxUploadBytes {
                throw DropRouterError.fileTooLarge
            }
            let filename = payload.filename ?? fileURL.lastPathComponent
            return (data, filename, Self.mimeType(for: payload.kind, filename: filename))
        }

        if let imageData = payload.imageData {
            if imageData.count > Self.maxUploadBytes {
                throw DropRouterError.fileTooLarge
            }
            let filename = payload.filename ?? "screenshot.png"
            return (imageData, filename, Self.mimeType(for: .image, filename: filename))
        }

        return nil
    }

    private func buildMultipartBody(
        boundary: String,
        payload: DropPayload,
        preferences: DropToDoPreferences,
        binary: (data: Data, filename: String, mimeType: String)?
    ) -> Data {
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        appendField("kind", payload.kind.rawValue)
        appendField("auto_rename_pdf", preferences.autoRenamePDF ? "true" : "false")
        appendField("save_output_files", preferences.saveOutputFiles ? "true" : "false")
        if let filename = payload.filename, !filename.isEmpty {
            appendField("filename", filename)
        }
        if let urlString = payload.urlString, !urlString.isEmpty {
            appendField("url", urlString)
        }
        if let text = payload.text, !text.isEmpty {
            appendField("text", text)
        }

        if let binary {
            let safeName = binary.filename.replacingOccurrences(of: "\"", with: "_")
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".utf8))
            body.append(Data("Content-Type: \(binary.mimeType)\r\n\r\n".utf8))
            body.append(binary.data)
            body.append(Data("\r\n".utf8))
        }

        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    private func applyAuthHeader(to request: inout URLRequest, token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        }
    }

    private func performRequest(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, URLResponse) {
        if let transport = injectedTransport {
            return try await transport(request)
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 5.0
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    private static func mimeType(for kind: DropContentKind, filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "gif": return "image/gif"
        case "tiff", "tif": return "image/tiff"
        case "mp3": return "audio/mpeg"
        case "m4a", "aac": return "audio/mp4"
        case "wav": return "audio/wav"
        case "ogg", "opus": return "audio/ogg"
        case "flac": return "audio/flac"
        case "webm": return "audio/webm"
        default:
            switch kind {
            case .pdf: return "application/pdf"
            case .image: return "image/png"
            case .audio: return "audio/mpeg"
            default: return "application/octet-stream"
            }
        }
    }
}
