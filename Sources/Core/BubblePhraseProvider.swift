import Foundation

/// Appearance mode for comic speech bubbles.
public enum BubbleThemeMode: String, CaseIterable, Sendable, Codable, Equatable {
    case auto
    case light
    case dark
}

/// Reaction policy when a camera or microphone becomes active (calls/meetings).
public enum CallQuietBehavior: String, CaseIterable, Sendable, Codable, Equatable {
    case silentCorner
    case stealthHide
}

/// Configuration for optional ambient webhook/socket notifications from local terminals,
/// Git hooks, or background AI agents on a paired LAN machine.
public struct WebhookPreferences: Sendable, Codable, Equatable {
    public var enabled: Bool
    public var port: UInt16
    public var allowLAN: Bool
    public var authToken: String

    private enum CodingKeys: String, CodingKey {
        case enabled
        case port
        case allowLAN
        case authToken
    }

    public init(
        enabled: Bool = false,
        port: UInt16 = 8788,
        allowLAN: Bool = false,
        authToken: String = ""
    ) {
        self.enabled = enabled
        self.port = port
        self.allowLAN = allowLAN
        self.authToken = authToken
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? 8788
        self.allowLAN = try c.decodeIfPresent(Bool.self, forKey: .allowLAN) ?? false
        self.authToken = try c.decodeIfPresent(String.self, forKey: .authToken) ?? ""
    }
}

/// Configuration for optional remote Drop-to-Do processing over local Wi-Fi/LAN.
/// Disabled by default; local Drop-to-Clipboard always works offline with zero latency.
public struct DropToDoPreferences: Sendable, Codable, Equatable {
    public var enabled: Bool
    public var serverURL: String
    public var authToken: String
    public var autoRenamePDF: Bool
    public var processImages: Bool
    public var processAudio: Bool
    public var processURLs: Bool
    public var saveOutputFiles: Bool
    public var enableRemoteServerSensing: Bool
    public var timeoutSeconds: Double

    private enum CodingKeys: String, CodingKey {
        case enabled
        case serverURL
        case authToken
        case autoRenamePDF
        case processImages
        case processAudio
        case processURLs
        case saveOutputFiles
        case enableRemoteServerSensing
        case timeoutSeconds
    }

    public init(
        enabled: Bool = false,
        serverURL: String = "",
        authToken: String = "",
        autoRenamePDF: Bool = true,
        processImages: Bool = true,
        processAudio: Bool = true,
        processURLs: Bool = true,
        saveOutputFiles: Bool = true,
        enableRemoteServerSensing: Bool = true,
        timeoutSeconds: Double = 25.0
    ) {
        self.enabled = enabled
        self.serverURL = serverURL
        self.authToken = authToken
        self.autoRenamePDF = autoRenamePDF
        self.processImages = processImages
        self.processAudio = processAudio
        self.processURLs = processURLs
        self.saveOutputFiles = saveOutputFiles
        self.enableRemoteServerSensing = enableRemoteServerSensing
        self.timeoutSeconds = timeoutSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        self.authToken = try c.decodeIfPresent(String.self, forKey: .authToken) ?? ""
        self.autoRenamePDF = try c.decodeIfPresent(Bool.self, forKey: .autoRenamePDF) ?? true
        self.processImages = try c.decodeIfPresent(Bool.self, forKey: .processImages) ?? true
        self.processAudio = try c.decodeIfPresent(Bool.self, forKey: .processAudio) ?? true
        self.processURLs = try c.decodeIfPresent(Bool.self, forKey: .processURLs) ?? true
        self.saveOutputFiles = try c.decodeIfPresent(Bool.self, forKey: .saveOutputFiles) ?? true
        self.enableRemoteServerSensing = try c.decodeIfPresent(Bool.self, forKey: .enableRemoteServerSensing) ?? true
        self.timeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? 25.0
    }
}

/// User-configurable companion privacy, bubble, Drop-to-Do, webhook, and quiet-behavior preferences.
/// Strictly excludes manual behavior mode toggles.
public struct CompanionPreferences: Sendable, Codable, Equatable {
    public var bubbleThemeMode: BubbleThemeMode
    public var callQuietBehavior: CallQuietBehavior
    public var enableCallQuiet: Bool
    public var enableFocusQuiet: Bool
    public var enableLowPowerChill: Bool
    public var enableLocalAIBubbles: Bool
    public var quietAppBundleIDs: [String]
    public var dropToDo: DropToDoPreferences
    public var webhook: WebhookPreferences

    private enum CodingKeys: String, CodingKey {
        case bubbleThemeMode
        case callQuietBehavior
        case enableCallQuiet
        case enableFocusQuiet
        case enableLowPowerChill
        case enableLocalAIBubbles
        case quietAppBundleIDs
        case dropToDo
        case webhook
    }

    public init(
        bubbleThemeMode: BubbleThemeMode = .auto,
        callQuietBehavior: CallQuietBehavior = .silentCorner,
        enableCallQuiet: Bool = true,
        enableFocusQuiet: Bool = true,
        enableLowPowerChill: Bool = true,
        enableLocalAIBubbles: Bool = false,
        quietAppBundleIDs: [String] = [],
        dropToDo: DropToDoPreferences = DropToDoPreferences(),
        webhook: WebhookPreferences = WebhookPreferences()
    ) {
        self.bubbleThemeMode = bubbleThemeMode
        self.callQuietBehavior = callQuietBehavior
        self.enableCallQuiet = enableCallQuiet
        self.enableFocusQuiet = enableFocusQuiet
        self.enableLowPowerChill = enableLowPowerChill
        self.enableLocalAIBubbles = enableLocalAIBubbles
        self.quietAppBundleIDs = quietAppBundleIDs
        self.dropToDo = dropToDo
        self.webhook = webhook
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bubbleThemeMode = try c.decodeIfPresent(BubbleThemeMode.self, forKey: .bubbleThemeMode) ?? .auto
        self.callQuietBehavior = try c.decodeIfPresent(CallQuietBehavior.self, forKey: .callQuietBehavior) ?? .silentCorner
        self.enableCallQuiet = try c.decodeIfPresent(Bool.self, forKey: .enableCallQuiet) ?? true
        self.enableFocusQuiet = try c.decodeIfPresent(Bool.self, forKey: .enableFocusQuiet) ?? true
        self.enableLowPowerChill = try c.decodeIfPresent(Bool.self, forKey: .enableLowPowerChill) ?? true
        self.enableLocalAIBubbles = try c.decodeIfPresent(Bool.self, forKey: .enableLocalAIBubbles) ?? false
        self.quietAppBundleIDs = try c.decodeIfPresent([String].self, forKey: .quietAppBundleIDs) ?? []
        self.dropToDo = try c.decodeIfPresent(DropToDoPreferences.self, forKey: .dropToDo) ?? DropToDoPreferences()
        self.webhook = try c.decodeIfPresent(WebhookPreferences.self, forKey: .webhook) ?? WebhookPreferences()
    }
}

/// Sanitized non-sensitive context tags passed to an optional `BubblePhraseProvider`.
/// Never includes window titles, filenames, clipboard payloads, or user text.
public struct BubbleContext: Sendable, Equatable {
    public var characterID: String
    public var characterDisplayName: String
    public var bubbleKey: String
    public var appCategory: AppContextCategory
    public var currentHour: Int
    public var isPluggedIn: Bool
    public var batteryPercentage: Int
    public var isLowPowerMode: Bool
    public var cpuUsagePercent: Double
    public var thermal: ThermalLevel
    public var continuousActiveMinutes: Int
    public var remoteGPUUsagePercent: Double
    public var isRemoteGamingMode: Bool
    public var lateNightStreakDays: Int

    public init(
        characterID: String,
        characterDisplayName: String,
        bubbleKey: String,
        appCategory: AppContextCategory = .general,
        currentHour: Int = 14,
        isPluggedIn: Bool = true,
        batteryPercentage: Int = 100,
        isLowPowerMode: Bool = false,
        cpuUsagePercent: Double = 10,
        thermal: ThermalLevel = .nominal,
        continuousActiveMinutes: Int = 0,
        remoteGPUUsagePercent: Double = 0,
        isRemoteGamingMode: Bool = false,
        lateNightStreakDays: Int = 0
    ) {
        self.characterID = characterID
        self.characterDisplayName = characterDisplayName
        self.bubbleKey = bubbleKey
        self.appCategory = appCategory
        self.currentHour = currentHour
        self.isPluggedIn = isPluggedIn
        self.batteryPercentage = batteryPercentage
        self.isLowPowerMode = isLowPowerMode
        self.cpuUsagePercent = cpuUsagePercent
        self.thermal = thermal
        self.continuousActiveMinutes = continuousActiveMinutes
        self.remoteGPUUsagePercent = remoteGPUUsagePercent
        self.isRemoteGamingMode = isRemoteGamingMode
        self.lateNightStreakDays = lateNightStreakDays
    }
}

/// Pluggable phrase provider returning instant non-blocking comic bubble text.
public protocol BubblePhraseProvider: Sendable {
    /// Returns a phrase synchronously in O(1) time, or `nil` to fall back to static JSON.
    func phrase(for context: BubbleContext) -> String?
    /// Hints the provider to asynchronously pre-warm its background cache when hardware budget allows.
    func schedulePrewarmIfEligible(context: BubbleContext)
}
