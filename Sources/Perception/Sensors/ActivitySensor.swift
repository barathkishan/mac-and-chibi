import Foundation
import AppKit
import Darwin
import MacAndChibiCore

/// Monitors media playback, Downloads/Trash/Screenshot folders, and Universal Clipboard (S15–S17, S22, S28).
@MainActor
internal final class ActivitySensor {
    private final class CleanupState: @unchecked Sendable {
        private let lock = NSLock()
        var distributedObservers: [NSObjectProtocol] = []
        var workspaceObserver: NSObjectProtocol?
        var fileSources: [DispatchSourceFileSystemObject] = []
        var pasteboardTimer: Timer?

        func invalidateAll() {
            lock.lock()
            let dist = distributedObservers
            let ws = workspaceObserver
            let sources = fileSources
            let timer = pasteboardTimer
            distributedObservers = []
            workspaceObserver = nil
            fileSources = []
            pasteboardTimer = nil
            lock.unlock()

            let dnc = DistributedNotificationCenter.default()
            for observer in dist {
                dnc.removeObserver(observer)
            }
            if let ws {
                NSWorkspace.shared.notificationCenter.removeObserver(ws)
            }
            for source in sources {
                source.cancel()
            }
            timer?.invalidate()
        }
    }

    private static let remoteClipboardType = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")

    private static let incompleteDownloadExtensions: Set<String> = [
        "crdownload",
        "download",
        "part",
        "tmp"
    ]

    private static let imageExtensions: Set<String> = [
        "png",
        "jpg",
        "jpeg",
        "tiff",
        "heic",
        "webp",
        "gif",
        "pdf"
    ]

    var onEvent: ((MacEvent) -> Void)?
    private(set) var isMusicPlaying: Bool = false

    private var isRunning = false
    private var activeMusicBundleID: String?

    private var downloadsURL: URL
    private var trashURL: URL
    private var screenshotURL: URL

    private var knownDownloadFiles: Set<String> = []
    private var wasTrashNonEmpty: Bool = false
    private var knownScreenshotDirFiles: Set<String> = []

    private var lastPasteboardChangeCount: Int = 0
    private var shouldIgnoreNextClipboard: Bool = false

    private let cleanupState = CleanupState()
    private let watcherQueue = DispatchQueue(label: "com.macandchibi.perception.fs", qos: .utility)

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.downloadsURL = home.appendingPathComponent("Downloads", isDirectory: true)
        self.trashURL = home.appendingPathComponent(".Trash", isDirectory: true)
        self.screenshotURL = Self.resolveScreenshotDirectory(home: home)
    }

    deinit {
        cleanupState.invalidateAll()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        screenshotURL = Self.resolveScreenshotDirectory(home: FileManager.default.homeDirectoryForCurrentUser)
        knownDownloadFiles = Self.listNonHiddenFiles(in: downloadsURL, ignoreIncompleteDownloads: true)
        wasTrashNonEmpty = !Self.listTrashEntries(in: trashURL).isEmpty
        knownScreenshotDirFiles = Self.listNonHiddenFiles(in: screenshotURL, ignoreIncompleteDownloads: false)

        lastPasteboardChangeCount = NSPasteboard.general.changeCount
        shouldIgnoreNextClipboard = false

        installMediaObservers()
        installDirectoryWatchers()
        installPasteboardPoller()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        activeMusicBundleID = nil
        isMusicPlaying = false
        cleanupState.invalidateAll()
    }

    func ignoreNextClipboardChange() {
        shouldIgnoreNextClipboard = true
    }

    // MARK: - Media Playback (S15)

    private func installMediaObservers() {
        let dnc = DistributedNotificationCenter.default()

        let musicObserver = dnc.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let state = notification.userInfo?["Player State"] as? String
            Task { @MainActor [weak self] in
                self?.handlePlaybackNotification(playerState: state, bundleID: "com.apple.Music")
            }
        }

        let spotifyObserver = dnc.addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let state = notification.userInfo?["Player State"] as? String
            Task { @MainActor [weak self] in
                self?.handlePlaybackNotification(playerState: state, bundleID: "com.spotify.client")
            }
        }

        let terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, let bundleID else { return }
                if self.activeMusicBundleID == bundleID {
                    self.isMusicPlaying = false
                    self.activeMusicBundleID = nil
                }
            }
        }

        cleanupState.distributedObservers = [musicObserver, spotifyObserver]
        cleanupState.workspaceObserver = terminationObserver
    }

    private func handlePlaybackNotification(playerState: String?, bundleID: String) {
        guard isRunning, let playerState else { return }
        switch playerState {
        case "Playing":
            isMusicPlaying = true
            activeMusicBundleID = bundleID
        case "Paused", "Stopped":
            if activeMusicBundleID == nil || activeMusicBundleID == bundleID {
                isMusicPlaying = false
                if playerState == "Stopped" {
                    activeMusicBundleID = nil
                }
            }
        default:
            break
        }
    }

    // MARK: - File System Watchers (S16, S17, S28)

    private func installDirectoryWatchers() {
        var sources: [DispatchSourceFileSystemObject] = []

        if let downloadsSource = makeDirectorySource(for: downloadsURL, handler: { [weak self] in
            self?.handleDownloadsChanged()
        }) {
            sources.append(downloadsSource)
        }

        if let trashSource = makeDirectorySource(for: trashURL, handler: { [weak self] in
            self?.handleTrashChanged()
        }) {
            sources.append(trashSource)
        }

        if let screenshotSource = makeDirectorySource(for: screenshotURL, handler: { [weak self] in
            self?.handleScreenshotDirectoryChanged()
        }) {
            sources.append(screenshotSource)
        }

        cleanupState.fileSources = sources
    }

    private func makeDirectorySource(
        for directoryURL: URL,
        handler: @escaping @MainActor () -> Void
    ) -> DispatchSourceFileSystemObject? {
        let fd = open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else {
            return nil
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: watcherQueue
        )

        source.setEventHandler {
            Task { @MainActor in
                handler()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        return source
    }

    private func handleDownloadsChanged() {
        guard isRunning else { return }
        let current = Self.listNonHiddenFiles(in: downloadsURL, ignoreIncompleteDownloads: true)
        let added = current.subtracting(knownDownloadFiles).sorted()
        knownDownloadFiles = current

        for filename in added.prefix(3) {
            onEvent?(.newDownloadArrived(filename: filename))
        }
    }

    private func handleTrashChanged() {
        guard isRunning else { return }
        let entries = Self.listTrashEntries(in: trashURL)
        let isNowNonEmpty = !entries.isEmpty
        if wasTrashNonEmpty && !isNowNonEmpty {
            onEvent?(.trashEmptied)
        }
        wasTrashNonEmpty = isNowNonEmpty
    }

    private func handleScreenshotDirectoryChanged() {
        guard isRunning else { return }
        let current = Self.listNonHiddenFiles(in: screenshotURL, ignoreIncompleteDownloads: false)
        let added = current.subtracting(knownScreenshotDirFiles).sorted()
        knownScreenshotDirFiles = current

        let customPrefix = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "name")
        let didCaptureScreenshot = added.contains { filename in
            let fileURL = screenshotURL.appendingPathComponent(filename)
            return Self.isScreenshotFile(url: fileURL, filename: filename, customPrefix: customPrefix)
        }

        if didCaptureScreenshot {
            onEvent?(.screenshotTaken)
        }
    }

    // MARK: - Universal Clipboard (S22)

    private func installPasteboardPoller() {
        let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPasteboard()
            }
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        cleanupState.pasteboardTimer = timer
    }

    private func pollPasteboard() {
        guard isRunning else { return }

        let pasteboard = NSPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = currentCount

        if shouldIgnoreNextClipboard {
            shouldIgnoreNextClipboard = false
            return
        }

        if let types = pasteboard.types, types.contains(Self.remoteClipboardType) {
            onEvent?(.remoteClipboardSynced)
        }
    }

    // MARK: - Directory & Metadata Helpers

    private static func resolveScreenshotDirectory(home: URL) -> URL {
        let desktop = home.appendingPathComponent("Desktop", isDirectory: true)
        guard let rawLocation = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
              !rawLocation.isEmpty
        else {
            return desktop
        }

        let expanded = NSString(string: rawLocation).expandingTildeInPath
        let candidate = URL(fileURLWithPath: expanded, isDirectory: true)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return candidate
        }
        return desktop
    }

    private static func listNonHiddenFiles(in directory: URL, ignoreIncompleteDownloads: Bool) -> Set<String> {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return []
        }

        var result: Set<String> = []
        for name in names {
            if name.hasPrefix(".") { continue }
            if ignoreIncompleteDownloads {
                let ext = (name as NSString).pathExtension.lowercased()
                if incompleteDownloadExtensions.contains(ext) {
                    continue
                }
            }
            result.insert(name)
        }
        return result
    }

    private static func listTrashEntries(in directory: URL) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        return names.filter { $0 != ".DS_Store" && $0 != ".localized" }
    }

    private static func isScreenshotFile(url: URL, filename: String, customPrefix: String?) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard imageExtensions.contains(ext) else { return false }

        // Check macOS Spotlight screen capture extended attribute first (works across all locales).
        let xattrSize = getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0)
        if xattrSize > 0 {
            return true
        }

        if filename.hasPrefix("Screenshot ") || filename.hasPrefix("Screen Shot ") || filename.hasPrefix("CleanShot ") {
            return true
        }
        if let customPrefix, !customPrefix.isEmpty, filename.hasPrefix(customPrefix) {
            return true
        }
        return false
    }
}
