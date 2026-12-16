import Foundation
import AppKit
import CoreGraphics
import CoreAudio
import AudioToolbox
import IOKit
import IOKit.hidsystem
import MacAndChibiCore

/// Monitors output volume/mute, appearance theme shifts, app crashes, system wake,
/// Caps Lock typing duration, and rapid deep-work typing cadence (S11, S24–S27, S29).
@MainActor
internal final class SystemEventsSensor {
    struct Snapshot: Sendable {
        let outputVolume: Float
        let isMuted: Bool
        let isDarkMode: Bool
        let isCapsLockOn: Bool
        let capsLockTypingSeconds: TimeInterval
        let isDeepWorkTyping: Bool
    }

    private final class CleanupState: @unchecked Sendable {
        private let lock = NSLock()
        var themeObserver: NSObjectProtocol?
        var terminateObserver: NSObjectProtocol?
        var wakeObserver: NSObjectProtocol?
        var globalEventMonitor: Any?

        func invalidateAll() {
            lock.lock()
            let theme = themeObserver
            let terminate = terminateObserver
            let wake = wakeObserver
            let monitor = globalEventMonitor
            themeObserver = nil
            terminateObserver = nil
            wakeObserver = nil
            globalEventMonitor = nil
            lock.unlock()

            if let theme {
                DistributedNotificationCenter.default().removeObserver(theme)
            }
            if let terminate {
                NSWorkspace.shared.notificationCenter.removeObserver(terminate)
            }
            if let wake {
                NSWorkspace.shared.notificationCenter.removeObserver(wake)
            }
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }

    var onEvent: ((MacEvent) -> Void)?

    private var isRunning = false
    private var isDarkMode: Bool
    private var isCapsLockOn: Bool = false
    private var capsLockTypingSeconds: TimeInterval = 0
    private var lastCapsLockKeyDownDate: Date?
    private var recentKeyDownDates: [Date] = []
    private var lastSampleDate: Date?
    private var sustainedKeyDownTypingSeconds: TimeInterval = 0
    private var hasObservedGlobalKeyEvents = false
    private var reportedCrashFiles: Set<String> = []

    private let diagnosticReportsURL: URL
    private let cleanupState = CleanupState()

    init() {
        self.isDarkMode = Self.readIsDarkMode()
        self.isCapsLockOn = Self.readIsCapsLockOn()
        self.diagnosticReportsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
    }

    deinit {
        cleanupState.invalidateAll()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        isDarkMode = Self.readIsDarkMode()
        isCapsLockOn = Self.readIsCapsLockOn()
        capsLockTypingSeconds = 0
        lastCapsLockKeyDownDate = nil
        recentKeyDownDates = []
        lastSampleDate = Date()
        sustainedKeyDownTypingSeconds = 0
        hasObservedGlobalKeyEvents = false

        installThemeObserver()
        installCrashObserver()
        installWakeObserver()
        installGlobalKeyMonitor()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        capsLockTypingSeconds = 0
        lastCapsLockKeyDownDate = nil
        recentKeyDownDates = []
        lastSampleDate = nil
        sustainedKeyDownTypingSeconds = 0
        hasObservedGlobalKeyEvents = false
        cleanupState.invalidateAll()
    }

    func sample(now: Date = Date()) -> Snapshot {
        let (volume, muted) = Self.readAudioVolumeAndMute()

        let rawDt = lastSampleDate.map { now.timeIntervalSince($0) } ?? 1.0
        let dt = min(max(rawDt, 0), 5.0)
        lastSampleDate = now

        // Sync dark mode in case UserDefaults refreshed just after the distributed notification.
        let currentDarkMode = Self.readIsDarkMode()
        if currentDarkMode != isDarkMode {
            isDarkMode = currentDarkMode
            onEvent?(.themeChanged(isLight: !currentDarkMode))
        }

        // Permission-free hardware Caps Lock + HID idle recency (IOHIDSystem + fallback CGEventSource).
        let wasCapsLockOn = isCapsLockOn
        isCapsLockOn = Self.readIsCapsLockOn()
        let keyIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let cgKeyRecentlyPressed = keyIdle.isFinite && keyIdle >= 0 && keyIdle < 2.5
        let monitorKeyRecentlyPressed = lastCapsLockKeyDownDate.map { now.timeIntervalSince($0) <= 2.5 } ?? false
        let hidIdleSeconds = Self.readHIDIdleSeconds()

        if !isCapsLockOn || rawDt > 10.0 {
            lastCapsLockKeyDownDate = nil
            capsLockTypingSeconds = 0
        } else if hidIdleSeconds < 15.0 || cgKeyRecentlyPressed || monitorKeyRecentlyPressed {
            if !wasCapsLockOn || capsLockTypingSeconds == 0 {
                capsLockTypingSeconds = 0.5
            } else {
                capsLockTypingSeconds += dt
            }
        } else {
            lastCapsLockKeyDownDate = nil
            capsLockTypingSeconds = 0
        }

        // S11: deep-work rapid typing cadence (>= 18 keys in the last 6s, active within 2.5s),
        // with permission-free sustained keyDown streak fallback when global monitor has no events.
        let windowCutoff = now.addingTimeInterval(-6.0)
        recentKeyDownDates.removeAll { $0 < windowCutoff }

        if rawDt > 10.0 {
            sustainedKeyDownTypingSeconds = 0
        } else if keyIdle.isFinite && keyIdle >= 0 && keyIdle <= 1.2 {
            sustainedKeyDownTypingSeconds += dt
        } else if !cgKeyRecentlyPressed {
            sustainedKeyDownTypingSeconds = 0
        }

        let monitorDeepWork = recentKeyDownDates.count >= 18
            && (recentKeyDownDates.last.map { now.timeIntervalSince($0) <= 2.5 } ?? false)
        let permissionFreeDeepWork = !hasObservedGlobalKeyEvents
            && sustainedKeyDownTypingSeconds >= 6.0
            && cgKeyRecentlyPressed
        let isDeepWorkTyping = monitorDeepWork || permissionFreeDeepWork

        return Snapshot(
            outputVolume: volume,
            isMuted: muted,
            isDarkMode: isDarkMode,
            isCapsLockOn: isCapsLockOn,
            capsLockTypingSeconds: capsLockTypingSeconds,
            isDeepWorkTyping: isDeepWorkTyping
        )
    }

    // MARK: - Observers

    private func installThemeObserver() {
        let observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                let updatedDarkMode = Self.readIsDarkMode()
                if updatedDarkMode != self.isDarkMode {
                    self.isDarkMode = updatedDarkMode
                    self.onEvent?(.themeChanged(isLight: !updatedDarkMode))
                }
            }
        }
        cleanupState.themeObserver = observer
    }

    private func installCrashObserver() {
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }

            let localizedName = app.localizedName
            let executableName = app.executableURL?.deletingPathExtension().lastPathComponent
            let bundleName = app.bundleURL?.deletingPathExtension().lastPathComponent
            let terminatedAt = Date()

            Task { @MainActor [weak self] in
                self?.handleApplicationTerminated(
                    localizedName: localizedName,
                    executableName: executableName,
                    bundleName: bundleName,
                    terminatedAt: terminatedAt
                )
            }
        }
        cleanupState.terminateObserver = observer
    }

    private func installWakeObserver() {
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let wakeHour = Calendar.current.component(.hour, from: Date())
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.onEvent?(.systemWokeUp(hour: wakeHour))
            }
        }
        cleanupState.wakeObserver = observer
    }

    private func installGlobalKeyMonitor() {
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            let eventType = event.type
            let capsLock = event.modifierFlags.contains(.capsLock)
            let isShortcutChord = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control)
            let eventDate = Date()

            Task { @MainActor [weak self] in
                self?.handleGlobalKeyEvent(
                    type: eventType,
                    capsLockOn: capsLock,
                    isShortcutChord: isShortcutChord,
                    now: eventDate
                )
            }
        }
        cleanupState.globalEventMonitor = monitor
    }

    // MARK: - Event Handling

    private func handleGlobalKeyEvent(
        type: NSEvent.EventType,
        capsLockOn: Bool,
        isShortcutChord: Bool,
        now: Date
    ) {
        guard isRunning else { return }

        isCapsLockOn = capsLockOn
        if !capsLockOn {
            lastCapsLockKeyDownDate = nil
            capsLockTypingSeconds = 0
        }

        guard type == .keyDown else { return }
        hasObservedGlobalKeyEvents = true
        guard !isShortcutChord else { return }

        recentKeyDownDates.append(now)
        if recentKeyDownDates.count > 128 {
            let cutoff = now.addingTimeInterval(-6.0)
            recentKeyDownDates.removeAll { $0 < cutoff }
        }

        if capsLockOn {
            lastCapsLockKeyDownDate = now
        }
    }

    private func handleApplicationTerminated(
        localizedName: String?,
        executableName: String?,
        bundleName: String?,
        terminatedAt: Date
    ) {
        guard isRunning else { return }

        let candidates = [executableName, localizedName, bundleName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !candidates.isEmpty else { return }
        let displayName = localizedName ?? executableName ?? bundleName ?? "App"

        if checkRecentCrashReport(matching: candidates, displayName: displayName, terminatedAt: terminatedAt) {
            return
        }

        // ReportCrash may take ~0.5–1.5s to flush the .ips file after process exit.
        for delay in [0.8, 2.0] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.isRunning else { return }
                _ = self.checkRecentCrashReport(
                    matching: candidates,
                    displayName: displayName,
                    terminatedAt: terminatedAt
                )
            }
        }
    }

    @discardableResult
    private func checkRecentCrashReport(
        matching candidates: [String],
        displayName: String,
        terminatedAt: Date
    ) -> Bool {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: diagnosticReportsURL,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }

        let lowerCandidates = candidates.map { $0.lowercased() }

        for url in entries {
            let ext = url.pathExtension.lowercased()
            guard ext == "ips" || ext == "crash" else { continue }

            let filename = url.lastPathComponent
            if reportedCrashFiles.contains(filename) { continue }

            let lowerFilename = filename.lowercased()
            let matchesName = lowerCandidates.contains { candidate in
                lowerFilename.hasPrefix(candidate) || lowerFilename.contains(candidate)
            }
            guard matchesName else { continue }

            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            guard let reportDate = values?.creationDate ?? values?.contentModificationDate else {
                continue
            }

            if abs(reportDate.timeIntervalSince(terminatedAt)) <= 3.0 {
                if reportedCrashFiles.count > 200 {
                    reportedCrashFiles.removeAll()
                }
                reportedCrashFiles.insert(filename)
                onEvent?(.appCrashed(appName: displayName))
                return true
            }
        }

        return false
    }

    // MARK: - System Readers

    private static func readIsDarkMode() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle")?
            .caseInsensitiveCompare("Dark") == .orderedSame
    }

    private static func readIsCapsLockOn() -> Bool {
        readHardwareCapsLockState()
            || CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift)
            || NSEvent.modifierFlags.contains(.capsLock)
    }

    private static func readHardwareCapsLockState() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != IO_OBJECT_NULL else {
            return false
        }
        defer { IOObjectRelease(service) }

        var connect: io_connect_t = IO_OBJECT_NULL
        let openResult = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect)
        guard openResult == KERN_SUCCESS, connect != IO_OBJECT_NULL else {
            return false
        }
        defer { IOServiceClose(connect) }

        var state = false
        let lockResult = IOHIDGetModifierLockState(connect, Int32(kIOHIDCapsLockState), &state)
        return lockResult == KERN_SUCCESS && state
    }

    private static func readHIDIdleSeconds() -> TimeInterval {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        if service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            if let idleProperty = IORegistryEntryCreateCFProperty(
                service,
                "HIDIdleTime" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue(),
               let number = idleProperty as? NSNumber {
                let seconds = number.doubleValue / 1_000_000_000.0
                if seconds.isFinite && seconds >= 0 {
                    return seconds
                }
            }
        }

        let fallbackEventTypes: [CGEventType] = [
            .mouseMoved,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown,
            .keyDown,
            .flagsChanged,
            .scrollWheel,
            .tabletPointer
        ]
        var minimumIdle: TimeInterval?
        for eventType in fallbackEventTypes {
            let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: eventType)
            guard seconds.isFinite && seconds >= 0 else { continue }
            minimumIdle = minimumIdle.map { min($0, seconds) } ?? seconds
        }
        return minimumIdle ?? 0
    }

    private static func readAudioVolumeAndMute() -> (volume: Float, isMuted: Bool) {
        var deviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var deviceSize = UInt32(MemoryLayout<AudioDeviceID>.size)

        let devStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &deviceAddress,
            0,
            nil,
            &deviceSize,
            &deviceID
        )
        guard devStatus == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return (0.5, false)
        }

        let volume = readVolumeScalar(for: deviceID) ?? 0.5
        let isMuted = readMuteFlag(for: deviceID) ?? false
        return (volume, isMuted)
    }

    private static func readVolumeScalar(for deviceID: AudioDeviceID) -> Float? {
        var virtualAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if let value = readFloat32Property(deviceID: deviceID, address: &virtualAddress) {
            return min(1.0, max(0.0, value))
        }

        var mainScalarAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if let value = readFloat32Property(deviceID: deviceID, address: &mainScalarAddress) {
            return min(1.0, max(0.0, value))
        }

        var channelValues: [Float] = []
        for channel: UInt32 in [1, 2] {
            var chAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: channel
            )
            if let chValue = readFloat32Property(deviceID: deviceID, address: &chAddress) {
                channelValues.append(chValue)
            }
        }
        if !channelValues.isEmpty {
            let avg = channelValues.reduce(0, +) / Float(channelValues.count)
            return min(1.0, max(0.0, avg))
        }

        return nil
    }

    private static func readMuteFlag(for deviceID: AudioDeviceID) -> Bool? {
        var muteAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &muteAddress) else {
            return nil
        }

        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &muteAddress, 0, nil, &size, &muted)
        return status == noErr ? (muted != 0) : nil
    }

    private static func readFloat32Property(
        deviceID: AudioDeviceID,
        address: inout AudioObjectPropertyAddress
    ) -> Float? {
        guard AudioObjectHasProperty(deviceID, &address) else {
            return nil
        }

        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }
}
