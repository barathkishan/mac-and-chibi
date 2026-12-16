import Foundation
import CoreGraphics
import IOKit
import IOKit.hidsystem
import MacAndChibiCore

/// Monitors human input idle duration, AFK return transitions, active session time, and local hour (S18–S20).
@MainActor
internal final class RhythmSensor {
    struct Snapshot: Sendable {
        let idleSeconds: TimeInterval
        let continuousActiveSeconds: TimeInterval
        let currentHour: Int
    }

    private static let trackedEventTypes: [CGEventType] = [
        .mouseMoved,
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown,
        .keyDown,
        .flagsChanged,
        .scrollWheel,
        .tabletPointer
    ]

    var onEvent: ((MacEvent) -> Void)?

    private var wasAFK = false
    private var continuousActiveSeconds: TimeInterval = 0
    private var lastSampleDate: Date?

    init() {}

    func start() {
        wasAFK = Self.readIdleSeconds() >= 300.0
        continuousActiveSeconds = 0
        lastSampleDate = Date()
    }

    func stop() {
        wasAFK = false
        continuousActiveSeconds = 0
        lastSampleDate = nil
    }

    func sample(now: Date = Date()) -> Snapshot {
        let idleSeconds = Self.readIdleSeconds()
        let rawDt = lastSampleDate.map { now.timeIntervalSince($0) } ?? 1.0
        let dt = min(max(rawDt, 0), 5.0)
        lastSampleDate = now

        // S18: AFK >= 300s -> returned < 5s
        if idleSeconds >= 300.0 {
            wasAFK = true
        } else if wasAFK && idleSeconds < 5.0 {
            wasAFK = false
            onEvent?(.userReturnedFromAFK)
        }

        // S19: Continuous active work accumulator (resets on AFK >= 300s or system sleep gap > 300s).
        if rawDt > 300.0 || idleSeconds >= 300.0 {
            continuousActiveSeconds = 0
        } else if idleSeconds < 60.0 {
            continuousActiveSeconds += dt
        }

        // S20: Local clock hour (0...23)
        let currentHour = Calendar.current.component(.hour, from: now)

        return Snapshot(
            idleSeconds: idleSeconds,
            continuousActiveSeconds: continuousActiveSeconds,
            currentHour: currentHour
        )
    }

    private static func readIdleSeconds() -> TimeInterval {
        var minimumIdle: TimeInterval? = readIORegistryHIDIdleSeconds()

        for eventType in trackedEventTypes {
            let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: eventType)
            guard seconds.isFinite && seconds >= 0 else { continue }
            if let currentMin = minimumIdle {
                minimumIdle = min(currentMin, seconds)
            } else {
                minimumIdle = seconds
            }
        }

        return minimumIdle ?? 0
    }

    private static func readIORegistryHIDIdleSeconds() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        guard let idleProperty = IORegistryEntryCreateCFProperty(
            service,
            "HIDIdleTime" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue(),
              let number = idleProperty as? NSNumber else {
            return nil
        }

        let seconds = number.doubleValue / 1_000_000_000.0
        return (seconds.isFinite && seconds >= 0) ? seconds : nil
    }
}
