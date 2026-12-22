import Foundation
import AppKit
import CoreGraphics
import IOKit
import IOKit.hidsystem

/// Maintains a single persistent IOKit HIDSystem service & user-client connection shared by
/// SystemEventsSensor and RhythmSensor, eliminating repeated IOServiceOpen/IOServiceClose IPC.
@MainActor
internal final class HIDSystemMonitor {
    private final class ConnectionHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var service: io_service_t = IO_OBJECT_NULL
        private var connect: io_connect_t = IO_OBJECT_NULL

        func open() {
            lock.lock()
            defer { lock.unlock() }

            if service == IO_OBJECT_NULL {
                service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
            }

            if service != IO_OBJECT_NULL, connect == IO_OBJECT_NULL {
                var newConnect: io_connect_t = IO_OBJECT_NULL
                let status = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &newConnect)
                if status == KERN_SUCCESS, newConnect != IO_OBJECT_NULL {
                    connect = newConnect
                }
            }
        }

        func close() {
            lock.lock()
            let currentConnect = connect
            let currentService = service
            connect = IO_OBJECT_NULL
            service = IO_OBJECT_NULL
            lock.unlock()

            if currentConnect != IO_OBJECT_NULL {
                IOServiceClose(currentConnect)
            }
            if currentService != IO_OBJECT_NULL {
                IOObjectRelease(currentService)
            }
        }

        func readCapsLockLockState() -> Bool? {
            lock.lock()
            defer { lock.unlock() }

            guard connect != IO_OBJECT_NULL else {
                return nil
            }

            var state = false
            let status = IOHIDGetModifierLockState(connect, Int32(kIOHIDCapsLockState), &state)
            guard status == KERN_SUCCESS else {
                return nil
            }
            return state
        }

        func readHIDIdleTimeSeconds() -> TimeInterval? {
            lock.lock()
            defer { lock.unlock() }

            guard service != IO_OBJECT_NULL else {
                return nil
            }

            guard let idleProperty = IORegistryEntryCreateCFProperty(
                service,
                "HIDIdleTime" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue(),
                  let number = idleProperty as? NSNumber
            else {
                return nil
            }

            let seconds = number.doubleValue / 1_000_000_000.0
            return (seconds.isFinite && seconds >= 0) ? seconds : nil
        }
    }

    private static let fallbackEventTypes: [CGEventType] = [
        .mouseMoved,
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown,
        .keyDown,
        .flagsChanged,
        .scrollWheel,
        .tabletPointer
    ]

    private let handle = ConnectionHandle()
    private var isRunning = false

    init() {}

    deinit {
        handle.close()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        handle.open()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        handle.close()
    }

    /// Reads hardware Caps Lock state via the persistent io_connect_t, falling back to CGEventSource/NSEvent.
    func readCapsLockOn() -> Bool {
        if let hardwareState = handle.readCapsLockLockState() {
            if hardwareState {
                return true
            }
            return CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift)
                || NSEvent.modifierFlags.contains(.capsLock)
        }

        return CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift)
            || NSEvent.modifierFlags.contains(.capsLock)
    }

    /// Reads HID idle duration in seconds from the cached io_service_t, falling back to CGEventSource.
    func readHIDIdleSeconds() -> TimeInterval {
        if let registryIdle = handle.readHIDIdleTimeSeconds() {
            return registryIdle
        }

        var minimumIdle: TimeInterval?
        for eventType in Self.fallbackEventTypes {
            let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: eventType)
            guard seconds.isFinite && seconds >= 0 else { continue }
            minimumIdle = minimumIdle.map { min($0, seconds) } ?? seconds
        }

        return minimumIdle ?? 0
    }
}
