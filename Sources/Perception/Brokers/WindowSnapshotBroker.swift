import Foundation
import AppKit
import CoreGraphics

/// Lightweight, Sendable identity snapshot for a running application PID.
internal struct AppMetadata: Sendable, Equatable {
    let name: String
    let bundleID: String?
}

/// Lightweight, Sendable snapshot of a single CoreGraphics on-screen window dictionary.
internal struct RawWindowEntry: Sendable, Equatable {
    let windowID: UInt32
    let ownerPID: pid_t
    let ownerName: String
    let windowName: String?
    let layer: Int
    let alpha: Double
    let isOnScreen: Bool
    let quartzBounds: CGRect
}

/// Combined single-fetch window & app metadata snapshot shared by WindowSensor and ScreenShareSensor.
internal struct WindowListSnapshot: Sendable {
    let rawWindows: [RawWindowEntry]
    let appsSnapshot: [pid_t: AppMetadata]
}

/// Centralizes CoreGraphics on-screen window enumeration and event-driven running-app tracking.
/// Eliminates duplicate CGWindowListCopyWindowInfo calls and per-tick runningApplications rebuilds.
@MainActor
internal final class WindowSnapshotBroker {
    private final class CleanupState: @unchecked Sendable {
        private let lock = NSLock()
        private var workspaceObservers: [NSObjectProtocol] = []

        func setObservers(_ observers: [NSObjectProtocol]) {
            lock.lock()
            let previous = workspaceObservers
            workspaceObservers = observers
            lock.unlock()

            let center = NSWorkspace.shared.notificationCenter
            for observer in previous {
                center.removeObserver(observer)
            }
        }

        func invalidateAll() {
            setObservers([])
        }
    }

    /// Event-driven map of currently running applications keyed by PID.
    private(set) var appsByPID: [pid_t: NSRunningApplication] = [:]

    private var cachedAppsSnapshot: [pid_t: AppMetadata] = [:]
    private var isRunning = false
    private let cleanupState = CleanupState()
    private let fetchQueue = DispatchQueue(
        label: "com.macandchibi.perception.window-broker",
        qos: .utility
    )

    init() {}

    deinit {
        cleanupState.invalidateAll()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        populateRunningApplications()
        installWorkspaceObservers()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        cleanupState.invalidateAll()
        appsByPID.removeAll()
        cachedAppsSnapshot.removeAll()
    }

    /// Fetches all on-screen windows ONCE on a background utility queue, paired with the cached app map.
    func fetchSnapshotAsync() async -> WindowListSnapshot {
        ensurePopulatedIfNeeded()
        let apps = cachedAppsSnapshot
        let rawWindows = await withCheckedContinuation { continuation in
            fetchQueue.async {
                let entries = Self.copyOnScreenWindowEntries()
                continuation.resume(returning: entries)
            }
        }
        return WindowListSnapshot(rawWindows: rawWindows, appsSnapshot: apps)
    }

    /// Synchronous single-fetch fallback used for the immediate initial tick on start().
    func fetchSnapshotSync() -> WindowListSnapshot {
        ensurePopulatedIfNeeded()
        let entries = Self.copyOnScreenWindowEntries()
        return WindowListSnapshot(rawWindows: entries, appsSnapshot: cachedAppsSnapshot)
    }

    // MARK: - Running Application Cache

    private func ensurePopulatedIfNeeded() {
        if appsByPID.isEmpty {
            populateRunningApplications()
        }
    }

    private func populateRunningApplications() {
        var runningMap: [pid_t: NSRunningApplication] = [:]
        var metadataMap: [pid_t: AppMetadata] = [:]

        let runningApps = NSWorkspace.shared.runningApplications
        runningMap.reserveCapacity(runningApps.count)
        metadataMap.reserveCapacity(runningApps.count)

        for app in runningApps {
            let pid = app.processIdentifier
            runningMap[pid] = app
            metadataMap[pid] = AppMetadata(
                name: app.localizedName ?? "",
                bundleID: app.bundleIdentifier
            )
        }

        appsByPID = runningMap
        cachedAppsSnapshot = metadataMap
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter

        let launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let name = app.localizedName ?? ""
            let bundleID = app.bundleIdentifier
            Task { @MainActor [weak self] in
                self?.recordLaunchedApp(pid: pid, name: name, bundleID: bundleID)
            }
        }

        let terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.recordTerminatedApp(pid: pid)
            }
        }

        let activateObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let name = app.localizedName ?? ""
            let bundleID = app.bundleIdentifier
            Task { @MainActor [weak self] in
                self?.recordActivatedAppIfMissing(pid: pid, name: name, bundleID: bundleID)
            }
        }

        cleanupState.setObservers([launchObserver, terminateObserver, activateObserver])
    }

    private func recordLaunchedApp(
        pid: pid_t,
        name: String,
        bundleID: String?
    ) {
        guard isRunning else { return }
        if let app = NSRunningApplication(processIdentifier: pid) {
            appsByPID[pid] = app
        }
        cachedAppsSnapshot[pid] = AppMetadata(name: name, bundleID: bundleID)
    }

    private func recordTerminatedApp(pid: pid_t) {
        guard isRunning else { return }
        appsByPID.removeValue(forKey: pid)
        cachedAppsSnapshot.removeValue(forKey: pid)
    }

    private func recordActivatedAppIfMissing(
        pid: pid_t,
        name: String,
        bundleID: String?
    ) {
        guard isRunning else { return }
        if appsByPID[pid] == nil, let app = NSRunningApplication(processIdentifier: pid) {
            appsByPID[pid] = app
        }
        if cachedAppsSnapshot[pid] == nil {
            cachedAppsSnapshot[pid] = AppMetadata(name: name, bundleID: bundleID)
        }
    }

    // MARK: - CoreGraphics Fetch

    private nonisolated static func copyOnScreenWindowEntries() -> [RawWindowEntry] {
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var entries: [RawWindowEntry] = []
        entries.reserveCapacity(rawList.count)

        for info in rawList {
            guard let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber else {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else {
                continue
            }

            let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let ownerPID = pid_t(pidNumber.int32Value)
            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let windowName = info[kCGWindowName as String] as? String
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let isOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true

            entries.append(
                RawWindowEntry(
                    windowID: windowID,
                    ownerPID: ownerPID,
                    ownerName: ownerName,
                    windowName: windowName,
                    layer: layer,
                    alpha: alpha,
                    isOnScreen: isOnScreen,
                    quartzBounds: quartzBounds
                )
            )
        }

        return entries
    }
}
