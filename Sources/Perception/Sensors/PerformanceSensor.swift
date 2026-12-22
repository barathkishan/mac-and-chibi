import Foundation
import Darwin
import Darwin.Mach
import MacAndChibiCore

/// Monitors overall CPU utilization via Mach host_processor_info, thermal state (S5, S6, S8),
/// and developer build completion cooldowns (S35).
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

    private struct BuildToolMatch {
        let name: String
        let priority: Int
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

    // Tracks sustained dev-build load (>60% for >=8s) and detects cooldown below 20% (S35).
    private var devBuildLoadSeconds: TimeInterval = 0
    private var hasQualifiedDevBuild = false
    private var qualifiedDevBuildDuration: TimeInterval = 0
    private var devBuildRampDownSeconds: TimeInterval = 0
    private var detectedBuildTool: BuildToolMatch?
    private var lastBuildToolProbeAtLoadSeconds: TimeInterval = -10.0

    init() {
        previousTicks = Self.readCPUTicks()
    }

    func start() {
        previousTicks = Self.readCPUTicks()
        lastSampleDate = Date()
        lastCPUUsagePercent = 0
        sustainedHighCPUSeconds = 0
        resetHeavyTaskTracking()
        resetDevBuildTracking()
    }

    func stop() {
        sustainedHighCPUSeconds = 0
        resetHeavyTaskTracking()
        resetDevBuildTracking()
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
            resetDevBuildTracking()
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

        // S35: >=8s at >60% dropping down to <20% with an active dev build tool
        updateDevBuildState(cpuUsage: cpuUsage, dt: dt)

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

    private func updateDevBuildState(cpuUsage: Double, dt: TimeInterval) {
        if cpuUsage > 60.0 {
            devBuildLoadSeconds += dt
            devBuildRampDownSeconds = 0

            // Probe active build tools during sustained high CPU so short-lived compilers are captured before exit.
            if devBuildLoadSeconds >= 2.0,
               (detectedBuildTool == nil || (devBuildLoadSeconds - lastBuildToolProbeAtLoadSeconds) >= 3.0) {
                lastBuildToolProbeAtLoadSeconds = devBuildLoadSeconds
                if let candidate = Self.detectActiveBuildTool() {
                    if detectedBuildTool == nil || candidate.priority < detectedBuildTool!.priority {
                        detectedBuildTool = candidate
                    }
                }
            }

            if devBuildLoadSeconds >= 8.0 {
                hasQualifiedDevBuild = true
                qualifiedDevBuildDuration = devBuildLoadSeconds
            }
        } else if cpuUsage < 20.0 {
            if hasQualifiedDevBuild {
                let completedDuration = qualifiedDevBuildDuration
                let resolvedTool = detectedBuildTool?.name ?? Self.detectActiveBuildTool()?.name
                resetDevBuildTracking()
                if let resolvedTool {
                    onEvent?(.devBuildFinished(toolName: resolvedTool, durationSeconds: completedDuration))
                }
            } else {
                resetDevBuildTracking()
            }
        } else if hasQualifiedDevBuild {
            devBuildRampDownSeconds += dt
            if devBuildRampDownSeconds > 5.0 {
                resetDevBuildTracking()
            }
        } else {
            resetDevBuildTracking()
        }
    }

    private func resetDevBuildTracking() {
        devBuildLoadSeconds = 0
        hasQualifiedDevBuild = false
        qualifiedDevBuildDuration = 0
        devBuildRampDownSeconds = 0
        detectedBuildTool = nil
        lastBuildToolProbeAtLoadSeconds = -10.0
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

    /// S35: Permission-free process-table scan via Darwin proc_listpids/proc_name for active dev build tools.
    private static func detectActiveBuildTool() -> BuildToolMatch? {
        let estimatedBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard estimatedBytes > 0 else { return nil }

        let pidStride = MemoryLayout<pid_t>.stride
        let capacity = Int(estimatedBytes) / pidStride + 32
        guard capacity > 0 else { return nil }

        var pids = [pid_t](repeating: 0, count: capacity)
        let actualBytes = pids.withUnsafeMutableBytes { rawBuffer in
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, rawBuffer.baseAddress, Int32(rawBuffer.count))
        }
        guard actualBytes > 0 else { return nil }

        let count = min(capacity, Int(actualBytes) / pidStride)
        let nameBufferLength = Int(MAXCOMLEN) * 2
        var nameBuffer = [UInt8](repeating: 0, count: nameBufferLength)
        var bestMatch: BuildToolMatch?

        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0 else { continue }

            nameBuffer[0] = 0
            let length = proc_name(pid, &nameBuffer, UInt32(nameBufferLength - 1))
            guard length > 0 else { continue }

            let clampedLength = min(Int(length), nameBufferLength - 1)
            let nameBytes = nameBuffer[..<clampedLength].prefix { $0 != 0 }
            let processName = String(decoding: nameBytes, as: UTF8.self)
            guard let candidate = matchBuildTool(processName: processName) else { continue }

            if bestMatch == nil || candidate.priority < bestMatch!.priority {
                bestMatch = candidate
                if candidate.priority == 0 {
                    break
                }
            }
        }

        return bestMatch
    }

    private static func matchBuildTool(processName: String) -> BuildToolMatch? {
        let lower = processName.lowercased()
        switch lower {
        case "xcodebuild":
            return BuildToolMatch(name: "xcodebuild", priority: 0)
        case "swift", "swiftc", "swift-frontend", "swift-build", "swift-package", "swift-driver":
            return BuildToolMatch(name: "swift", priority: 1)
        case "cargo", "rustc":
            return BuildToolMatch(name: "cargo", priority: 2)
        case "clang", "clang++":
            return BuildToolMatch(name: "clang", priority: 3)
        case "npm":
            return BuildToolMatch(name: "npm", priority: 4)
        case "docker", "docker-buildx":
            return BuildToolMatch(name: "docker", priority: 5)
        case "node":
            return BuildToolMatch(name: "node", priority: 6)
        case "python", "python3":
            return BuildToolMatch(name: "python", priority: 7)
        default:
            if lower.hasPrefix("python3.") {
                return BuildToolMatch(name: "python", priority: 7)
            }
            return nil
        }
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
