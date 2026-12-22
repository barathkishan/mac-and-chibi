import Foundation
import MacAndChibiCore

/// Monitors human input idle duration, AFK return transitions, active session time, and local hour (S18–S20).
@MainActor
internal final class RhythmSensor {
    struct Snapshot: Sendable {
        let idleSeconds: TimeInterval
        let continuousActiveSeconds: TimeInterval
        let currentHour: Int
    }

    var onEvent: ((MacEvent) -> Void)?

    private let hidMonitor: HIDSystemMonitor
    private var wasAFK = false
    private var continuousActiveSeconds: TimeInterval = 0
    private var lastSampleDate: Date?

    init(hidMonitor: HIDSystemMonitor) {
        self.hidMonitor = hidMonitor
    }

    func start() {
        wasAFK = hidMonitor.readHIDIdleSeconds() >= 300.0
        continuousActiveSeconds = 0
        lastSampleDate = Date()
    }

    func stop() {
        wasAFK = false
        continuousActiveSeconds = 0
        lastSampleDate = nil
    }

    func sample(now: Date = Date()) -> Snapshot {
        let idleSeconds = hidMonitor.readHIDIdleSeconds()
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
}
