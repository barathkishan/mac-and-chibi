import Foundation
import MacAndChibiCore

/// Serializable metadata describing a CharacterPack loaded from `manifest.json` (v2 schema, backward-compatible with v1).
public struct CharacterManifest: Sendable, Codable, Equatable {
    public static let currentFormatVersion = 2

    public var formatVersion: Int
    public var id: String
    public var displayName: String
    public var author: String?
    public var tagline: String?
    public var motionProfile: MotionProfile?
    public var abilityProfile: AbilityProfile?
    public var traversalStyle: TraversalStyle?
    public var personalityWeights: PersonalityWeights
    public var menuBarIconName: String?
    public var spriteFileOverrides: [String: String]?
    public var spriteMetrics: [String: SpriteMetrics]?

    private enum CodingKeys: String, CodingKey {
        case formatVersion
        case id
        case displayName
        case author
        case tagline
        case motionProfile
        case abilityProfile
        case traversalStyle
        case personalityWeights
        case menuBarIconName
        case spriteFileOverrides
        case spriteMetrics
    }

    public init(
        formatVersion: Int = CharacterManifest.currentFormatVersion,
        id: String,
        displayName: String,
        author: String? = nil,
        tagline: String? = nil,
        motionProfile: MotionProfile? = nil,
        abilityProfile: AbilityProfile? = nil,
        traversalStyle: TraversalStyle? = nil,
        personalityWeights: PersonalityWeights = PersonalityWeights(),
        menuBarIconName: String? = nil,
        spriteFileOverrides: [String: String]? = nil,
        spriteMetrics: [String: SpriteMetrics]? = nil
    ) {
        self.formatVersion = formatVersion
        self.id = id
        self.displayName = displayName
        self.author = author
        self.tagline = tagline
        self.motionProfile = motionProfile
        let resolvedAbility = abilityProfile ?? traversalStyle.map(Self.defaultAbilityProfile(for:))
        self.abilityProfile = resolvedAbility
        self.traversalStyle = traversalStyle ?? resolvedAbility?.traversalStyle
        self.personalityWeights = personalityWeights
        self.menuBarIconName = menuBarIconName
        self.spriteFileOverrides = spriteFileOverrides
        self.spriteMetrics = spriteMetrics
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? Self.currentFormatVersion
        self.id = try container.decode(String.self, forKey: .id)
        self.displayName = try container.decode(String.self, forKey: .displayName)
        self.author = try container.decodeIfPresent(String.self, forKey: .author)
        self.tagline = try container.decodeIfPresent(String.self, forKey: .tagline)
        self.motionProfile = try container.decodeIfPresent(MotionProfile.self, forKey: .motionProfile)

        let decodedAbility = try container.decodeIfPresent(AbilityProfile.self, forKey: .abilityProfile)
        let decodedTraversal: TraversalStyle?
        if let direct = try? container.decodeIfPresent(TraversalStyle.self, forKey: .traversalStyle) {
            decodedTraversal = direct
        } else if let raw = try container.decodeIfPresent(String.self, forKey: .traversalStyle) {
            decodedTraversal = Self.parseLegacyTraversalStyle(raw)
        } else {
            decodedTraversal = nil
        }

        let resolvedAbility = decodedAbility ?? decodedTraversal.map(Self.defaultAbilityProfile(for:))
        self.abilityProfile = resolvedAbility
        self.traversalStyle = decodedTraversal ?? resolvedAbility?.traversalStyle
        self.personalityWeights = try container.decodeIfPresent(PersonalityWeights.self, forKey: .personalityWeights) ?? PersonalityWeights()
        self.menuBarIconName = try container.decodeIfPresent(String.self, forKey: .menuBarIconName)
        self.spriteFileOverrides = try container.decodeIfPresent([String: String].self, forKey: .spriteFileOverrides)
        self.spriteMetrics = try container.decodeIfPresent([String: SpriteMetrics].self, forKey: .spriteMetrics)
    }

    /// Resolved physical motion parameters, defaulting to standard balanced values when omitted.
    public var resolvedMotionProfile: MotionProfile {
        motionProfile ?? MotionProfile()
    }

    /// Resolved ability profile, built from `traversalStyle` if `abilityProfile` was omitted.
    public var resolvedAbilityProfile: AbilityProfile {
        if let abilityProfile {
            return abilityProfile
        }
        if let traversalStyle {
            return Self.defaultAbilityProfile(for: traversalStyle)
        }
        return AbilityProfile()
    }

    /// Effective high-level traversal style.
    public var resolvedTraversalStyle: TraversalStyle {
        resolvedAbilityProfile.traversalStyle
    }

    /// Builds a coherent default `AbilityProfile` when a v1 or minimal manifest specifies only `traversalStyle`.
    public static func defaultAbilityProfile(for style: TraversalStyle) -> AbilityProfile {
        switch style {
        case .elasticTether:
            return AbilityProfile(
                traversalStyle: .elasticTether,
                cursorTeaseStyle: .tetherBoop,
                flourishStyle: .tetherStretch,
                cleanupBurstStyle: .tetherStrike,
                maxTetherReach: 220,
                usesTetherForHighAnchors: true
            )
        case .dashJump:
            return AbilityProfile(
                traversalStyle: .dashJump,
                cursorTeaseStyle: .quickStepPose,
                flourishStyle: .martialForm,
                cleanupBurstStyle: .sparkleWave,
                maxTetherReach: 0,
                usesTetherForHighAnchors: false
            )
        case .floatGlide:
            return AbilityProfile(
                traversalStyle: .floatGlide,
                cursorTeaseStyle: .playfulWave,
                flourishStyle: .cheerSpin,
                cleanupBurstStyle: .sparkleWave,
                maxTetherReach: 0,
                usesTetherForHighAnchors: false
            )
        }
    }

    /// Normalized default metrics for a universal `PoseID` when a manifest omits explicit `spriteMetrics`.
    public static func defaultMetrics(for pose: PoseID) -> SpriteMetrics {
        switch pose {
        case .idle_sit, .full_energy, .high_load, .jump_crouch, .recover_breath:
            return SpriteMetrics(leftInset: 0.22, rightInset: 0.22, topInset: 0.31, bottomInset: 0.0, isTopAnchored: false, visualTopRatio: 0.69, visualBottomRatio: 0.0)
        case .perch_sit, .catch_happy, .drop_ready:
            return SpriteMetrics(leftInset: 0.20, rightInset: 0.20, topInset: 0.22, bottomInset: 0.0, isTopAnchored: false, visualTopRatio: 0.78, visualBottomRatio: 0.0)
        case .nap, .peek_anchor:
            return SpriteMetrics(leftInset: 0.18, rightInset: 0.18, topInset: 0.41, bottomInset: 0.0, isTopAnchored: false, visualTopRatio: 0.59, visualBottomRatio: 0.0)
        case .wall_cling, .search_hang_0, .search_hang_1:
            return SpriteMetrics(leftInset: 0.26, rightInset: 0.26, topInset: 0.11, bottomInset: 0.11, isTopAnchored: false, visualTopRatio: 0.89, visualBottomRatio: 0.11)
        case .wall_climb_0, .wall_climb_1, .climb_reach_left, .climb_pull_left, .climb_reach_right, .climb_pull_right, .wall_slide_down:
            return SpriteMetrics(leftInset: 0.25, rightInset: 0.25, topInset: 0.09, bottomInset: 0.09, isTopAnchored: false, visualTopRatio: 0.90, visualBottomRatio: 0.08)
        case .drag_dangle, .jump_up, .wall_bonk, .phone_leap_catch, .wall_ledge_vault, .somersault_joy:
            return SpriteMetrics(leftInset: 0.22, rightInset: 0.22, topInset: 0.11, bottomInset: 0.10, isTopAnchored: false, visualTopRatio: 0.89, visualBottomRatio: 0.10)
        case .ability_flourish, .ability_strike:
            return SpriteMetrics(leftInset: 0.16, rightInset: 0.16, topInset: 0.08, bottomInset: 0.0, isTopAnchored: false, visualTopRatio: 0.92, visualBottomRatio: 0.0)
        case .fall_straight:
            return SpriteMetrics(leftInset: 0.22, rightInset: 0.22, topInset: 0.07, bottomInset: 0.07, isTopAnchored: false, visualTopRatio: 0.93, visualBottomRatio: 0.07)
        case .air_tumble:
            return SpriteMetrics(leftInset: 0.22, rightInset: 0.22, topInset: 0.21, bottomInset: 0.21, isTopAnchored: false, visualTopRatio: 0.79, visualBottomRatio: 0.21)
        case .hang_tired, .hang_play_0, .hang_play_1:
            return SpriteMetrics(leftInset: 0.23, rightInset: 0.23, topInset: 0.0, bottomInset: 0.12, isTopAnchored: true, visualTopRatio: 1.0, visualBottomRatio: 0.11)
        case .notch_peek_0, .notch_peek_1, .notch_peek_2, .notch_peek_3:
            return SpriteMetrics(leftInset: 0.24, rightInset: 0.24, topInset: 0.0, bottomInset: 0.50, isTopAnchored: true, visualTopRatio: 1.0, visualBottomRatio: 0.50)
        case .notch_invert_0, .notch_invert_1, .notch_invert_2, .notch_invert_3:
            return SpriteMetrics(leftInset: 0.24, rightInset: 0.24, topInset: 0.0, bottomInset: 0.14, isTopAnchored: true, visualTopRatio: 1.0, visualBottomRatio: 0.14)
        default:
            return SpriteMetrics()
        }
    }

    public static func load(from url: URL) throws -> CharacterManifest {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(CharacterManifest.self, from: data)
    }

    private static func parseLegacyTraversalStyle(_ rawValue: String) -> TraversalStyle {
        if let direct = TraversalStyle(rawValue: rawValue) {
            return direct
        }
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.contains("slingshot") || normalized.contains("tether") || normalized.contains("elastic") {
            return .elasticTether
        }
        if normalized.contains("float") || normalized.contains("glide") {
            return .floatGlide
        }
        return .dashJump
    }
}

/// Shared resource resolution helpers for CharacterPack bundles, external folders, and SwiftPM checkouts.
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

    /// Resolves an existing sprite asset URL inside `<characterDir>/sprites/` for a universal `PoseID`.
    /// Checks `filenameOverride` first when supplied, then falls back to `pose.rawValue`, trying `""`, `@3x`, and `@2x` suffixes.
    /// Returns `nil` if no matching PNG exists on disk.
    public static func resolveSpriteURL(
        pose: PoseID,
        filenameOverride: String? = nil,
        in characterDirectoryURL: URL?,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let characterDirectoryURL,
              fileManager.fileExists(atPath: characterDirectoryURL.path) else {
            return nil
        }

        let spritesDir = characterDirectoryURL.appendingPathComponent("sprites", isDirectory: true)
        var candidateBaseNames: [String] = []
        if let overrideName = sanitizeBaseFilename(filenameOverride) {
            candidateBaseNames.append(overrideName)
        }
        if !candidateBaseNames.contains(pose.rawValue) {
            candidateBaseNames.append(pose.rawValue)
        }

        for baseName in candidateBaseNames {
            for ext in supportedImageExtensions {
                for suffix in scaleSuffixes {
                    let candidate = spritesDir.appendingPathComponent("\(baseName)\(suffix).\(ext)", isDirectory: false)
                    if fileManager.fileExists(atPath: candidate.path) {
                        return candidate
                    }
                }
            }
        }

        return nil
    }

    /// Resolves an existing menu bar icon asset URL inside `<characterDir>` or `<characterDir>/sprites/`.
    /// Returns `nil` if no matching icon file exists on disk.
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
        var candidateNames: [String] = []
        if let cleanIcon = sanitizeBaseFilename(iconName) {
            candidateNames.append(cleanIcon)
        }
        if !candidateNames.contains("menubar") {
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

        return nil
    }

    /// Returns `true` if `url` is a directory containing `manifest.json` or `bubbles.json`.
    public static func isValidCharacterDirectory(_ url: URL, fileManager: FileManager = .default) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let manifestPath = url.appendingPathComponent("manifest.json", isDirectory: false).path
        let bubblesPath = url.appendingPathComponent("bubbles.json", isDirectory: false).path
        return fileManager.fileExists(atPath: manifestPath) || fileManager.fileExists(atPath: bubblesPath)
    }

    private static func sanitizeBaseFilename(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("..") else {
            return nil
        }
        if trimmed.lowercased().hasSuffix(".png") {
            trimmed = String(trimmed.dropLast(4))
        }
        return trimmed.isEmpty ? nil : trimmed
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
}
