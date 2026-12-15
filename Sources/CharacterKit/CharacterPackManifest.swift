import Foundation
import MacAndChibiCore

/// Serializable metadata describing a CharacterPack loaded from `manifest.json`.
public struct CharacterManifest: Sendable, Codable, Equatable {
    public var id: String
    public var displayName: String
    public var traversalStyle: TraversalStyle
    public var personalityWeights: PersonalityWeights
    public var menuBarIconName: String?

    public init(
        id: String,
        displayName: String,
        traversalStyle: TraversalStyle,
        personalityWeights: PersonalityWeights = PersonalityWeights(),
        menuBarIconName: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.traversalStyle = traversalStyle
        self.personalityWeights = personalityWeights
        self.menuBarIconName = menuBarIconName
    }

    public static func load(from url: URL) throws -> CharacterManifest {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(CharacterManifest.self, from: data)
    }
}

/// Shared resource resolution helpers for CharacterPack bundles and SwiftPM checkouts.
public enum CharacterResourceLocator {
    private static let supportedImageExtensions = ["png"]
    private static let scaleSuffixes = ["", "@3x", "@2x"]

    /// Resolves the root folder for a character (`Resources/Characters/<id>` or bundle `Characters/<id>`).
    public static func resolveCharacterDirectory(
        characterID: String,
        bundle: Bundle = .main,
        fallbackRootURL: URL? = nil,
        sourceFilePath: String = #filePath,
        fileManager: FileManager = .default
    ) -> URL? {
        var candidates: [URL] = []

        if let resourceURL = bundle.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("Characters/\(characterID)", isDirectory: true))
            candidates.append(resourceURL.appendingPathComponent("Resources/Characters/\(characterID)", isDirectory: true))
        }

        let bundleURL = bundle.bundleURL
        candidates.append(bundleURL.appendingPathComponent("Resources/Characters/\(characterID)", isDirectory: true))
        candidates.append(bundleURL.appendingPathComponent("Characters/\(characterID)", isDirectory: true))

        for otherBundle in Bundle.allBundles where otherBundle != bundle {
            if let resourceURL = otherBundle.resourceURL {
                candidates.append(resourceURL.appendingPathComponent("Characters/\(characterID)", isDirectory: true))
                candidates.append(resourceURL.appendingPathComponent("Resources/Characters/\(characterID)", isDirectory: true))
            }
        }

        if let fallbackRootURL {
            candidates.append(fallbackRootURL)
            candidates.append(fallbackRootURL.appendingPathComponent("Resources/Characters/\(characterID)", isDirectory: true))
            candidates.append(fallbackRootURL.appendingPathComponent("Characters/\(characterID)", isDirectory: true))
        }

        let cwdURL = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
        appendAncestorCandidates(startingAt: cwdURL, maxDepth: 6, characterID: characterID, into: &candidates)

        let sourceDirURL = URL(fileURLWithPath: sourceFilePath, isDirectory: false).deletingLastPathComponent()
        appendAncestorCandidates(startingAt: sourceDirURL, maxDepth: 12, characterID: characterID, into: &candidates)

        var seenPaths = Set<String>()
        for candidate in candidates {
            let standardized = candidate.standardizedFileURL
            guard seenPaths.insert(standardized.path).inserted else { continue }
            if isValidCharacterDirectory(standardized, fileManager: fileManager) {
                return standardized
            }
        }

        return nil
    }

    /// Resolves a sprite asset URL inside `<characterDir>/sprites/`, preferring existing files on disk.
    public static func resolveSpriteURL(
        sprite: CharacterSpriteID,
        in characterDirectoryURL: URL?,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let characterDirectoryURL,
              fileManager.fileExists(atPath: characterDirectoryURL.path) else {
            return nil
        }

        let spritesDir = characterDirectoryURL.appendingPathComponent("sprites", isDirectory: true)
        for ext in supportedImageExtensions {
            for suffix in scaleSuffixes {
                let candidate = spritesDir.appendingPathComponent("\(sprite.rawValue)\(suffix).\(ext)", isDirectory: false)
                if fileManager.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }

        return spritesDir.appendingPathComponent("\(sprite.rawValue).png", isDirectory: false)
    }

    /// Resolves a menu bar icon asset URL inside `<characterDir>` or `<characterDir>/sprites/`.
    public static func resolveMenuBarIconURL(
        iconName: String,
        in characterDirectoryURL: URL?,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let characterDirectoryURL,
              fileManager.fileExists(atPath: characterDirectoryURL.path) else {
            return nil
        }

        let spritesDir = characterDirectoryURL.appendingPathComponent("sprites", isDirectory: true)
        let searchDirectories = [characterDirectoryURL, spritesDir]
        var candidateNames = [iconName]
        if iconName != "menubar" {
            candidateNames.append("menubar")
        }

        for directory in searchDirectories {
            for name in candidateNames {
                for ext in supportedImageExtensions {
                    for suffix in scaleSuffixes {
                        let candidate = directory.appendingPathComponent("\(name)\(suffix).\(ext)", isDirectory: false)
                        if fileManager.fileExists(atPath: candidate.path) {
                            return candidate
                        }
                    }
                }
            }
        }

        return characterDirectoryURL.appendingPathComponent("\(iconName).png", isDirectory: false)
    }

    private static func appendAncestorCandidates(
        startingAt startURL: URL,
        maxDepth: Int,
        characterID: String,
        into candidates: inout [URL]
    ) {
        var current = startURL.standardizedFileURL
        for _ in 0...maxDepth {
            candidates.append(current.appendingPathComponent("Resources/Characters/\(characterID)", isDirectory: true))
            candidates.append(current.appendingPathComponent("Characters/\(characterID)", isDirectory: true))
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                break
            }
            current = parent
        }
    }

    private static func isValidCharacterDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let manifestPath = url.appendingPathComponent("manifest.json", isDirectory: false).path
        let bubblesPath = url.appendingPathComponent("bubbles.json", isDirectory: false).path
        return fileManager.fileExists(atPath: manifestPath) || fileManager.fileExists(atPath: bubblesPath)
    }
}
