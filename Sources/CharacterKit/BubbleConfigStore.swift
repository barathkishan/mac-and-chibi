import AppKit
import Darwin
import Foundation
import MacAndChibiCore

/// Loads bundled character bubble phrases, merges per-key user overrides from Application Support,
/// and live-reloads changes via `DispatchSource`.
public final class BubbleConfigStore: @unchecked Sendable {
    public let userOverrideURL: URL

    private let fileManager: FileManager
    private let watchUserOverrides: Bool
    private let lock = NSLock()
    private let watchQueue = DispatchQueue(label: "com.macandchibi.bubbleConfigWatcher", qos: .utility)

    private var defaultConfigURL: URL?
    private var defaultPhrases: [String: [String]] = [:]
    private var mergedPhrases: [String: [String]] = [:]
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var pendingWatchWorkItem: DispatchWorkItem?
    private var onReload: (@Sendable ([String: [String]]) -> Void)?
    private var isClosed = false

    /// Default user-editable override path at `~/Library/Application Support/MacAndChibi/bubbles.json`.
    public static func defaultUserConfigURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("MacAndChibi", isDirectory: true)
            .appendingPathComponent("bubbles.json", isDirectory: false)
    }

    public convenience init(
        pack: any CharacterPack,
        overrideURL: URL? = nil,
        watchUserOverrides: Bool = true,
        fileManager: FileManager = .default,
        onReload: (@Sendable ([String: [String]]) -> Void)? = nil
    ) {
        self.init(
            defaultConfigURL: pack.defaultBubblesURL(),
            overrideURL: overrideURL,
            watchUserOverrides: watchUserOverrides,
            fileManager: fileManager,
            onReload: onReload
        )
    }

    public init(
        defaultConfigURL: URL? = nil,
        overrideURL: URL? = nil,
        watchUserOverrides: Bool = true,
        fileManager: FileManager = .default,
        onReload: (@Sendable ([String: [String]]) -> Void)? = nil
    ) {
        self.defaultConfigURL = defaultConfigURL
        self.userOverrideURL = (overrideURL ?? Self.defaultUserConfigURL(fileManager: fileManager)).standardizedFileURL
        self.watchUserOverrides = watchUserOverrides
        self.fileManager = fileManager
        self.onReload = onReload

        _ = performReload(notify: false)
    }

    deinit {
        lock.lock()
        isClosed = true
        pendingWatchWorkItem?.cancel()
        pendingWatchWorkItem = nil
        let watcher = fileWatcher
        fileWatcher = nil
        lock.unlock()
        watcher?.cancel()
    }

    /// Updates the bundled default `bubbles.json` URL (e.g., after switching CharacterPacks) and reloads.
    @discardableResult
    public func setDefaultConfigURL(_ url: URL?) -> [String: [String]] {
        lock.lock()
        defaultConfigURL = url
        lock.unlock()
        return performReload(notify: true)
    }

    /// Updates the bundled default `bubbles.json` from a `CharacterPack` and reloads.
    @discardableResult
    public func loadDefaults(from pack: any CharacterPack) -> [String: [String]] {
        setDefaultConfigURL(pack.defaultBubblesURL())
    }

    /// Ensures `userOverrideURL` exists on disk (seeded from bundled defaults if missing) and starts watching it.
    @discardableResult
    public func ensureEditableUserConfigExists() -> URL {
        let parentDir = userOverrideURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)

        if !fileManager.fileExists(atPath: userOverrideURL.path) {
            lock.lock()
            let currentDefaultURL = defaultConfigURL
            let cachedDefaults = defaultPhrases
            lock.unlock()

            if let currentDefaultURL,
               let data = try? Data(contentsOf: currentDefaultURL) {
                try? data.write(to: userOverrideURL, options: .atomic)
            } else if !cachedDefaults.isEmpty,
                      let data = Self.encodePrettyJSON(cachedDefaults) {
                try? data.write(to: userOverrideURL, options: .atomic)
            } else if let emptyData = "{}\n".data(using: .utf8) {
                try? emptyData.write(to: userOverrideURL, options: .atomic)
            }
        }

        lock.lock()
        if watchUserOverrides {
            startWatchingIfNeededLocked()
        }
        lock.unlock()

        return userOverrideURL
    }

    /// Reloads bundled defaults and merges any user override keys on top.
    @discardableResult
    public func reload() -> [String: [String]] {
        performReload(notify: true)
    }

    /// Returns a random phrase configured for `key`, or `nil` if missing/empty.
    public func phrase(for key: String?) -> String? {
        guard let key, !key.isEmpty else { return nil }
        lock.lock()
        let candidates = mergedPhrases[key] ?? []
        lock.unlock()

        let nonEmpty = candidates.filter { !$0.isEmpty }
        return nonEmpty.randomElement()
    }

    /// Returns all configured phrases for `key`.
    public func phrases(for key: String) -> [String] {
        lock.lock()
        let result = mergedPhrases[key] ?? []
        lock.unlock()
        return result
    }

    /// Returns a snapshot of all merged bubble phrases.
    public func allPhrases() -> [String: [String]] {
        lock.lock()
        let snapshot = mergedPhrases
        lock.unlock()
        return snapshot
    }

    /// Creates the editable user `bubbles.json` if needed and opens it in macOS's default editor.
    @discardableResult
    public func openUserConfigInDefaultEditor() -> Bool {
        let url = ensureEditableUserConfigExists()
        return NSWorkspace.shared.open(url)
    }

    // MARK: - Private

    @discardableResult
    private func performReload(notify: Bool) -> [String: [String]] {
        lock.lock()
        let currentDefaultURL = defaultConfigURL
        let previousDefaults = defaultPhrases
        lock.unlock()

        let loadedDefaults = Self.loadDictionary(from: currentDefaultURL, fileManager: fileManager)
        let resolvedDefaults = loadedDefaults ?? (currentDefaultURL == nil ? [:] : previousDefaults)

        let overrideExists = fileManager.fileExists(atPath: userOverrideURL.path)
        let loadedOverrides = Self.loadDictionary(from: userOverrideURL, fileManager: fileManager)

        var merged = resolvedDefaults
        if let loadedOverrides {
            for (key, phrases) in loadedOverrides {
                merged[key] = phrases
            }
        } else if overrideExists {
            // Preserve valid defaults when the user is mid-edit or has temporarily invalid JSON.
            merged = resolvedDefaults
        }

        let callback: (@Sendable ([String: [String]]) -> Void)?
        lock.lock()
        defaultPhrases = resolvedDefaults
        mergedPhrases = merged
        if watchUserOverrides {
            startWatchingIfNeededLocked()
        }
        callback = notify ? onReload : nil
        lock.unlock()

        callback?(merged)
        return merged
    }

    private func startWatchingIfNeededLocked() {
        guard !isClosed,
              fileWatcher == nil,
              fileManager.fileExists(atPath: userOverrideURL.path) else {
            return
        }

        let fd = Darwin.open(userOverrideURL.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .delete, .rename, .revoke],
            queue: watchQueue
        )

        source.setCancelHandler {
            Darwin.close(fd)
        }

        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            let flags = source.data
            if flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke) {
                self.scheduleReattachAndReload()
            } else {
                self.scheduleDebouncedReload()
            }
        }

        fileWatcher = source
        source.resume()
    }

    private func scheduleDebouncedReload() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        pendingWatchWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.performReload(notify: true)
        }
        pendingWatchWorkItem = item
        lock.unlock()

        watchQueue.asyncAfter(deadline: .now() + 0.03, execute: item)
    }

    private func scheduleReattachAndReload() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        pendingWatchWorkItem?.cancel()
        let oldWatcher = fileWatcher
        fileWatcher = nil

        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let closed = self.isClosed
            if !closed && self.watchUserOverrides {
                self.startWatchingIfNeededLocked()
            }
            self.lock.unlock()

            if !closed {
                self.performReload(notify: true)
            }
        }
        pendingWatchWorkItem = item
        lock.unlock()

        oldWatcher?.cancel()
        watchQueue.asyncAfter(deadline: .now() + 0.05, execute: item)
    }

    private static func loadDictionary(from url: URL?, fileManager: FileManager) -> [String: [String]]? {
        guard let url, fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: FlexiblePhraseValue].self, from: data) else {
            return nil
        }
        return decoded.mapValues { $0.values }
    }

    private static func encodePrettyJSON(_ dictionary: [String: [String]]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(dictionary)
    }
}

private enum FlexiblePhraseValue: Decodable {
    case single(String)
    case multiple([String])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let array = try? container.decode([String].self) {
            self = .multiple(array)
        } else {
            let value = try container.decode(String.self)
            self = .single(value)
        }
    }

    var values: [String] {
        switch self {
        case .single(let value):
            return [value]
        case .multiple(let array):
            return array
        }
    }
}
