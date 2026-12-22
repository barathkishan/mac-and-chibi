import Foundation
import IOKit.ps
import MacAndChibiCore

/// Monitors battery capacity, AC charger state, full-charge transitions via IOKit.ps (S1–S4),
/// and Low Power Mode state via ProcessInfo (S31).
@MainActor
internal final class PowerSensor {
    private final class CallbackContext: @unchecked Sendable {
        weak var sensor: PowerSensor?

        init(_ sensor: PowerSensor) {
            self.sensor = sensor
        }
    }

    private final class CleanupHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var source: CFRunLoopSource?
        private var retainedContext: UnsafeMutableRawPointer?
        private var lowPowerObserver: NSObjectProtocol?

        func install(source: CFRunLoopSource, contextPointer: UnsafeMutableRawPointer) {
            lock.lock()
            self.source = source
            self.retainedContext = contextPointer
            lock.unlock()
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        func setLowPowerObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = lowPowerObserver
            lowPowerObserver = observer
            lock.unlock()

            if let previous {
                NotificationCenter.default.removeObserver(previous)
            }
        }

        func invalidate() {
            lock.lock()
            let currentSource = source
            let contextPointer = retainedContext
            let currentObserver = lowPowerObserver
            source = nil
            retainedContext = nil
            lowPowerObserver = nil
            lock.unlock()

            if let currentObserver {
                NotificationCenter.default.removeObserver(currentObserver)
            }

            if let currentSource {
                CFRunLoopSourceInvalidate(currentSource)
                CFRunLoopRemoveSource(CFRunLoopGetMain(), currentSource, .commonModes)
            }

            if let contextPointer {
                // Release after any already-queued main-runloop notification blocks drain.
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                    Unmanaged<CallbackContext>.fromOpaque(contextPointer).release()
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }

    private static let staleCacheInterval: TimeInterval = 30.0

    var onEvent: ((MacEvent) -> Void)?
    var onLowPowerModeChanged: ((Bool) -> Void)?

    /// S31: Live macOS Low Power Mode flag.
    var isLowPowerModeEnabled: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private var isRunning = false
    private var previousState: PowerState?
    private var cachedState: PowerState?
    private var lastUpdated: Date?
    private var notifiedFullForCurrentCycle = false
    private let cleanupHandle = CleanupHandle()

    init() {}

    deinit {
        cleanupHandle.invalidate()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let now = Date()
        let baseline = Self.readSystemPowerState()
        previousState = baseline
        cachedState = baseline
        lastUpdated = now
        notifiedFullForCurrentCycle = baseline.hasBattery && baseline.isPluggedIn && baseline.percentage >= 100

        let context = CallbackContext(self)
        let contextPointer = Unmanaged.passRetained(context).toOpaque()
        let callback: IOPowerSourceCallbackType = { rawContext in
            guard let rawContext else { return }
            let box = Unmanaged<CallbackContext>.fromOpaque(rawContext).takeUnretainedValue()
            Task { @MainActor in
                box.sensor?.refreshState(now: Date())
            }
        }

        if let runLoopSource = IOPSNotificationCreateRunLoopSource(callback, contextPointer)?.takeRetainedValue() {
            cleanupHandle.install(source: runLoopSource, contextPointer: contextPointer)
        } else {
            Unmanaged<CallbackContext>.fromOpaque(contextPointer).release()
        }

        let powerStateObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.onLowPowerModeChanged?(isLowPower)
            }
        }
        cleanupHandle.setLowPowerObserver(powerStateObserver)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        cleanupHandle.invalidate()
        cachedState = nil
        lastUpdated = nil
    }

    func sample(now: Date = Date()) -> PowerState {
        if let cachedState,
           let lastUpdated,
           now.timeIntervalSince(lastUpdated) <= Self.staleCacheInterval {
            return cachedState
        }
        return refreshState(now: now)
    }

    @discardableResult
    private func refreshState(now: Date = Date()) -> PowerState {
        let current = Self.readSystemPowerState()
        cachedState = current
        lastUpdated = now
        defer { previousState = current }

        guard current.hasBattery else {
            notifiedFullForCurrentCycle = false
            return current
        }

        if !current.isPluggedIn || current.percentage < 99 {
            notifiedFullForCurrentCycle = false
        }

        guard let prev = previousState else {
            notifiedFullForCurrentCycle = current.isPluggedIn && current.percentage >= 100
            return current
        }

        if !prev.isPluggedIn && current.isPluggedIn {
            onEvent?(.chargerConnected)
        }

        if current.isPluggedIn && current.percentage >= 100 && !notifiedFullForCurrentCycle {
            notifiedFullForCurrentCycle = true
            onEvent?(.batteryReachedFull)
        }

        return current
    }

    private static func readSystemPowerState() -> PowerState {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return PowerState(percentage: 100, isPluggedIn: true, isCharging: false, hasBattery: false)
        }

        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }

            let type = desc[kIOPSTypeKey] as? String
            let transport = desc[kIOPSTransportTypeKey] as? String
            let isInternalBattery = (type == kIOPSInternalBatteryType) || (transport == kIOPSInternalType)
            guard isInternalBattery else { continue }

            let isPresent = (desc[kIOPSIsPresentKey] as? Bool) ?? true
            guard isPresent else { continue }

            let currentCapacity = desc[kIOPSCurrentCapacityKey] as? Int ?? 100
            let maxCapacity = desc[kIOPSMaxCapacityKey] as? Int ?? 100
            let percentage: Int
            if maxCapacity > 0 {
                let ratio = (Double(currentCapacity) / Double(maxCapacity)) * 100.0
                percentage = min(100, max(0, Int(ratio.rounded())))
            } else {
                percentage = min(100, max(0, currentCapacity))
            }

            let sourceState = desc[kIOPSPowerSourceStateKey] as? String
            let isPluggedIn = (sourceState == kIOPSACPowerValue)
            let isCharging = (desc[kIOPSIsChargingKey] as? Bool) ?? false

            return PowerState(
                percentage: percentage,
                isPluggedIn: isPluggedIn,
                isCharging: isCharging,
                hasBattery: true
            )
        }

        return PowerState(percentage: 100, isPluggedIn: true, isCharging: false, hasBattery: false)
    }
}
