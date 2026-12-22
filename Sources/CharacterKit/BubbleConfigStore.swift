import AppKit
import Darwin
import Foundation
import MacAndChibiCore

/// Loads bundled character bubble phrases, merges per-key user overrides from Application Support,
/// supports programmatic editing for Settings UI, and live-reloads external edits via `DispatchSource`.
public final class BubbleConfigStore: @unchecked Sendable {
    public private(set) var userOverrideURL: URL
    public private(set) var lastLoadError: String?

    private let fileManager: FileManager
    private let watchUserOverrides: Bool
    private let usesManagedDefaultPath: Bool
    private let lock = NSLock()
    private let watchQueue = DispatchQueue(label: "com.macandchibi.bubbleConfigWatcher", qos: .utility)

    private var allowLegacyFallback: Bool
    private var defaultConfigURL: URL?
    private var defaultPhrases: [String: [String]] = [:]
    private var userOverrides: [String: [String]] = [:]
    private var mergedPhrases: [String: [String]] = [:]
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var pendingWatchWorkItem: DispatchWorkItem?
    private var onReload: (@Sendable ([String: [String]]) -> Void)?
    private var isClosed = false

    /// Default per-character user-editable override path at
    /// `~/Library/Application Support/MacAndChibi/bubbles_<characterID>.json`
    /// (or legacy `bubbles.json` when `preferLegacyDefaultFilename == true` or `characterID` is empty).
    public static func defaultUserConfigURL(
        characterID: String,
        preferLegacyDefaultFilename: Bool = false,
        fileManager: FileManager = .default
    ) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let sanitized = characterID.trimmingCharacters(in: .whitespacesAndNewlines)
        let filename = (preferLegacyDefaultFilename || sanitized.isEmpty)
            ? "bubbles.json"
            : "bubbles_\(sanitized).json"
        return appSupport
            .appendingPathComponent("MacAndChibi", isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    /// Legacy shared user-editable override path at `~/Library/Application Support/MacAndChibi/bubbles.json`.
    public static func defaultUserConfigURL(fileManager: FileManager = .default) -> URL {
        defaultUserConfigURL(
            characterID: "",
            preferLegacyDefaultFilename: true,
            fileManager: fileManager
        )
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
            characterID: pack.id,
            watchUserOverrides: watchUserOverrides,
            fileManager: fileManager,
            onReload: onReload
        )
    }

    public init(
        defaultConfigURL: URL? = nil,
        overrideURL: URL? = nil,
        characterID: String = "default",
        watchUserOverrides: Bool = true,
        fileManager: FileManager = .default,
        onReload: (@Sendable ([String: [String]]) -> Void)? = nil
    ) {
        self.defaultConfigURL = defaultConfigURL
        self.usesManagedDefaultPath = (overrideURL == nil)
        self.allowLegacyFallback = (overrideURL == nil)
        self.userOverrideURL = (overrideURL ?? Self.defaultUserConfigURL(characterID: characterID, fileManager: fileManager)).standardizedFileURL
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

    /// Updates the bundled default `bubbles.json` from a `CharacterPack`, switches the managed
    /// per-character user override file if needed, and reloads.
    @discardableResult
    public func loadDefaults(from pack: any CharacterPack) -> [String: [String]] {
        var oldWatcher: DispatchSourceFileSystemObject?
        lock.lock()
        if usesManagedDefaultPath {
            let nextOverrideURL = Self.defaultUserConfigURL(characterID: pack.id, fileManager: fileManager).standardizedFileURL
            if nextOverrideURL != userOverrideURL {
                userOverrideURL = nextOverrideURL
                allowLegacyFallback = false
                pendingWatchWorkItem?.cancel()
                pendingWatchWorkItem = nil
                oldWatcher = fileWatcher
                fileWatcher = nil
            }
        }
        lock.unlock()
        oldWatcher?.cancel()
        return setDefaultConfigURL(pack.defaultBubblesURL())
    }

    /// Ensures `userOverrideURL` exists on disk (seeded from existing legacy overrides or bundled defaults if missing)
    /// and starts watching it.
    @discardableResult
    public func ensureEditableUserConfigExists() -> URL {
        lock.lock()
        let overrideURL = userOverrideURL
        let currentDefaultURL = defaultConfigURL
        let cachedDefaults = defaultPhrases
        let cachedMerged = mergedPhrases
        let hasOverrides = !userOverrides.isEmpty
        lock.unlock()

        if !fileManager.fileExists(atPath: overrideURL.path) {
            if hasOverrides, let data = Self.encodePrettyJSON(cachedMerged) {
                let parentDir = overrideURL.deletingLastPathComponent()
                try? fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
                try? data.write(to: overrideURL, options: .atomic)
            } else {
                writeDefaultsAtomically(
                    to: overrideURL,
                    defaultURL: currentDefaultURL,
                    cachedDefaults: cachedDefaults
                )
            }
        } else {
            let parentDir = overrideURL.deletingLastPathComponent()
            try? fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        lock.lock()
        if watchUserOverrides {
            startWatchingIfNeededLocked()
        }
        lock.unlock()

        return overrideURL
    }

    /// Overwrites `userOverrideURL` atomically with bundled defaults, clears `lastLoadError`, and reloads.
    @discardableResult
    public func resetUserOverridesToDefaults() -> [String: [String]] {
        lock.lock()
        let currentDefaultURL = defaultConfigURL
        let cachedDefaults = defaultPhrases
        let overrideURL = userOverrideURL
        pendingWatchWorkItem?.cancel()
        pendingWatchWorkItem = nil
        let oldWatcher = fileWatcher
        fileWatcher = nil
        userOverrides = [:]
        lastLoadError = nil
        lock.unlock()

        oldWatcher?.cancel()

        writeDefaultsAtomically(
            to: overrideURL,
            defaultURL: currentDefaultURL,
            cachedDefaults: cachedDefaults
        )

        return performReload(notify: true)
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

    /// Updates the in-memory phrase list for `key` (empty array explicitly silences `key`).
    /// Call `saveUserOverrides()` to persist changes atomically to `userOverrideURL`.
    public func setPhrases(_ phrases: [String], for key: String) {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }

        let cleaned = phrases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let callback: (@Sendable ([String: [String]]) -> Void)?
        let mergedSnapshot: [String: [String]]

        lock.lock()
        userOverrides[trimmedKey] = cleaned
        mergedPhrases[trimmedKey] = cleaned
        mergedSnapshot = mergedPhrases
        callback = onReload
        lock.unlock()

        callback?(mergedSnapshot)
    }

    /// Atomically persists the current merged bubble phrase overrides to `userOverrideURL`.
    @discardableResult
    public func saveUserOverrides() -> Bool {
        lock.lock()
        let overrideURL = userOverrideURL
        let payload = mergedPhrases
        lock.unlock()

        let parentDir = overrideURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
            guard let data = Self.encodePrettyJSON(payload) else {
                lock.lock()
                lastLoadError = "Failed to encode bubble overrides as JSON."
                lock.unlock()
                return false
            }
            try data.write(to: overrideURL, options: .atomic)
            lock.lock()
            lastLoadError = nil
            if watchUserOverrides {
                startWatchingIfNeededLocked()
            }
            lock.unlock()
            return true
        } catch {
            lock.lock()
            lastLoadError = "Failed to save \(overrideURL.lastPathComponent): \(error.localizedDescription)"
            lock.unlock()
            return false
        }
    }

    /// Creates the editable user override file if needed and opens it in macOS's default editor.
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
        let overrideURL = userOverrideURL
        let canUseLegacy = usesManagedDefaultPath && allowLegacyFallback
        lock.unlock()

        let loadedDefaults = Self.loadDictionary(from: currentDefaultURL, fileManager: fileManager)
        let resolvedDefaults = loadedDefaults ?? (currentDefaultURL == nil ? [:] : previousDefaults)

        let activeOverrideURL: URL
        if fileManager.fileExists(atPath: overrideURL.path) {
            activeOverrideURL = overrideURL
        } else if canUseLegacy {
            let legacyURL = Self.defaultUserConfigURL(fileManager: fileManager).standardizedFileURL
            if legacyURL != overrideURL && fileManager.fileExists(atPath: legacyURL.path) {
                activeOverrideURL = legacyURL
            } else {
                activeOverrideURL = overrideURL
            }
        } else {
            activeOverrideURL = overrideURL
        }

        let overrideExists = fileManager.fileExists(atPath: activeOverrideURL.path)
        let loadedOverrides = Self.loadDictionary(from: activeOverrideURL, fileManager: fileManager)

        var merged = resolvedDefaults
        let resolvedOverrides: [String: [String]]
        let reloadError: String?
        if let loadedOverrides {
            resolvedOverrides = loadedOverrides
            for (key, phrases) in loadedOverrides {
                merged[key] = phrases
            }
            reloadError = nil
        } else if overrideExists {
            // Preserve valid defaults when the user is mid-edit or has temporarily invalid JSON.
            resolvedOverrides = [:]
            merged = resolvedDefaults
            reloadError = "Invalid JSON in \(activeOverrideURL.lastPathComponent); using defaults."
        } else {
            resolvedOverrides = [:]
            reloadError = nil
        }

        let callback: (@Sendable ([String: [String]]) -> Void)?
        lock.lock()
        defaultPhrases = resolvedDefaults
        userOverrides = resolvedOverrides
        mergedPhrases = merged
        lastLoadError = reloadError
        if watchUserOverrides {
            startWatchingIfNeededLocked()
        }
        callback = notify ? onReload : nil
        lock.unlock()

        callback?(merged)
        return merged
    }

    private func writeDefaultsAtomically(
        to overrideURL: URL,
        defaultURL: URL?,
        cachedDefaults: [String: [String]]
    ) {
        let parentDir = overrideURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)

        if let defaultURL,
           let data = try? Data(contentsOf: defaultURL) {
            try? data.write(to: overrideURL, options: .atomic)
        } else if !cachedDefaults.isEmpty,
                  let data = Self.encodePrettyJSON(cachedDefaults) {
            try? data.write(to: overrideURL, options: .atomic)
        } else if let emptyData = "{}\n".data(using: .utf8) {
            try? emptyData.write(to: overrideURL, options: .atomic)
        }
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
