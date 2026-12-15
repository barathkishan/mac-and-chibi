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

    public init(
        packs: [any CharacterPack] = [LuffyCharacterPack()],
        userDefaults: UserDefaults = .standard,
        defaultsKey: String = CharacterRegistry.activePackIDDefaultsKey,
        onActivePackChanged: (@Sendable (any CharacterPack) -> Void)? = nil
    ) {
        let initialPacks = Self.deduplicated(packs.isEmpty ? [LuffyCharacterPack()] : packs)
        self.userDefaults = userDefaults
        self.defaultsKey = defaultsKey
        self.packs = initialPacks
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
        if let index = packs.firstIndex(where: { $0.id == pack.id }) {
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

    /// Discovers valid character manifests inside a directory of `<id>/manifest.json` folders.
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
