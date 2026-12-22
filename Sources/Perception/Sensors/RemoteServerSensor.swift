import Foundation
import MacAndChibiCore

/// Periodically polls an optional paired remote worker machine's `/health` endpoint
/// to observe GPU load, active jobs, and gaming mode transitions.
@MainActor
public final class RemoteServerSensor {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private struct HealthPayload: Decodable {
        let gpuUtilizationPercent: Double?
        let gamingMode: Bool?
        let activeJobName: String?
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        func set(_ newTask: Task<Void, Never>?) {
            lock.lock()
            let old = task
            task = newTask
            lock.unlock()
            old?.cancel()
        }

        func cancel() {
            set(nil)
        }
    }

    private static let normalPollInterval: TimeInterval = 8.0
    private static let lowPowerPollInterval: TimeInterval = 20.0
    private static let maxPollDeltaSeconds: TimeInterval = 30.0
    private static let highGPUThresholdPercent: Double = 70.0
    private static let coolGPUThresholdPercent: Double = 25.0
    private static let minSustainedJobSeconds: TimeInterval = 12.0

    public var onEvent: ((MacEvent) -> Void)?
    public private(set) var currentState: RemoteServerState = RemoteServerState()

    private let transport: Transport
    private let taskBox = TaskBox()

    private var preferences: DropToDoPreferences = DropToDoPreferences()
    private var isLowPowerMode = false
    private var isRunning = false
    private var configGeneration: UInt64 = 0

    private var lastPollTime: Date?
    private var sustainedHighGPUSeconds: TimeInterval = 0
    private var lastActiveJobName: String?
    private var hasObservedBaseline = false
    private var previousGamingMode = false

    public init(transport: Transport? = nil) {
        if let transport {
            self.transport = transport
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 6.0
            configuration.timeoutIntervalForResource = 6.0
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: configuration)
            self.transport = { request in
                try await session.data(for: request)
            }
        }
    }

    deinit {
        taskBox.cancel()
    }

    public func configure(_ prefs: DropToDoPreferences) {
        let oldURL = Self.normalizedHealthURL(from: preferences.serverURL)
        let newURL = Self.normalizedHealthURL(from: prefs.serverURL)
        let oldEnabled = preferences.enabled && preferences.enableRemoteServerSensing && oldURL != nil
        let newEnabled = prefs.enabled && prefs.enableRemoteServerSensing && newURL != nil
        let endpointChanged = (oldURL != newURL) || (oldEnabled != newEnabled)

        preferences = prefs

        if endpointChanged {
            configGeneration &+= 1
            resetTrackingState()
        }

        if isRunning {
            restartPollLoopIfNeeded()
        }
    }

    public func setLowPowerMode(_ enabled: Bool) {
        isLowPowerMode = enabled
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        restartPollLoopIfNeeded()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        configGeneration &+= 1
        taskBox.cancel()
        resetTrackingState()
    }

    /// Executes a single poll cycle against `<normalizedBaseURL>/health`.
    public func pollOnce(now: Date = Date()) async {
        guard preferences.enabled,
              preferences.enableRemoteServerSensing,
              let healthURL = Self.normalizedHealthURL(from: preferences.serverURL)
        else {
            resetTrackingState()
            return
        }

        var request = URLRequest(url: healthURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 6.0

        let trimmedToken = preferences.authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        }

        let requestGeneration = configGeneration
        do {
            let (data, response) = try await transport(request)
            guard requestGeneration == configGeneration else { return }

            if let httpResponse = response as? HTTPURLResponse,
               !(200...299).contains(httpResponse.statusCode) {
                applyUnreachable(now: now)
                return
            }

            let payload = try JSONDecoder().decode(HealthPayload.self, from: data)
            applyReachablePayload(payload, now: now)
        } catch {
            guard requestGeneration == configGeneration else { return }
            applyUnreachable(now: now)
        }
    }

    // MARK: - State Transitions

    private func applyReachablePayload(_ payload: HealthPayload, now: Date) {
        let rawGPU = payload.gpuUtilizationPercent ?? 0
        let gpuPercent: Double
        if rawGPU.isFinite {
            gpuPercent = min(max(rawGPU, 0), 100)
        } else {
            gpuPercent = 0
        }

        let isGamingMode = payload.gamingMode ?? false
        let trimmedJob = payload.activeJobName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeJobName = (trimmedJob?.isEmpty == false) ? trimmedJob : nil

        var eventsToEmit: [MacEvent] = []

        if hasObservedBaseline {
            if isGamingMode != previousGamingMode {
                eventsToEmit.append(.remoteServerGamingModeChanged(isGaming: isGamingMode))
            }
        } else {
            hasObservedBaseline = true
        }
        previousGamingMode = isGamingMode

        let deltaSeconds: TimeInterval
        if let lastPollTime {
            deltaSeconds = min(max(now.timeIntervalSince(lastPollTime), 0), Self.maxPollDeltaSeconds)
        } else {
            deltaSeconds = 0
        }
        lastPollTime = now

        if isGamingMode {
            sustainedHighGPUSeconds = 0
            lastActiveJobName = nil
        } else if gpuPercent >= Self.highGPUThresholdPercent {
            sustainedHighGPUSeconds += deltaSeconds
            if let activeJobName {
                lastActiveJobName = activeJobName
            }
        } else if gpuPercent < Self.coolGPUThresholdPercent {
            if sustainedHighGPUSeconds >= Self.minSustainedJobSeconds {
                let completedDuration = sustainedHighGPUSeconds
                let completedJob = lastActiveJobName ?? activeJobName
                eventsToEmit.append(
                    .remoteServerJobFinished(jobName: completedJob, durationSeconds: completedDuration)
                )
            }
            sustainedHighGPUSeconds = 0
            lastActiveJobName = nil
        }

        currentState = RemoteServerState(
            isReachable: true,
            gpuUtilizationPercent: gpuPercent,
            sustainedHighGPUSeconds: sustainedHighGPUSeconds,
            isGamingMode: isGamingMode,
            activeJobName: activeJobName
        )

        for event in eventsToEmit {
            onEvent?(event)
        }
    }

    private func applyUnreachable(now: Date) {
        lastPollTime = now
        sustainedHighGPUSeconds = 0
        lastActiveJobName = nil
        currentState = RemoteServerState(
            isReachable: false,
            gpuUtilizationPercent: 0,
            sustainedHighGPUSeconds: 0,
            isGamingMode: false,
            activeJobName: nil
        )
    }

    private func resetTrackingState() {
        lastPollTime = nil
        sustainedHighGPUSeconds = 0
        lastActiveJobName = nil
        hasObservedBaseline = false
        previousGamingMode = false
        currentState = RemoteServerState()
    }

    private func restartPollLoopIfNeeded() {
        taskBox.cancel()

        guard isRunning,
              preferences.enabled,
              preferences.enableRemoteServerSensing,
              Self.normalizedHealthURL(from: preferences.serverURL) != nil
        else {
            return
        }

        let task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRunning else { break }
                await self.pollOnce()
                guard !Task.isCancelled, self.isRunning else { break }
                let interval = self.isLowPowerMode ? Self.lowPowerPollInterval : Self.normalPollInterval
                let nanoseconds = UInt64(interval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
        }
        taskBox.set(task)
    }

    // MARK: - URL Normalization

    private static func normalizedHealthURL(from raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }

        let endpointString = trimmed.lowercased().hasSuffix("/health")
            ? trimmed
            : "\(trimmed)/health"

        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return url
    }
}
