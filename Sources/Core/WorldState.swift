import Foundation
import CoreGraphics

/// High-level privacy-safe classification of the frontmost app (derived strictly from bundle ID).
public enum AppContextCategory: String, Sendable, Codable, Equatable {
    case coding
    case design
    case communication
    case browser
    case media
    case general
}

/// Content kind inspected on Drop-to-Clipboard / Drop-to-Do without storing any history.
public enum DropContentKind: String, Sendable, Codable, Equatable {
    case image
    case pdf
    case audio
    case url
    case text
    case file
    case generic
}

/// Ephemeral payload captured when the user drags content onto the companion.
/// Never persisted to disk or history — used immediately for local copy or remote Drop-to-Do.
public struct DropPayload: Sendable, Equatable {
    public var kind: DropContentKind
    public var fileURL: URL?
    public var imageData: Data?
    public var urlString: String?
    public var text: String?
    public var filename: String?
    /// True when the user held Option (⌥) during drop to bypass remote Drop-to-Do and force plain copy.
    public var bypassRemoteActions: Bool

    public init(
        kind: DropContentKind,
        fileURL: URL? = nil,
        imageData: Data? = nil,
        urlString: String? = nil,
        text: String? = nil,
        filename: String? = nil,
        bypassRemoteActions: Bool = false
    ) {
        self.kind = kind
        self.fileURL = fileURL
        self.imageData = imageData
        self.urlString = urlString
        self.text = text
        self.filename = filename
        self.bypassRemoteActions = bypassRemoteActions
    }
}

/// Screen and system anchor geometry in AppKit coordinates (bottom-left origin).
public struct ScreenGeometry: Sendable, Equatable {
    public var displayID: UInt32
    public var frame: CGRect
    public var visibleFrame: CGRect
    public var playableFrame: CGRect
    public var notchRect: CGRect?
    public var risingDockFrame: CGRect?
    public var batteryAnchorX: CGFloat
    public var wifiAnchorX: CGFloat
    public var menuBarHeight: CGFloat
    public var dockAutohide: Bool
    public var dockOrientation: String
    public var isMenuBarVisible: Bool

    public init(
        displayID: UInt32 = 0,
        frame: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect = CGRect(x: 0, y: 70, width: 1440, height: 805),
        playableFrame: CGRect? = nil,
        notchRect: CGRect? = nil,
        risingDockFrame: CGRect? = nil,
        batteryAnchorX: CGFloat = 1332,
        wifiAnchorX: CGFloat = 1298,
        menuBarHeight: CGFloat = 25,
        dockAutohide: Bool = false,
        dockOrientation: String = "bottom",
        isMenuBarVisible: Bool = true
    ) {
        self.displayID = displayID
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.playableFrame = playableFrame ?? visibleFrame
        self.notchRect = notchRect
        self.risingDockFrame = risingDockFrame
        self.batteryAnchorX = batteryAnchorX
        self.wifiAnchorX = wifiAnchorX
        self.menuBarHeight = menuBarHeight
        self.dockAutohide = dockAutohide
        self.dockOrientation = dockOrientation
        self.isMenuBarVisible = isMenuBarVisible
    }
}

/// On-screen application window metadata in AppKit coordinates (bottom-left origin).
public struct WindowInfo: Sendable, Equatable {
    public var windowID: UInt32
    public var ownerName: String
    public var bundleID: String?
    public var appKitFrame: CGRect
    public var isFrontmost: Bool
    public var isTopEdgeVisible: Bool
    public var visibleTopSpanMinX: CGFloat?
    public var visibleTopSpanMaxX: CGFloat?
    public var isLeftEdgeVisible: Bool
    public var isRightEdgeVisible: Bool

    public init(
        windowID: UInt32,
        ownerName: String,
        bundleID: String? = nil,
        appKitFrame: CGRect,
        isFrontmost: Bool = false,
        isTopEdgeVisible: Bool? = nil,
        visibleTopSpanMinX: CGFloat? = nil,
        visibleTopSpanMaxX: CGFloat? = nil,
        isLeftEdgeVisible: Bool? = nil,
        isRightEdgeVisible: Bool? = nil
    ) {
        self.windowID = windowID
        self.ownerName = ownerName
        self.bundleID = bundleID
        self.appKitFrame = appKitFrame
        self.isFrontmost = isFrontmost
        let resolvedTopVisible = isTopEdgeVisible ?? isFrontmost
        self.isTopEdgeVisible = resolvedTopVisible
        self.visibleTopSpanMinX = visibleTopSpanMinX
        self.visibleTopSpanMaxX = visibleTopSpanMaxX
        self.isLeftEdgeVisible = isLeftEdgeVisible ?? resolvedTopVisible
        self.isRightEdgeVisible = isRightEdgeVisible ?? resolvedTopVisible
    }
}

/// Thermal state normalized from ProcessInfo.ThermalState.
public enum ThermalLevel: String, Sendable, Codable, Equatable {
    case nominal
    case fair
    case serious
    case critical
}

/// Battery and AC power source state.
public struct PowerState: Sendable, Equatable {
    public var percentage: Int
    public var isPluggedIn: Bool
    public var isCharging: Bool
    public var hasBattery: Bool

    public init(
        percentage: Int = 100,
        isPluggedIn: Bool = true,
        isCharging: Bool = false,
        hasBattery: Bool = true
    ) {
        self.percentage = percentage
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.hasBattery = hasBattery
    }
}

/// High-level semantic category of an ambient webhook notification (builds, scripts, agents).
public enum WebhookNotificationKind: String, Sendable, Codable, Equatable {
    case buildSuccess
    case buildFailed
    case agentDone
    case agentWaiting
}

/// Live health & load telemetry polled from an optional paired remote worker machine.
public struct RemoteServerState: Sendable, Equatable {
    public var isReachable: Bool
    public var gpuUtilizationPercent: Double
    public var sustainedHighGPUSeconds: TimeInterval
    public var isGamingMode: Bool
    public var activeJobName: String?

    public init(
        isReachable: Bool = false,
        gpuUtilizationPercent: Double = 0,
        sustainedHighGPUSeconds: TimeInterval = 0,
        isGamingMode: Bool = false,
        activeJobName: String? = nil
    ) {
        self.isReachable = isReachable
        self.gpuUtilizationPercent = gpuUtilizationPercent
        self.sustainedHighGPUSeconds = sustainedHighGPUSeconds
        self.isGamingMode = isGamingMode
        self.activeJobName = activeJobName
    }
}

/// Discrete macOS or user events observed between brain ticks.
public enum MacEvent: Sendable, Equatable {
    case chargerConnected
    case batteryReachedFull
    case heavyTaskFinished(durationSeconds: TimeInterval)
    case devBuildFinished(toolName: String, durationSeconds: TimeInterval)
    case bluetoothAudioConnected(name: String)
    case externalVolumeMounted(name: String)
    case newDownloadArrived(filename: String)
    case trashEmptied
    case remoteClipboardSynced
    case themeChanged(isLight: Bool)
    case appCrashed(appName: String)
    case systemWokeUp(hour: Int)
    case screenshotTaken
    case spaceChanged
    case userReturnedFromAFK
    case dropProcessingStarted(kind: DropContentKind)
    case contentDroppedToClipboard(kind: DropContentKind)
    case webhookEvent(kind: WebhookNotificationKind, title: String?, message: String?)
    case remoteServerGamingModeChanged(isGaming: Bool)
    case remoteServerJobFinished(jobName: String?, durationSeconds: TimeInterval)
    case userDoubleClicked
    case userHoverLingered
    case userCursorApproachedFast
    case userDragStarted
    case userDragEnded(position: CGPoint)
    case throwSettled(position: CGPoint)
}

/// Immutable snapshot of the Mac environment at a single point in time.
public struct WorldState: Sendable, Equatable {
    public var timestamp: Date
    public var screen: ScreenGeometry
    public var allScreens: [ScreenGeometry]
    public var power: PowerState
    public var cpuUsagePercent: Double
    public var sustainedHighCPUSeconds: TimeInterval
    public var thermal: ThermalLevel
    public var isFullScreenActive: Bool
    public var isScreenSharingActive: Bool
    public var isCameraOrMicActive: Bool
    public var isLowPowerModeEnabled: Bool
    public var isFocusModeActive: Bool
    public var isDeepWorkTyping: Bool
    public var isWiFiConnected: Bool
    public var isMusicPlaying: Bool
    public var isUniversalMediaPlaying: Bool
    public var frontmostAppCategory: AppContextCategory
    public var frontmostBundleID: String?
    public var idleSeconds: TimeInterval
    public var continuousActiveSeconds: TimeInterval
    public var currentHour: Int
    public var isDarkMode: Bool
    public var outputVolume: Float
    public var isMuted: Bool
    public var isCapsLockOn: Bool
    public var capsLockTypingSeconds: TimeInterval
    public var windows: [WindowInfo]
    public var searchBarFrame: CGRect?
    public var mouseLocation: CGPoint
    public var recentEvents: [MacEvent]
    public var remoteServer: RemoteServerState

    public var frontmostWindow: WindowInfo? {
        windows.first(where: { $0.isFrontmost })
    }

    public init(
        timestamp: Date = Date(),
        screen: ScreenGeometry = ScreenGeometry(),
        allScreens: [ScreenGeometry]? = nil,
        power: PowerState = PowerState(),
        cpuUsagePercent: Double = 10,
        sustainedHighCPUSeconds: TimeInterval = 0,
        thermal: ThermalLevel = .nominal,
        isFullScreenActive: Bool = false,
        isScreenSharingActive: Bool = false,
        isCameraOrMicActive: Bool = false,
        isLowPowerModeEnabled: Bool = false,
        isFocusModeActive: Bool = false,
        isDeepWorkTyping: Bool = false,
        isWiFiConnected: Bool = true,
        isMusicPlaying: Bool = false,
        isUniversalMediaPlaying: Bool = false,
        frontmostAppCategory: AppContextCategory = .general,
        frontmostBundleID: String? = nil,
        idleSeconds: TimeInterval = 0,
        continuousActiveSeconds: TimeInterval = 0,
        currentHour: Int = 14,
        isDarkMode: Bool = true,
        outputVolume: Float = 0.5,
        isMuted: Bool = false,
        isCapsLockOn: Bool = false,
        capsLockTypingSeconds: TimeInterval = 0,
        windows: [WindowInfo] = [],
        searchBarFrame: CGRect? = nil,
        mouseLocation: CGPoint = .zero,
        recentEvents: [MacEvent] = [],
        remoteServer: RemoteServerState = RemoteServerState()
    ) {
        self.timestamp = timestamp
        self.screen = screen
        self.allScreens = (allScreens?.isEmpty == false) ? allScreens! : [screen]
        self.power = power
        self.cpuUsagePercent = cpuUsagePercent
        self.sustainedHighCPUSeconds = sustainedHighCPUSeconds
        self.thermal = thermal
        self.isFullScreenActive = isFullScreenActive
        self.isScreenSharingActive = isScreenSharingActive
        self.isCameraOrMicActive = isCameraOrMicActive
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.isFocusModeActive = isFocusModeActive
        self.isDeepWorkTyping = isDeepWorkTyping
        self.isWiFiConnected = isWiFiConnected
        self.isMusicPlaying = isMusicPlaying
        self.isUniversalMediaPlaying = isUniversalMediaPlaying
        self.frontmostAppCategory = frontmostAppCategory
        self.frontmostBundleID = frontmostBundleID
        self.idleSeconds = idleSeconds
        self.continuousActiveSeconds = continuousActiveSeconds
        self.currentHour = currentHour
        self.isDarkMode = isDarkMode
        self.outputVolume = outputVolume
        self.isMuted = isMuted
        self.isCapsLockOn = isCapsLockOn
        self.capsLockTypingSeconds = capsLockTypingSeconds
        self.windows = windows
        self.searchBarFrame = searchBarFrame
        self.mouseLocation = mouseLocation
        self.recentEvents = recentEvents
        self.remoteServer = remoteServer
    }
}
