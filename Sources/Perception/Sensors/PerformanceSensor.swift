import Foundation
import Darwin.Mach
import MacAndChibiCore

/// Monitors overall CPU utilization via Mach host_processor_info and thermal state (S5, S6, S8).
@MainActor
internal final class PerformanceSensor {
    struct Snapshot: Sendable {
        let cpuUsagePercent: Double
        let sustainedHighCPUSeconds: TimeInterval
        let thermal: ThermalLevel
    }

    private struct CoreTicks {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64
    }

    var onEvent: ((MacEvent) -> Void)?

    private var previousTicks: [CoreTicks]?
    private var lastSampleDate: Date?
    private var lastCPUUsagePercent: Double = 0
    private var sustainedHighCPUSeconds: TimeInterval = 0

    // Tracks sustained heavy load (>75% for >10s) and detects cooldown below 20% (S8).
    private var heavyLoadSeconds: TimeInterval = 0
    private var hasQualifiedHeavyTask = false
    private var qualifiedHeavyDuration: TimeInterval = 0
    private var rampDownElapsedSeconds: TimeInterval = 0

    init() {
        previousTicks = Self.readCPUTicks()
    }

    func start() {
        previousTicks = Self.readCPUTicks()
        lastSampleDate = Date()
        lastCPUUsagePercent = 0
        sustainedHighCPUSeconds = 0
        resetHeavyTaskTracking()
    }

    func stop() {
        sustainedHighCPUSeconds = 0
        resetHeavyTaskTracking()
        lastSampleDate = nil
    }

    func sample(now: Date = Date()) -> Snapshot {
        let rawDt = lastSampleDate.map { now.timeIntervalSince($0) } ?? 1.0
        let dt = min(max(rawDt, 0), 5.0)
        lastSampleDate = now

        if rawDt > 30.0 {
            // Do not carry pre-sleep load streaks across a suspend gap.
            sustainedHighCPUSeconds = 0
            resetHeavyTaskTracking()
        }

        let cpuUsage = sampleCPUUsagePercent()
        lastCPUUsagePercent = cpuUsage

        // S5: sustained CPU > 70%
        if cpuUsage > 70.0 {
            sustainedHighCPUSeconds += dt
        } else {
            sustainedHighCPUSeconds = 0
        }

        // S8: >10s at >75% dropping down to <20%
        updateHeavyTaskState(cpuUsage: cpuUsage, dt: dt)

        return Snapshot(
            cpuUsagePercent: cpuUsage,
            sustainedHighCPUSeconds: sustainedHighCPUSeconds,
            thermal: Self.readThermalLevel()
        )
    }

    private func updateHeavyTaskState(cpuUsage: Double, dt: TimeInterval) {
        if cpuUsage > 75.0 {
            heavyLoadSeconds += dt
            rampDownElapsedSeconds = 0
            if heavyLoadSeconds > 10.0 {
                hasQualifiedHeavyTask = true
                qualifiedHeavyDuration = heavyLoadSeconds
            }
        } else if cpuUsage < 20.0 {
            if hasQualifiedHeavyTask {
                let completedDuration = qualifiedHeavyDuration
                resetHeavyTaskTracking()
                onEvent?(.heavyTaskFinished(durationSeconds: completedDuration))
            } else {
                resetHeavyTaskTracking()
            }
        } else if hasQualifiedHeavyTask {
            // Allow a brief ramp-down window between 20% and 75% before expiring the heavy session.
            rampDownElapsedSeconds += dt
            if rampDownElapsedSeconds > 5.0 {
                resetHeavyTaskTracking()
            }
        } else {
            heavyLoadSeconds = 0
        }
    }

    private func resetHeavyTaskTracking() {
        heavyLoadSeconds = 0
        hasQualifiedHeavyTask = false
        qualifiedHeavyDuration = 0
        rampDownElapsedSeconds = 0
    }

    private func sampleCPUUsagePercent() -> Double {
        guard let currentTicks = Self.readCPUTicks() else {
            return lastCPUUsagePercent
        }
        defer { previousTicks = currentTicks }

        guard let prevTicks = previousTicks, prevTicks.count == currentTicks.count else {
            return 0
        }

        var activeDelta: UInt64 = 0
        var totalDelta: UInt64 = 0

        for index in currentTicks.indices {
            let cur = currentTicks[index]
            let prev = prevTicks[index]

            let user = cur.user >= prev.user ? cur.user - prev.user : 0
            let system = cur.system >= prev.system ? cur.system - prev.system : 0
            let idle = cur.idle >= prev.idle ? cur.idle - prev.idle : 0
            let nice = cur.nice >= prev.nice ? cur.nice - prev.nice : 0

            let active = user + system + nice
            activeDelta += active
            totalDelta += active + idle
        }

        guard totalDelta > 0 else {
            return lastCPUUsagePercent
        }

        let percent = (Double(activeDelta) / Double(totalDelta)) * 100.0
        return min(100.0, max(0.0, percent))
    }

    private static func readCPUTicks() -> [CoreTicks]? {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let status = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard status == KERN_SUCCESS, let infoPtr = cpuInfo else {
            return nil
        }

        defer {
            let size = vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: infoPtr), size)
        }

        let coreCount = Int(numCPUs)
        let stride = Int(CPU_STATE_MAX)
        guard Int(numCPUInfo) >= coreCount * stride else {
            return nil
        }

        var ticks: [CoreTicks] = []
        ticks.reserveCapacity(coreCount)

        for core in 0..<coreCount {
            let base = core * stride
            let user = UInt64(UInt32(bitPattern: infoPtr[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: infoPtr[base + Int(CPU_STATE_SYSTEM)]))
            let idle = UInt64(UInt32(bitPattern: infoPtr[base + Int(CPU_STATE_IDLE)]))
            let nice = UInt64(UInt32(bitPattern: infoPtr[base + Int(CPU_STATE_NICE)]))
            ticks.append(CoreTicks(user: user, system: system, idle: idle, nice: nice))
        }

        return ticks
    }

    private static func readThermalLevel() -> ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            return .nominal
        case .fair:
            return .fair
        case .serious:
            return .serious
        case .critical:
            return .critical
        @unknown default:
            return .nominal
        }
    }
}
