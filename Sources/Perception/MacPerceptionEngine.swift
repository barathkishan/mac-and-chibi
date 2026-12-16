import Foundation
import AppKit
import MacAndChibiCore

/// Layer 1 coordinator aggregating all 8 native macOS sensors into 1 Hz WorldState snapshots.
@MainActor
public final class MacPerceptionEngine {
    public var onWorldUpdate: ((WorldState) -> Void)?
    public private(set) var currentState: WorldState

    private let powerSensor = PowerSensor()
    private let performanceSensor = PerformanceSensor()
    private let windowSensor = WindowSensor()
    private let screenShareSensor = ScreenShareSensor()
    private let connectivitySensor = ConnectivitySensor()
    private let activitySensor = ActivitySensor()
    private let systemEventsSensor = SystemEventsSensor()
    private let rhythmSensor = RhythmSensor()

    private final class CleanupState: @unchecked Sendable {
        private let lock = NSLock()
        var tickTimer: Timer?
        var screenParametersObserver: NSObjectProtocol?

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
    private var pendingEvents: [MacEvent] = []
    private let cleanupState = CleanupState()

    public init() {
        self.currentState = WorldState()
        wireSensorEvents()
    }

    deinit {
        cleanupState.invalidateAll()
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true

        powerSensor.start()
        performanceSensor.start()
        connectivitySensor.start()
        activitySensor.start()
        systemEventsSensor.start()
        rhythmSensor.start()

        let screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitTick()
            }
        }
        cleanupState.setScreenParametersObserver(screenObserver)

        emitTick()

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        cleanupState.setTickTimer(timer)
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false

        cleanupState.invalidateAll()

        powerSensor.stop()
        performanceSensor.stop()
        connectivitySensor.stop()
        activitySensor.stop()
        systemEventsSensor.stop()
        rhythmSensor.stop()

        pendingEvents.removeAll()
    }

    public func ignoreNextClipboardChange() {
        activitySensor.ignoreNextClipboardChange()
    }

    public func recordUserInteraction(_ event: MacEvent) {
        enqueueEvent(event)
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
    }

    private func enqueueEvent(_ event: MacEvent) {
        if pendingEvents.count >= 256 {
            pendingEvents.removeFirst(pendingEvents.count - 255)
        }
        pendingEvents.append(event)
    }

    private func emitTick() {
        guard isRunning else { return }

        let now = Date()
        let power = powerSensor.sample()
        let performance = performanceSensor.sample(now: now)
        let windowSnapshot = windowSensor.sample(now: now)
        let isScreenSharingActive = screenShareSensor.sample()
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
            isDeepWorkTyping: systemSnapshot.isDeepWorkTyping,
            isWiFiConnected: isWiFiConnected,
            isMusicPlaying: isMusicPlaying,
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
            recentEvents: events
        )

        currentState = snapshot
        onWorldUpdate?(snapshot)
    }
}
