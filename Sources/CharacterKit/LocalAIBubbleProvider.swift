import Foundation
import MacAndChibiCore

/// Optional, strictly opt-in phrase provider backed by an already-running paired remote worker
/// server (`POST <remoteBaseURL>/v1/bubble`) or localhost Ollama (`http://127.0.0.1:11434`).
///
/// Design guarantees:
/// - Disabled (`isEnabled == false`) by default with zero background tasks or network sockets.
/// - `phrase(for:)` is strictly synchronous O(1) in-memory cache lookup and never blocks.
/// - `schedulePrewarmIfEligible(context:)` enforces Gaming Mode, Low Power Mode, battery, CPU,
///   thermal, per-key cooldown, and timeout circuit breakers before launching a `.background` Task.
/// - Never spawns external processes.
public final class LocalAIBubbleProvider: BubblePhraseProvider, @unchecked Sendable {
    public enum BackendStatus: Sendable, Equatable {
        case disabled
        case readyRemoteServer
        case readyLocalOllama(model: String)
        case unavailable
        case pausedHardwareBudget(reason: String)
    }

    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let maxCacheEntries = 24
    public static let maxPhraseLength = 36
    public static let requestTimeoutSeconds: TimeInterval = 1.5
    public static let remoteRequestTimeoutSeconds: TimeInterval = 2.5
    public static let perKeyCooldownSeconds: TimeInterval = 180.0
    public static let maxAllowedCPUPercent: Double = 40.0
    public static let minUnpluggedBatteryPercent: Int = 30
    public static let defaultOllamaBaseURL = URL(string: "http://127.0.0.1:11434")!

    private struct CacheEntry: Sendable {
        var phrase: String
        var createdAt: Date
        var lastAccessedAt: Date
    }

    private struct TagsResponse: Decodable {
        struct Model: Decodable {
            let name: String
        }
        let models: [Model]?
    }

    private struct GenerateRequestBody: Encodable {
        struct Options: Encodable {
            let num_predict: Int
            let temperature: Double
        }
        let model: String
        let prompt: String
        let stream: Bool
        let options: Options
    }

    private struct GenerateResponse: Decodable {
        let response: String?
    }

    private struct RemoteBubbleRequestBody: Encodable {
        let characterID: String
        let characterDisplayName: String
        let bubbleKey: String
        let appCategory: String
        let currentHour: Int
        let isPluggedIn: Bool
        let batteryPercentage: Int
        let isLowPowerMode: Bool
        let cpuUsagePercent: Double
        let thermal: String
        let continuousActiveMinutes: Int
        let remoteGPUUsagePercent: Double
        let lateNightStreakDays: Int
    }

    private struct RemoteBubbleResponse: Decodable {
        let status: String?
        let phrase: String?
    }

    private let lock = NSLock()
    private let baseURL: URL
    private let preferredModel: String?
    private let injectedSession: URLSession?
    private let injectedTransport: Transport?
    private let cooldownSeconds: TimeInterval
    private let timeoutSeconds: TimeInterval
    private let nowProvider: @Sendable () -> Date

    private var remoteBaseURL: URL?
    private var remoteAuthToken: String?
    private var lastRemoteSucceeded: Bool = false
    private var lazySession: URLSession?
    private var _isEnabled: Bool
    private var _status: BackendStatus
    private var discoveredModel: String?
    private var cache: [String: CacheEntry] = [:]
    private var lastFetchAttempt: [String: Date] = [:]
    private var inFlightKeys: Set<String> = []
    private var activeTask: Task<Void, Never>?

    public var isEnabled: Bool {
        get {
            lock.lock()
            let value = _isEnabled
            lock.unlock()
            return value
        }
        set {
            var taskToCancel: Task<Void, Never>?
            lock.lock()
            if _isEnabled != newValue {
                _isEnabled = newValue
                if !newValue {
                    _status = .disabled
                    inFlightKeys.removeAll()
                    cache.removeAll()
                    taskToCancel = activeTask
                    activeTask = nil
                } else if remoteBaseURL != nil && lastRemoteSucceeded {
                    _status = .readyRemoteServer
                } else if let model = discoveredModel {
                    _status = .readyLocalOllama(model: model)
                } else {
                    _status = .unavailable
                }
            }
            lock.unlock()
            taskToCancel?.cancel()
        }
    }

    /// Updates the optional paired remote worker endpoint used for `POST /v1/bubble`.
    /// Normalizes URLs by prepending `http://` when omitted, clears when empty or invalid,
    /// and cancels any in-flight task only if the endpoint URL changed.
    public func updateRemoteServer(url: String?, authToken: String?) {
        let normalizedURL = url.flatMap(Self.normalizedServerURL(from:))
        let trimmedToken = authToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedToken = (trimmedToken?.isEmpty == false) ? trimmedToken : nil

        var taskToCancel: Task<Void, Never>?
        lock.lock()
        let endpointChanged = (remoteBaseURL != normalizedURL)
        remoteBaseURL = normalizedURL
        remoteAuthToken = normalizedToken
        if endpointChanged {
            lastRemoteSucceeded = false
            inFlightKeys.removeAll()
            taskToCancel = activeTask
            activeTask = nil
            if _isEnabled, _status == .readyRemoteServer {
                if let model = discoveredModel {
                    _status = .readyLocalOllama(model: model)
                } else {
                    _status = .unavailable
                }
            }
        }
        lock.unlock()
        taskToCancel?.cancel()
    }

    public var status: BackendStatus {
        lock.lock()
        let current = _status
        lock.unlock()
        return current
    }

    public var statusDescription: String {
        switch status {
        case .disabled:
            return "Disabled (static phrases)"
        case .readyRemoteServer:
            return "Ready · Remote Server"
        case .readyLocalOllama(let model):
            return "Ready · Local Ollama (\(model))"
        case .unavailable:
            return "Local Ollama not running (fallback to static phrases)"
        case .pausedHardwareBudget(let reason):
            return "Paused · \(reason)"
        }
    }

    public var cachedEntryCount: Int {
        lock.lock()
        let count = cache.count
        lock.unlock()
        return count
    }

    public init(
        isEnabled: Bool = false,
        preferredModel: String? = nil,
        baseURL: URL = LocalAIBubbleProvider.defaultOllamaBaseURL,
        session: URLSession? = nil,
        transport: Transport? = nil,
        cooldownSeconds: TimeInterval = LocalAIBubbleProvider.perKeyCooldownSeconds,
        timeoutSeconds: TimeInterval = LocalAIBubbleProvider.requestTimeoutSeconds,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self._isEnabled = isEnabled
        self._status = isEnabled ? .unavailable : .disabled
        self.preferredModel = preferredModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = baseURL
        self.injectedSession = session
        self.injectedTransport = transport
        self.cooldownSeconds = max(0, cooldownSeconds)
        self.timeoutSeconds = max(0.05, timeoutSeconds)
        self.nowProvider = nowProvider
    }

    deinit {
        lock.lock()
        let task = activeTask
        activeTask = nil
        let session = lazySession
        lazySession = nil
        lock.unlock()

        task?.cancel()
        session?.invalidateAndCancel()
    }

    /// Strictly synchronous O(1) dictionary lookup from the in-memory pre-warmed cache.
    /// Returns `nil` immediately when disabled, during Gaming Mode, or on cache miss. Never blocks or triggers I/O.
    public func phrase(for context: BubbleContext) -> String? {
        if context.isRemoteGamingMode {
            return nil
        }

        let now = nowProvider()
        let exactKey = Self.cacheKey(for: context)
        let broadKey = Self.broadCacheKey(for: context)

        lock.lock()
        guard _isEnabled else {
            lock.unlock()
            return nil
        }

        if var entry = cache[exactKey] {
            entry.lastAccessedAt = now
            cache[exactKey] = entry
            lock.unlock()
            return entry.phrase
        }

        if var entry = cache[broadKey] {
            entry.lastAccessedAt = now
            cache[broadKey] = entry
            lock.unlock()
            return entry.phrase
        }

        lock.unlock()
        return nil
    }

    /// Evaluates all hardware, privacy, Gaming Mode, cooldown, and endpoint circuit breakers,
    /// then asynchronously pre-warms one concise phrase in a `.background` Task if eligible.
    public func schedulePrewarmIfEligible(context: BubbleContext) {
        let now = nowProvider()
        let key = Self.cacheKey(for: context)

        lock.lock()
        guard _isEnabled else {
            _status = .disabled
            lock.unlock()
            return
        }

        if context.isRemoteGamingMode {
            _status = .pausedHardwareBudget(reason: "Gaming Mode")
            lock.unlock()
            return
        }

        let activeRemoteURL = remoteBaseURL
        let activeRemoteToken = remoteAuthToken

        if activeRemoteURL != nil {
            if context.isLowPowerMode {
                _status = .pausedHardwareBudget(reason: "Low Power Mode")
                lock.unlock()
                return
            }
        } else {
            if let pauseReason = Self.hardwareBudgetPauseReason(for: context) {
                _status = .pausedHardwareBudget(reason: pauseReason)
                lock.unlock()
                return
            }

            guard Self.isLocalhostURL(baseURL) else {
                _status = .unavailable
                lock.unlock()
                return
            }
        }

        guard !context.bubbleKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lock.unlock()
            return
        }

        if inFlightKeys.contains(key) || activeTask != nil {
            lock.unlock()
            return
        }

        if let lastAttempt = lastFetchAttempt[key],
           now.timeIntervalSince(lastAttempt) < cooldownSeconds {
            lock.unlock()
            return
        }

        lastFetchAttempt[key] = now
        inFlightKeys.insert(key)

        let transport = resolveTransportLocked()
        let cachedModel = discoveredModel

        let task = Task<Void, Never>(priority: .background) { [weak self] in
            guard let self else { return }
            await self.runPrewarm(
                context: context,
                cacheKey: key,
                knownModel: cachedModel,
                remoteURL: activeRemoteURL,
                remoteToken: activeRemoteToken,
                transport: transport
            )
        }
        activeTask = task
        lock.unlock()
    }

    /// Clears all in-memory pre-warmed phrases and per-key cooldown timestamps.
    public func clearCache() {
        lock.withLock {
            cache.removeAll()
            lastFetchAttempt.removeAll()
        }
    }

    /// Awaits completion of any currently active background pre-warm task (primarily for deterministic tests).
    public func waitForActivePrewarm() async {
        let task = currentActiveTask()
        await task?.value
    }

    // MARK: - Pre-warm Execution

    private func runPrewarm(
        context: BubbleContext,
        cacheKey: String,
        knownModel: String?,
        remoteURL: URL?,
        remoteToken: String?,
        transport: @escaping Transport
    ) async {
        defer {
            finishPrewarm(cacheKey: cacheKey)
        }

        guard !Task.isCancelled else { return }

        if let remoteURL {
            do {
                let remoteResult = try await generateRemotePhrase(
                    remoteURL: remoteURL,
                    authToken: remoteToken,
                    context: context,
                    transport: transport
                )
                guard !Task.isCancelled else { return }

                switch remoteResult {
                case .gamingMode:
                    recordRemoteGamingMode()
                    return
                case .phrase(let raw):
                    if let sanitized = Self.sanitizePhrase(raw, maxLength: Self.maxPhraseLength) {
                        recordRemotePrewarmSuccess(phrase: sanitized, cacheKey: cacheKey)
                        return
                    }
                case .unavailable:
                    break
                }
            } catch {
                // Fall back silently to localhost Ollama if hardware budget permits.
            }

            guard !Task.isCancelled else { return }

            if let pauseReason = Self.hardwareBudgetPauseReason(for: context) {
                setStatusIfEnabled(.pausedHardwareBudget(reason: pauseReason))
                return
            }

            guard Self.isLocalhostURL(baseURL) else {
                recordPrewarmFailure()
                return
            }
        }

        do {
            let model: String
            if let knownModel, !knownModel.isEmpty {
                model = knownModel
            } else {
                guard let resolvedModel = try await discoverLocalModel(transport: transport) else {
                    setStatusIfEnabled(.unavailable)
                    return
                }
                model = resolvedModel
            }

            guard !Task.isCancelled else { return }

            let prompt = Self.buildSanitizedPrompt(for: context)
            guard let rawResponse = try await generatePhrase(
                model: model,
                prompt: prompt,
                transport: transport
            ) else {
                return
            }

            guard let sanitized = Self.sanitizePhrase(rawResponse, maxLength: Self.maxPhraseLength) else {
                return
            }

            recordPrewarmSuccess(phrase: sanitized, model: model, cacheKey: cacheKey)
        } catch {
            // Connection refused, timeout, or non-200 HTTP simply keeps static fallback active silently.
            recordPrewarmFailure()
        }
    }

    private enum RemotePhraseOutcome {
        case gamingMode
        case phrase(String)
        case unavailable
    }

    private func generateRemotePhrase(
        remoteURL: URL,
        authToken: String?,
        context: BubbleContext,
        transport: @escaping Transport
    ) async throws -> RemotePhraseOutcome {
        let endpoint = remoteURL
            .appendingPathComponent("v1")
            .appendingPathComponent("bubble")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.remoteRequestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authToken, !authToken.isEmpty {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }

        let payload = RemoteBubbleRequestBody(
            characterID: context.characterID,
            characterDisplayName: context.characterDisplayName,
            bubbleKey: context.bubbleKey,
            appCategory: context.appCategory.rawValue,
            currentHour: context.currentHour,
            isPluggedIn: context.isPluggedIn,
            batteryPercentage: context.batteryPercentage,
            isLowPowerMode: context.isLowPowerMode,
            cpuUsagePercent: context.cpuUsagePercent,
            thermal: context.thermal.rawValue,
            continuousActiveMinutes: context.continuousActiveMinutes,
            remoteGPUUsagePercent: context.remoteGPUUsagePercent,
            lateNightStreakDays: context.lateNightStreakDays
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await performWithTimeout(
            request: request,
            timeout: Self.remoteRequestTimeoutSeconds,
            transport: transport
        )
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return .unavailable
        }

        let decoded = try JSONDecoder().decode(RemoteBubbleResponse.self, from: data)
        if decoded.status?.lowercased() == "gaming_mode" {
            return .gamingMode
        }
        if let phrase = decoded.phrase, !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .phrase(phrase)
        }
        return .unavailable
    }

    private func currentActiveTask() -> Task<Void, Never>? {
        lock.withLock { activeTask }
    }

    private func finishPrewarm(cacheKey: String) {
        lock.withLock {
            inFlightKeys.remove(cacheKey)
            activeTask = nil
        }
    }

    private func recordRemotePrewarmSuccess(phrase: String, cacheKey: String) {
        let now = nowProvider()
        lock.withLock {
            if _isEnabled {
                lastRemoteSucceeded = true
                _status = .readyRemoteServer
                insertCacheEntryLocked(phrase: phrase, for: cacheKey, now: now)
            }
        }
    }

    private func recordRemoteGamingMode() {
        lock.withLock {
            if _isEnabled {
                _status = .pausedHardwareBudget(reason: "Gaming Mode")
            }
        }
    }

    private func recordPrewarmSuccess(phrase: String, model: String, cacheKey: String) {
        let now = nowProvider()
        lock.withLock {
            if _isEnabled {
                lastRemoteSucceeded = false
                discoveredModel = model
                _status = .readyLocalOllama(model: model)
                insertCacheEntryLocked(phrase: phrase, for: cacheKey, now: now)
            }
        }
    }

    private func recordPrewarmFailure() {
        lock.withLock {
            if _isEnabled {
                lastRemoteSucceeded = false
                discoveredModel = nil
                _status = .unavailable
            }
        }
    }

    private func discoverLocalModel(transport: @escaping Transport) async throws -> String? {
        let tagsURL = baseURL.appendingPathComponent("api/tags")
        var request = URLRequest(url: tagsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutSeconds

        let (data, response) = try await performWithTimeout(request: request, transport: transport)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }

        let decoded = try JSONDecoder().decode(TagsResponse.self, from: data)
        let modelNames = (decoded.models ?? []).map(\.name).filter { !$0.isEmpty }
        guard !modelNames.isEmpty else { return nil }

        if let preferredModel, !preferredModel.isEmpty,
           let matched = modelNames.first(where: { $0 == preferredModel || $0.hasPrefix("\(preferredModel):") }) {
            return matched
        }

        let lightweightPrefixes = ["llama3.2", "qwen2.5", "phi3", "gemma2", "mistral"]
        for prefix in lightweightPrefixes {
            if let match = modelNames.first(where: { $0.lowercased().hasPrefix(prefix) }) {
                return match
            }
        }

        return modelNames[0]
    }

    private func generatePhrase(
        model: String,
        prompt: String,
        transport: @escaping Transport
    ) async throws -> String? {
        let generateURL = baseURL.appendingPathComponent("api/generate")
        var request = URLRequest(url: generateURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload = GenerateRequestBody(
            model: model,
            prompt: prompt,
            stream: false,
            options: .init(num_predict: 16, temperature: 0.7)
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await performWithTimeout(request: request, transport: transport)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }

        let decoded = try JSONDecoder().decode(GenerateResponse.self, from: data)
        return decoded.response
    }

    private func performWithTimeout(
        request: URLRequest,
        timeout: TimeInterval? = nil,
        transport: @escaping Transport
    ) async throws -> (Data, URLResponse) {
        let effectiveTimeout = max(0.05, timeout ?? timeoutSeconds)
        let limitNanoseconds = UInt64(effectiveTimeout * 1_000_000_000)
        return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask(priority: .background) {
                try await transport(request)
            }
            group.addTask(priority: .background) {
                try await Task.sleep(nanoseconds: limitNanoseconds)
                throw URLError(.timedOut)
            }
            guard let first = try await group.next() else {
                group.cancelAll()
                throw URLError(.timedOut)
            }
            group.cancelAll()
            return first
        }
    }

    // MARK: - Helpers

    private func setStatusIfEnabled(_ newStatus: BackendStatus) {
        lock.lock()
        if _isEnabled {
            _status = newStatus
        }
        lock.unlock()
    }

    private func insertCacheEntryLocked(phrase: String, for key: String, now: Date) {
        if cache[key] == nil, cache.count >= Self.maxCacheEntries {
            if let oldestKey = cache.min(by: { $0.value.lastAccessedAt < $1.value.lastAccessedAt })?.key {
                cache.removeValue(forKey: oldestKey)
            }
        }
        cache[key] = CacheEntry(phrase: phrase, createdAt: now, lastAccessedAt: now)
    }

    private func resolveTransportLocked() -> Transport {
        if let injectedTransport {
            return injectedTransport
        }
        let session: URLSession
        if let injectedSession {
            session = injectedSession
        } else if let existing = lazySession {
            session = existing
        } else {
            let config = URLSessionConfiguration.ephemeral
            let maxTimeout = max(timeoutSeconds, Self.remoteRequestTimeoutSeconds)
            config.timeoutIntervalForRequest = maxTimeout
            config.timeoutIntervalForResource = maxTimeout
            config.waitsForConnectivity = false
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieStorage = nil
            let created = URLSession(configuration: config)
            lazySession = created
            session = created
        }
        return { request in
            try await session.data(for: request)
        }
    }

    private static func hardwareBudgetPauseReason(for context: BubbleContext) -> String? {
        if context.isLowPowerMode {
            return "Low Power Mode"
        }
        if !context.isPluggedIn && context.batteryPercentage < minUnpluggedBatteryPercent {
            return "Battery below \(minUnpluggedBatteryPercent)%"
        }
        if context.cpuUsagePercent > maxAllowedCPUPercent {
            return "High CPU load"
        }
        if context.thermal != .nominal {
            return "Elevated thermal state"
        }
        return nil
    }

    private static func normalizedServerURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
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

    private static func isLocalhostURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    private static func cacheKey(for context: BubbleContext) -> String {
        let sessionBucket = max(0, context.continuousActiveMinutes) / 30
        let lateStreakFlag = context.lateNightStreakDays > 1 ? 1 : 0
        return "\(context.characterID)|\(context.bubbleKey)|\(context.appCategory.rawValue)|s\(sessionBucket)|n\(lateStreakFlag)"
    }

    private static func broadCacheKey(for context: BubbleContext) -> String {
        "\(context.characterID)|\(context.bubbleKey)"
    }

    private static func buildSanitizedPrompt(for context: BubbleContext) -> String {
        let timeOfDay: String
        switch context.currentHour {
        case 5..<12: timeOfDay = "morning"
        case 12..<17: timeOfDay = "afternoon"
        case 17..<22: timeOfDay = "evening"
        default: timeOfDay = "late night"
        }
        let gpuLoadPercent = Int(context.remoteGPUUsagePercent.rounded())
        return """
        You are \(context.characterDisplayName), a tiny playful desktop companion.
        Event tag: \(context.bubbleKey). App category: \(context.appCategory.rawValue). Time: \(timeOfDay).
        Continuous active minutes: \(context.continuousActiveMinutes). Remote GPU usage: \(gpuLoadPercent)%. Late-night streak days: \(context.lateNightStreakDays).
        Reply with ONE fresh 3-6 word in-character one-liner for a comic speech bubble, plain text only, no quotes, no hashtags, max \(maxPhraseLength) characters.
        """
    }

    /// Cleans LLM text into a single concise comic bubble line strictly `<= maxLength` characters.
    public static func sanitizePhrase(_ raw: String, maxLength: Int = LocalAIBubbleProvider.maxPhraseLength) -> String? {
        let firstLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""

        let quoteTrimSet = CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}`")
        let unquoted = firstLine.trimmingCharacters(in: quoteTrimSet)
        let collapsed = unquoted
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > maxLength else { return collapsed }

        let prefix = String(collapsed.prefix(maxLength))
        if let lastSpace = prefix.lastIndex(of: " "),
           prefix.distance(from: prefix.startIndex, to: lastSpace) >= max(8, maxLength / 2) {
            return String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
