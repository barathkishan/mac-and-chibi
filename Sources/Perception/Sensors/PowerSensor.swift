import Foundation
import IOKit.ps
import MacAndChibiCore

/// Monitors battery capacity, AC charger state, and full-charge transitions via IOKit.ps (S1–S4).
@MainActor
internal final class PowerSensor {
    private final class CallbackContext: @unchecked Sendable {
        weak var sensor: PowerSensor?

        init(_ sensor: PowerSensor) {
            self.sensor = sensor
        }
    }

    private final class RunLoopSourceHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var source: CFRunLoopSource?
        private var retainedContext: UnsafeMutableRawPointer?

        func install(source: CFRunLoopSource, contextPointer: UnsafeMutableRawPointer) {
            lock.lock()
            self.source = source
            self.retainedContext = contextPointer
            lock.unlock()
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        func invalidate() {
            lock.lock()
            let currentSource = source
            let contextPointer = retainedContext
            source = nil
            retainedContext = nil
            lock.unlock()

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

    var onEvent: ((MacEvent) -> Void)?

    private var isRunning = false
    private var previousState: PowerState?
    private var notifiedFullForCurrentCycle = false
    private let sourceHandle = RunLoopSourceHandle()

    init() {}

    deinit {
        sourceHandle.invalidate()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let baseline = Self.readSystemPowerState()
        previousState = baseline
        notifiedFullForCurrentCycle = baseline.hasBattery && baseline.isPluggedIn && baseline.percentage >= 100

        let context = CallbackContext(self)
        let contextPointer = Unmanaged.passRetained(context).toOpaque()
        let callback: IOPowerSourceCallbackType = { rawContext in
            guard let rawContext else { return }
            let box = Unmanaged<CallbackContext>.fromOpaque(rawContext).takeUnretainedValue()
            Task { @MainActor in
                box.sensor?.refreshState()
            }
        }

        if let runLoopSource = IOPSNotificationCreateRunLoopSource(callback, contextPointer)?.takeRetainedValue() {
            sourceHandle.install(source: runLoopSource, contextPointer: contextPointer)
        } else {
            Unmanaged<CallbackContext>.fromOpaque(contextPointer).release()
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        sourceHandle.invalidate()
    }

    func sample() -> PowerState {
        refreshState()
    }

    @discardableResult
    private func refreshState() -> PowerState {
        let current = Self.readSystemPowerState()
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
