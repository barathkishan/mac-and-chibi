import Foundation
import MacAndChibiCore

/// Discovers, registers, and persists the active `CharacterPack`.
public final class CharacterRegistry: @unchecked Sendable {
    public static let activePackIDDefaultsKey = "MacAndChibi.activeCharacterPackID"

    private let lock = NSLock()
    private let userDefaults: UserDefaults
    private let defaultsKey: String
    private var packs: [any CharacterPack]
    private var selectedPack: any CharacterPack
    private var hasOnlyFallbackPack: Bool
    private var onActivePackChanged: (@Sendable (any CharacterPack) -> Void)?

    public var availablePacks: [any CharacterPack] {
        lock.lock()
        let copy = packs
        lock.unlock()
        return copy
    }

    public var activePack: any CharacterPack {
        lock.lock()
        let current = selectedPack
        lock.unlock()
        return current
    }

    public var activePackID: String {
        activePack.id
    }

    /// Default user-installed character packs folder at `~/Library/Application Support/MacAndChibi/CharacterPacks`.
    public static func defaultUserPacksDirectoryURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("MacAndChibi", isDirectory: true)
            .appendingPathComponent("CharacterPacks", isDirectory: true)
    }

    public init(
        packs: [any CharacterPack] = [],
        userDefaults: UserDefaults = .standard,
        defaultsKey: String = CharacterRegistry.activePackIDDefaultsKey,
        onActivePackChanged: (@Sendable (any CharacterPack) -> Void)? = nil
    ) {
        let deduplicated = Self.deduplicated(packs)
        let usingFallback = deduplicated.isEmpty
        let initialPacks: [any CharacterPack] = usingFallback ? [FallbackEmptyCharacterPack()] : deduplicated

        self.userDefaults = userDefaults
        self.defaultsKey = defaultsKey
        self.packs = initialPacks
        self.hasOnlyFallbackPack = usingFallback
        self.onActivePackChanged = onActivePackChanged

        if let savedID = userDefaults.string(forKey: defaultsKey),
           let savedPack = initialPacks.first(where: { $0.id == savedID }) {
            self.selectedPack = savedPack
        } else {
            self.selectedPack = initialPacks[0]
        }
    }

    /// Updates the callback invoked whenever `activePack` changes.
    public func setOnActivePackChanged(_ handler: (@Sendable (any CharacterPack) -> Void)?) {
        lock.lock()
        onActivePackChanged = handler
        lock.unlock()
    }

    /// Registers a new `CharacterPack` (or replaces an existing pack with the same `id`).
    public func register(_ pack: any CharacterPack) {
        var changedPack: (any CharacterPack)?
        let callback: (@Sendable (any CharacterPack) -> Void)?

        lock.lock()
        if hasOnlyFallbackPack {
            packs = [pack]
            selectedPack = pack
            hasOnlyFallbackPack = false
            changedPack = pack
        } else if let index = packs.firstIndex(where: { $0.id == pack.id }) {
            packs[index] = pack
            if selectedPack.id == pack.id {
                selectedPack = pack
                changedPack = pack
            }
        } else {
            packs.append(pack)
            if let savedID = userDefaults.string(forKey: defaultsKey), savedID == pack.id {
                selectedPack = pack
                changedPack = pack
            }
        }
        callback = onActivePackChanged
        lock.unlock()

        if let changedPack {
            callback?(changedPack)
        }
    }

    /// Scans `directoryURL` (defaulting to `defaultUserPacksDirectoryURL`) for subdirectories and `*.chibipack`
    /// folders containing a valid `manifest.json`, registers each as a `DynamicFolderCharacterPack`,
    /// and returns the registered pack IDs in deterministic sorted order.
    @discardableResult
    public func loadExternalPacks(
        from directoryURL: URL? = nil,
        fileManager: FileManager = .default
    ) -> [String] {
        let rootURL = (directoryURL ?? Self.defaultUserPacksDirectoryURL(fileManager: fileManager)).standardizedFileURL
        guard let entries = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let sortedEntries = entries.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var loadedIDs: [String] = []

        for entry in sortedEntries {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: entry.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                continue
            }

            let manifestURL = entry.appendingPathComponent("manifest.json", isDirectory: false)
            guard fileManager.fileExists(atPath: manifestURL.path) else {
                continue
            }

            guard let dynamicPack = try? DynamicFolderCharacterPack(directoryURL: entry, fileManager: fileManager) else {
                continue
            }

            register(dynamicPack)
            loadedIDs.append(dynamicPack.id)
        }

        return loadedIDs
    }

    /// Selects the registered `CharacterPack` matching `id` and persists the choice in `UserDefaults`.
    @discardableResult
    public func selectPack(id: String) -> Bool {
        let chosen: any CharacterPack
        let callback: (@Sendable (any CharacterPack) -> Void)?

        lock.lock()
        guard let found = packs.first(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        selectedPack = found
        userDefaults.set(id, forKey: defaultsKey)
        chosen = found
        callback = onActivePackChanged
        lock.unlock()

        callback?(chosen)
        return true
    }

    /// Looks up a registered `CharacterPack` by its `id`.
    public func pack(withID id: String) -> (any CharacterPack)? {
        lock.lock()
        let found = packs.first(where: { $0.id == id })
        lock.unlock()
        return found
    }

    /// Discovers valid character manifests inside a directory of `<id>/manifest.json` or `*.chibipack/manifest.json` folders.
    public static func discoverManifests(
        in charactersRootURL: URL,
        fileManager: FileManager = .default
    ) -> [CharacterManifest] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: charactersRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries.compactMap { entry in
            let manifestURL = entry.appendingPathComponent("manifest.json", isDirectory: false)
            guard fileManager.fileExists(atPath: manifestURL.path) else { return nil }
            return try? CharacterManifest.load(from: manifestURL)
        }
        .sorted { $0.id < $1.id }
    }

    private static func deduplicated(_ list: [any CharacterPack]) -> [any CharacterPack] {
        var result: [any CharacterPack] = []
        var seen = Set<String>()
        for pack in list {
            if seen.insert(pack.id).inserted {
                result.append(pack)
            }
        }
        return result
    }
}

/// Internal minimal placeholder used only if `CharacterRegistry` is instantiated with an empty pack list.
private struct FallbackEmptyCharacterPack: CharacterPack {
    let id = "default"
    let displayName = "Companion"
    let author = "System"
    let tagline = "Placeholder Companion"
    let motionProfile = MotionProfile()
    let abilityProfile = AbilityProfile()
    let personalityWeights = PersonalityWeights()
    let menuBarIconName = "menubar"

    func presentation(for intent: CompanionIntent) -> IntentPresentation {
        IntentPresentation(primaryPose: .idle_sit)
    }

    func spriteURL(for pose: PoseID) -> URL? { nil }
    func defaultBubblesURL() -> URL? { nil }
    func menuBarIconURL() -> URL? { nil }
}
