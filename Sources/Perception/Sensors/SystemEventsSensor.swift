import Foundation
import AppKit
import CoreGraphics
import CoreAudio
import AudioToolbox
import MacAndChibiCore

/// Monitors event-driven output volume/mute & universal media playback (S24, S32),
/// appearance theme shifts (S25), app crashes (S26), system wake (S27),
/// Focus/DND mode (S31), Spaces swipes (S34), Caps Lock typing duration (S29),
/// and rapid deep-work typing cadence (S11).
@MainActor
internal final class SystemEventsSensor {
    struct Snapshot: Sendable {
        let outputVolume: Float
        let isMuted: Bool
        let isUniversalMediaPlaying: Bool
        let isFocusModeActive: Bool
        let isDarkMode: Bool
        let isCapsLockOn: Bool
        let capsLockTypingSeconds: TimeInterval
        let isDeepWorkTyping: Bool
    }

    private struct AudioState: Sendable {
        let volume: Float
        let isMuted: Bool
        let isUniversalMediaPlaying: Bool
    }

    private struct AudioListenerRegistration {
        let objectID: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private final class CleanupState: @unchecked Sendable {
        private let lock = NSLock()
        private var themeObserver: NSObjectProtocol?
        private var terminateObserver: NSObjectProtocol?
        private var wakeObserver: NSObjectProtocol?
        private var spaceObserver: NSObjectProtocol?
        private var globalEventMonitor: Any?
        private var audioQueue: DispatchQueue?
        private var systemAudioListener: AudioListenerRegistration?
        private var deviceAudioListeners: [AudioListenerRegistration] = []

        func setThemeObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = themeObserver
            themeObserver = observer
            lock.unlock()
            if let previous {
                DistributedNotificationCenter.default().removeObserver(previous)
            }
        }

        func setTerminateObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = terminateObserver
            terminateObserver = observer
            lock.unlock()
            if let previous {
                NSWorkspace.shared.notificationCenter.removeObserver(previous)
            }
        }

        func setWakeObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = wakeObserver
            wakeObserver = observer
            lock.unlock()
            if let previous {
                NSWorkspace.shared.notificationCenter.removeObserver(previous)
            }
        }

        func setSpaceObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = spaceObserver
            spaceObserver = observer
            lock.unlock()
            if let previous {
                NSWorkspace.shared.notificationCenter.removeObserver(previous)
            }
        }

        func setGlobalEventMonitor(_ monitor: Any?) {
            lock.lock()
            let previous = globalEventMonitor
            globalEventMonitor = monitor
            lock.unlock()
            if let previous {
                NSEvent.removeMonitor(previous)
            }
        }

        func setAudioQueue(_ queue: DispatchQueue?) {
            lock.lock()
            audioQueue = queue
            lock.unlock()
        }

        func setSystemAudioListener(_ registration: AudioListenerRegistration?) {
            lock.lock()
            let previous = systemAudioListener
            let queue = audioQueue
            systemAudioListener = registration
            lock.unlock()

            if let previous {
                var addr = previous.address
                AudioObjectRemovePropertyListenerBlock(previous.objectID, &addr, queue, previous.block)
            }
        }

        func replaceDeviceAudioListeners(_ registrations: [AudioListenerRegistration]) {
            lock.lock()
            let previous = deviceAudioListeners
            let queue = audioQueue
            deviceAudioListeners = registrations
            lock.unlock()

            for item in previous {
                var addr = item.address
                AudioObjectRemovePropertyListenerBlock(item.objectID, &addr, queue, item.block)
            }
        }

        func invalidateAll() {
            lock.lock()
            let theme = themeObserver
            let terminate = terminateObserver
            let wake = wakeObserver
            let space = spaceObserver
            let monitor = globalEventMonitor
            let queue = audioQueue
            let sysAudio = systemAudioListener
            let devAudio = deviceAudioListeners
            themeObserver = nil
            terminateObserver = nil
            wakeObserver = nil
            spaceObserver = nil
            globalEventMonitor = nil
            audioQueue = nil
            systemAudioListener = nil
            deviceAudioListeners = []
            lock.unlock()

            if let theme {
                DistributedNotificationCenter.default().removeObserver(theme)
            }
            let workspaceCenter = NSWorkspace.shared.notificationCenter
            if let terminate {
                workspaceCenter.removeObserver(terminate)
            }
            if let wake {
                workspaceCenter.removeObserver(wake)
            }
            if let space {
                workspaceCenter.removeObserver(space)
            }
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            for item in devAudio {
                var addr = item.address
                AudioObjectRemovePropertyListenerBlock(item.objectID, &addr, queue, item.block)
            }
            if let sysAudio {
                var addr = sysAudio.address
                AudioObjectRemovePropertyListenerBlock(sysAudio.objectID, &addr, queue, sysAudio.block)
            }
        }
    }

    private static let spaceChangeDebounceInterval: TimeInterval = 1.2
    private static let focusPermissionRetryInterval: TimeInterval = 30.0
    private static let universalMediaDebounceSeconds: TimeInterval = 2.0

    var onEvent: ((MacEvent) -> Void)?

    private let hidMonitor: HIDSystemMonitor

    private var isRunning = false
    private var outputVolume: Float = 0.5
    private var isMuted: Bool = false
    private var rawOutputRunning: Bool = false
    private var rawOutputRunningSince: Date?
    private var isUniversalMediaPlaying: Bool = false
    private var monitoredOutputDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)

    private var isDarkMode: Bool
    private var isCapsLockOn: Bool = false
    private var capsLockTypingSeconds: TimeInterval = 0
    private var lastCapsLockKeyDownDate: Date?
    private var recentKeyDownDates: [Date] = []
    private var lastSampleDate: Date?
    private var sustainedKeyDownTypingSeconds: TimeInterval = 0
    private var hasObservedGlobalKeyEvents = false
    private var reportedCrashFiles: Set<String> = []
    private var lastSpaceChangeDate: Date?

    private var cachedFocusMTime: Date?
    private var cachedFocusActive: Bool = false
    private var lastFocusPermissionErrorDate: Date?

    private let diagnosticReportsURL: URL
    private let focusAssertionsURL: URL
    private let cleanupState = CleanupState()

    init(hidMonitor: HIDSystemMonitor) {
        self.hidMonitor = hidMonitor
        self.isDarkMode = Self.readIsDarkMode()
        self.isCapsLockOn = hidMonitor.readCapsLockOn()

        let home = FileManager.default.homeDirectoryForCurrentUser
        self.diagnosticReportsURL = home.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        self.focusAssertionsURL = home.appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json", isDirectory: false)
    }

    deinit {
        cleanupState.invalidateAll()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        isDarkMode = Self.readIsDarkMode()
        isCapsLockOn = hidMonitor.readCapsLockOn()
        capsLockTypingSeconds = 0
        lastCapsLockKeyDownDate = nil
        recentKeyDownDates = []
        lastSampleDate = Date()
        sustainedKeyDownTypingSeconds = 0
        hasObservedGlobalKeyEvents = false
        lastSpaceChangeDate = nil
        cachedFocusMTime = nil
        cachedFocusActive = false
        lastFocusPermissionErrorDate = nil

        installAudioListeners()
        installThemeObserver()
        installCrashObserver()
        installWakeObserver()
        installSpaceChangeObserver()
        installGlobalKeyMonitor()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        monitoredOutputDeviceID = AudioDeviceID(kAudioObjectUnknown)
        rawOutputRunning = false
        rawOutputRunningSince = nil
        isUniversalMediaPlaying = false
        capsLockTypingSeconds = 0
        lastCapsLockKeyDownDate = nil
        recentKeyDownDates = []
        lastSampleDate = nil
        sustainedKeyDownTypingSeconds = 0
        hasObservedGlobalKeyEvents = false
        lastSpaceChangeDate = nil
        cachedFocusMTime = nil
        cachedFocusActive = false
        lastFocusPermissionErrorDate = nil
        cleanupState.invalidateAll()
    }

    func sample(now: Date = Date()) -> Snapshot {
        let rawDt = lastSampleDate.map { now.timeIntervalSince($0) } ?? 1.0
        let dt = min(max(rawDt, 0), 5.0)
        lastSampleDate = now

        // Sync dark mode in case UserDefaults refreshed just after the distributed notification.
        let currentDarkMode = Self.readIsDarkMode()
        if currentDarkMode != isDarkMode {
            isDarkMode = currentDarkMode
            onEvent?(.themeChanged(isLight: !currentDarkMode))
        }

        // Permission-free hardware Caps Lock + HID idle recency via shared persistent HIDSystemMonitor.
        let wasCapsLockOn = isCapsLockOn
        isCapsLockOn = hidMonitor.readCapsLockOn()
        let keyIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let cgKeyRecentlyPressed = keyIdle.isFinite && keyIdle >= 0 && keyIdle < 2.5
        let monitorKeyRecentlyPressed = lastCapsLockKeyDownDate.map { now.timeIntervalSince($0) <= 2.5 } ?? false
        let hidIdleSeconds = hidMonitor.readHIDIdleSeconds()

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

        // S31: Safe mtime-cached read-only Focus / DND status.
        let isFocusModeActive = readIsFocusModeActive(now: now)

        // S32: Debounce universal audio running flag to ignore brief system chimes & muted output.
        if rawOutputRunning && !isMuted {
            if rawOutputRunningSince == nil {
                rawOutputRunningSince = now
            }
            isUniversalMediaPlaying = rawOutputRunningSince.map {
                now.timeIntervalSince($0) >= Self.universalMediaDebounceSeconds
            } ?? false
        } else {
            if !rawOutputRunning {
                rawOutputRunningSince = nil
            }
            isUniversalMediaPlaying = false
        }

        return Snapshot(
            outputVolume: outputVolume,
            isMuted: isMuted,
            isUniversalMediaPlaying: isUniversalMediaPlaying,
            isFocusModeActive: isFocusModeActive,
            isDarkMode: isDarkMode,
            isCapsLockOn: isCapsLockOn,
            capsLockTypingSeconds: capsLockTypingSeconds,
            isDeepWorkTyping: isDeepWorkTyping
        )
    }

    // MARK: - Event-Driven CoreAudio (S24 & S32)

    private func installAudioListeners() {
        let listenerQueue = DispatchQueue(
            label: "com.macandchibi.perception.audio.state",
            qos: .utility
        )
        cleanupState.setAudioQueue(listenerQueue)

        var defaultDeviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let systemBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.rebindDefaultOutputDevice(queue: listenerQueue)
            }
        }

        let systemStatus = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultDeviceAddress,
            listenerQueue,
            systemBlock
        )
        if systemStatus == noErr {
            cleanupState.setSystemAudioListener(
                AudioListenerRegistration(
                    objectID: AudioObjectID(kAudioObjectSystemObject),
                    address: defaultDeviceAddress,
                    block: systemBlock
                )
            )
        }

        rebindDefaultOutputDevice(queue: listenerQueue)
    }

    private func rebindDefaultOutputDevice(queue: DispatchQueue) {
        guard isRunning else { return }

        let deviceID = Self.readDefaultOutputDeviceID()
        monitoredOutputDeviceID = deviceID

        guard deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            cleanupState.replaceDeviceAudioListeners([])
            outputVolume = 0.5
            isMuted = false
            rawOutputRunning = false
            rawOutputRunningSince = nil
            isUniversalMediaPlaying = false
            return
        }

        let initialState = Self.readAudioState(for: deviceID)
        outputVolume = initialState.volume
        isMuted = initialState.isMuted
        updateRawOutputRunning(initialState.isUniversalMediaPlaying, now: Date())

        let candidateAddresses: [AudioObjectPropertyAddress] = [
            AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: 1
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: 2
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            ),
            AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
        ]

        var registrations: [AudioListenerRegistration] = []
        registrations.reserveCapacity(candidateAddresses.count)

        for candidate in candidateAddresses {
            var address = candidate
            guard AudioObjectHasProperty(deviceID, &address) else { continue }

            let deviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                let updated = Self.readAudioState(for: deviceID)
                Task { @MainActor [weak self] in
                    guard let self,
                          self.isRunning,
                          self.monitoredOutputDeviceID == deviceID
                    else {
                        return
                    }
                    self.outputVolume = updated.volume
                    self.isMuted = updated.isMuted
                    self.updateRawOutputRunning(updated.isUniversalMediaPlaying, now: Date())
                }
            }

            let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, deviceBlock)
            if status == noErr {
                registrations.append(
                    AudioListenerRegistration(
                        objectID: deviceID,
                        address: address,
                        block: deviceBlock
                    )
                )
            }
        }

        cleanupState.replaceDeviceAudioListeners(registrations)
    }

    private func updateRawOutputRunning(_ running: Bool, now: Date) {
        rawOutputRunning = running
        if running {
            if rawOutputRunningSince == nil {
                rawOutputRunningSince = now
            }
        } else {
            rawOutputRunningSince = nil
            isUniversalMediaPlaying = false
        }
    }

    // MARK: - Focus / DND Mode (S31)

    private func readIsFocusModeActive(now: Date) -> Bool {
        if let lastErr = lastFocusPermissionErrorDate,
           now.timeIntervalSince(lastErr) < Self.focusPermissionRetryInterval {
            return false
        }

        let mtime: Date?
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: focusAssertionsURL.path)
            mtime = attributes[.modificationDate] as? Date
        } catch {
            let nsError = error as NSError
            if nsError.code == NSFileReadNoPermissionError || nsError.code == Int(EPERM) || nsError.code == Int(EACCES) {
                lastFocusPermissionErrorDate = now
            }
            cachedFocusMTime = nil
            cachedFocusActive = false
            return false
        }

        if let mtime, let cachedFocusMTime, mtime == cachedFocusMTime {
            return cachedFocusActive
        }

        do {
            let data = try Data(contentsOf: focusAssertionsURL)
            lastFocusPermissionErrorDate = nil
            let active = Self.parseFocusAssertionsActive(from: data)
            cachedFocusMTime = mtime
            cachedFocusActive = active
            return active
        } catch {
            lastFocusPermissionErrorDate = now
            cachedFocusMTime = nil
            cachedFocusActive = false
            return false
        }
    }

    private static func parseFocusAssertionsActive(from data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataEntries = root["data"] as? [[String: Any]]
        else {
            return false
        }

        for entry in dataEntries {
            if let records = entry["storeAssertionRecords"] as? [Any], !records.isEmpty {
                return true
            }
        }

        return false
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
        cleanupState.setThemeObserver(observer)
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
        cleanupState.setTerminateObserver(observer)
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
        cleanupState.setWakeObserver(observer)
    }

    private func installSpaceChangeObserver() {
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let changedAt = Date()
            Task { @MainActor [weak self] in
                self?.handleActiveSpaceChanged(at: changedAt)
            }
        }
        cleanupState.setSpaceObserver(observer)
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
        cleanupState.setGlobalEventMonitor(monitor)
    }

    // MARK: - Event Handling

    private func handleActiveSpaceChanged(at now: Date) {
        guard isRunning else { return }
        if let lastSpaceChangeDate,
           now.timeIntervalSince(lastSpaceChangeDate) < Self.spaceChangeDebounceInterval {
            return
        }
        lastSpaceChangeDate = now
        onEvent?(.spaceChanged)
    }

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

    private nonisolated static func readDefaultOutputDeviceID() -> AudioDeviceID {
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
        return devStatus == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private nonisolated static func readAudioState(for deviceID: AudioDeviceID) -> AudioState {
        let volume = readVolumeScalar(for: deviceID) ?? 0.5
        let isMuted = readMuteFlag(for: deviceID) ?? false
        let isRunning = readOutputRunningFlag(for: deviceID)
        return AudioState(
            volume: volume,
            isMuted: isMuted,
            isUniversalMediaPlaying: isRunning
        )
    }

    private nonisolated static func readVolumeScalar(for deviceID: AudioDeviceID) -> Float? {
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

    private nonisolated static func readMuteFlag(for deviceID: AudioDeviceID) -> Bool? {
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

    private nonisolated static func readOutputRunningFlag(for deviceID: AudioDeviceID) -> Bool {
        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &runningAddress) else {
            return false
        }

        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &runningAddress, 0, nil, &size, &running)
        return status == noErr && size >= UInt32(MemoryLayout<UInt32>.size) && running != 0
    }

    private nonisolated static func readFloat32Property(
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
