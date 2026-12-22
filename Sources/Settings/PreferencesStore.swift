import Combine
import Foundation
import MacAndChibiCore

/// Main-actor observable store persisting user-configurable `CompanionPreferences`
/// in `UserDefaults` under `"MacAndChibi.preferences.v2"`.
@MainActor
public final class PreferencesStore: ObservableObject {
    public nonisolated static let defaultStorageKey = "MacAndChibi.preferences.v2"

    @Published public var preferences: CompanionPreferences {
        didSet {
            guard preferences != oldValue else { return }
            persist(preferences)
            onPreferencesChanged?(preferences)
        }
    }

    public var onPreferencesChanged: ((CompanionPreferences) -> Void)?

    private let userDefaults: UserDefaults
    private let storageKey: String

    public init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = PreferencesStore.defaultStorageKey
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        self.preferences = Self.load(from: userDefaults, key: storageKey)
    }

    /// Adds a trimmed, deduplicated macOS app bundle identifier to the per-app quiet list.
    public func addQuietApp(bundleID: String) {
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        guard !preferences.quietAppBundleIDs.contains(where: {
            $0.caseInsensitiveCompare(normalized) == .orderedSame
        }) else {
            return
        }
        var updated = preferences
        updated.quietAppBundleIDs.append(normalized)
        preferences = updated
    }

    /// Removes a macOS app bundle identifier from the per-app quiet list.
    public func removeQuietApp(bundleID: String) {
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        var updated = preferences
        updated.quietAppBundleIDs.removeAll {
            $0 == normalized || $0.caseInsensitiveCompare(normalized) == .orderedSame
        }
        if updated != preferences {
            preferences = updated
        }
    }

    // MARK: - Persistence

    private func persist(_ value: CompanionPreferences) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        userDefaults.set(data, forKey: storageKey)
    }

    private static func load(from userDefaults: UserDefaults, key: String) -> CompanionPreferences {
        guard let data = userDefaults.data(forKey: key),
              var decoded = try? JSONDecoder().decode(CompanionPreferences.self, from: data) else {
            return CompanionPreferences()
        }
        decoded.quietAppBundleIDs = sanitizedBundleIDs(decoded.quietAppBundleIDs)
        return decoded
    }

    private static func sanitizedBundleIDs(_ rawIDs: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            guard seen.insert(lower).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}
