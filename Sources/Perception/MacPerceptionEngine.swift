import Foundation
import AppKit
import MacAndChibiCore

/// Layer 1 coordinator aggregating all native macOS sensors & shared brokers into WorldState snapshots.
/// Runs at 1.0 Hz normally and relaxes to 2.5s cadence when Low Power Mode is active (S31).
@MainActor
public final class MacPerceptionEngine {
    public var onWorldUpdate: ((WorldState) -> Void)?
    public private(set) var currentState: WorldState

    private static let normalTickInterval: TimeInterval = 1.0
    private static let lowPowerTickInterval: TimeInterval = 2.5
    private static let tickTimerTolerance: TimeInterval = 0.25

    private let windowSnapshotBroker = WindowSnapshotBroker()
    private let hidSystemMonitor = HIDSystemMonitor()

    private let powerSensor = PowerSensor()
    private let performanceSensor = PerformanceSensor()
    private let windowSensor = WindowSensor()
    private let screenShareSensor = ScreenShareSensor()
    private let connectivitySensor = ConnectivitySensor()
    private let activitySensor = ActivitySensor()
    private let systemEventsSensor: SystemEventsSensor
    private let rhythmSensor: RhythmSensor
    private let webhookSensor = WebhookEventSensor()
    private let remoteServerSensor = RemoteServerSensor()

    private final class CleanupState: @unchecked Sendable {
        private let lock = NSLock()
        private var tickTimer: Timer?
        private var screenParametersObserver: NSObjectProtocol?

        func setTickTimer(_ timer: Timer?) {
            lock.lock()
            let old = tickTimer
            tickTimer = timer
            lock.unlock()
            old?.invalidate()
        }

        func setScreenParametersObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let old = screenParametersObserver
            screenParametersObserver = observer
            lock.unlock()
            if let old {
                NotificationCenter.default.removeObserver(old)
            }
        }

        func invalidateAll() {
            lock.lock()
            let timer = tickTimer
            let observer = screenParametersObserver
            tickTimer = nil
            screenParametersObserver = nil
            lock.unlock()

            timer?.invalidate()
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    private var isRunning = false
    private var isTickInFlight = false
    private var needsFollowUpTick = false
    private var tickGeneration: UInt64 = 0
    private var currentTickInterval: TimeInterval?
    private var pendingEvents: [MacEvent] = []
    private let cleanupState = CleanupState()

    public init() {
        self.systemEventsSensor = SystemEventsSensor(hidMonitor: hidSystemMonitor)
        self.rhythmSensor = RhythmSensor(hidMonitor: hidSystemMonitor)
        self.currentState = WorldState()
        wireSensorEvents()
    }

    deinit {
        cleanupState.invalidateAll()
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        tickGeneration &+= 1
        isTickInFlight = false
        needsFollowUpTick = false

        // Start shared brokers first so sensors have live HID and running-app state immediately.
        windowSnapshotBroker.start()
        hidSystemMonitor.start()

        powerSensor.start()
        performanceSensor.start()
        connectivitySensor.start()
        activitySensor.start()
        systemEventsSensor.start()
        rhythmSensor.start()
        remoteServerSensor.setLowPowerMode(powerSensor.isLowPowerModeEnabled)
        webhookSensor.start()
        remoteServerSensor.start()

        let screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.windowSensor.invalidateScreenCache()
                self.scheduleAsyncTick()
            }
        }
        cleanupState.setScreenParametersObserver(screenObserver)

        // Immediate synchronous baseline tick so currentState is ready on start().
        let initialWindowList = windowSnapshotBroker.fetchSnapshotSync()
        completeTick(windowListSnapshot: initialWindowList)

        let targetInterval = powerSensor.isLowPowerModeEnabled
            ? Self.lowPowerTickInterval
            : Self.normalTickInterval
        configureTickTimer(interval: targetInterval)
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        tickGeneration &+= 1
        isTickInFlight = false
        needsFollowUpTick = false
        currentTickInterval = nil

        cleanupState.invalidateAll()

        powerSensor.stop()
        performanceSensor.stop()
        connectivitySensor.stop()
        activitySensor.stop()
        systemEventsSensor.stop()
        rhythmSensor.stop()
        webhookSensor.stop()
        remoteServerSensor.stop()
        windowSensor.invalidateScreenCache()

        windowSnapshotBroker.stop()
        hidSystemMonitor.stop()

        pendingEvents.removeAll()
    }

    public func ignoreNextClipboardChange() {
        activitySensor.ignoreNextClipboardChange()
    }

    public func recordUserInteraction(_ event: MacEvent) {
        enqueueEvent(event)
    }

    public func updatePreferences(_ preferences: CompanionPreferences) {
        webhookSensor.configure(preferences.webhook)
        remoteServerSensor.configure(preferences.dropToDo)
    }

    private func wireSensorEvents() {
        let handler: (MacEvent) -> Void = { [weak self] event in
            self?.enqueueEvent(event)
        }
        powerSensor.onEvent = handler
        performanceSensor.onEvent = handler
        connectivitySensor.onEvent = handler
        activitySensor.onEvent = handler
        systemEventsSensor.onEvent = handler
        rhythmSensor.onEvent = handler
        webhookSensor.onEvent = handler
        remoteServerSensor.onEvent = handler

        powerSensor.onLowPowerModeChanged = { [weak self] isLowPower in
            guard let self, self.isRunning else { return }
            self.remoteServerSensor.setLowPowerMode(isLowPower)
            let targetInterval = isLowPower ? Self.lowPowerTickInterval : Self.normalTickInterval
            self.configureTickTimer(interval: targetInterval)
            self.scheduleAsyncTick()
        }
    }

    private func configureTickTimer(interval: TimeInterval) {
        guard isRunning else { return }
        if currentTickInterval == interval { return }
        currentTickInterval = interval

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleAsyncTick()
            }
        }
        timer.tolerance = Self.tickTimerTolerance
        RunLoop.main.add(timer, forMode: .common)
        cleanupState.setTickTimer(timer)
    }

    private func enqueueEvent(_ event: MacEvent) {
        if pendingEvents.count >= 256 {
            pendingEvents.removeFirst(pendingEvents.count - 255)
        }
        pendingEvents.append(event)
    }

    private func scheduleAsyncTick() {
        guard isRunning else { return }
        if isTickInFlight {
            needsFollowUpTick = true
            return
        }

        isTickInFlight = true
        let generation = tickGeneration

        Task { @MainActor [weak self] in
            guard let self else { return }
            let windowListSnapshot = await self.windowSnapshotBroker.fetchSnapshotAsync()
            guard self.isRunning, self.tickGeneration == generation else {
                self.isTickInFlight = false
                self.needsFollowUpTick = false
                return
            }

            self.completeTick(windowListSnapshot: windowListSnapshot)
            self.isTickInFlight = false

            if self.needsFollowUpTick {
                self.needsFollowUpTick = false
                self.scheduleAsyncTick()
            }
        }
    }

    private func completeTick(windowListSnapshot: WindowListSnapshot) {
        guard isRunning else { return }

        let now = Date()
        let power = powerSensor.sample(now: now)
        let isLowPowerModeEnabled = powerSensor.isLowPowerModeEnabled
        remoteServerSensor.setLowPowerMode(isLowPowerModeEnabled)
        let expectedInterval = isLowPowerModeEnabled
            ? Self.lowPowerTickInterval
            : Self.normalTickInterval
        if currentTickInterval != expectedInterval {
            configureTickTimer(interval: expectedInterval)
        }

        let performance = performanceSensor.sample(now: now)
        let windowSnapshot = windowSensor.sample(
            rawWindows: windowListSnapshot.rawWindows,
            appsByPID: windowListSnapshot.appsSnapshot,
            now: now
        )
        let isScreenSharingActive = screenShareSensor.sample(
            rawWindows: windowListSnapshot.rawWindows,
            appsByPID: windowListSnapshot.appsSnapshot
        )
        let isCameraOrMicActive = screenShareSensor.sampleCameraOrMicActive()
        let isWiFiConnected = connectivitySensor.isWiFiConnected
        let isMusicPlaying = activitySensor.isMusicPlaying
        let systemSnapshot = systemEventsSensor.sample(now: now)
        let rhythmSnapshot = rhythmSensor.sample(now: now)

        let events = pendingEvents
        pendingEvents.removeAll(keepingCapacity: true)

        let snapshot = WorldState(
            timestamp: now,
            screen: windowSnapshot.screen,
            allScreens: windowSnapshot.allScreens,
            power: power,
            cpuUsagePercent: performance.cpuUsagePercent,
            sustainedHighCPUSeconds: performance.sustainedHighCPUSeconds,
            thermal: performance.thermal,
            isFullScreenActive: windowSnapshot.isFullScreenActive,
            isScreenSharingActive: isScreenSharingActive,
            isCameraOrMicActive: isCameraOrMicActive,
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            isFocusModeActive: systemSnapshot.isFocusModeActive,
            isDeepWorkTyping: systemSnapshot.isDeepWorkTyping,
            isWiFiConnected: isWiFiConnected,
            isMusicPlaying: isMusicPlaying,
            isUniversalMediaPlaying: systemSnapshot.isUniversalMediaPlaying,
            frontmostAppCategory: windowSnapshot.frontmostAppCategory,
            frontmostBundleID: windowSnapshot.frontmostBundleID,
            idleSeconds: rhythmSnapshot.idleSeconds,
            continuousActiveSeconds: rhythmSnapshot.continuousActiveSeconds,
            currentHour: rhythmSnapshot.currentHour,
            isDarkMode: systemSnapshot.isDarkMode,
            outputVolume: systemSnapshot.outputVolume,
            isMuted: systemSnapshot.isMuted,
            isCapsLockOn: systemSnapshot.isCapsLockOn,
            capsLockTypingSeconds: systemSnapshot.capsLockTypingSeconds,
            windows: windowSnapshot.windows,
            searchBarFrame: windowSnapshot.searchBarFrame,
            mouseLocation: NSEvent.mouseLocation,
            recentEvents: events,
            remoteServer: remoteServerSensor.currentState
        )

        currentState = snapshot
        onWorldUpdate?(snapshot)
    }
}
