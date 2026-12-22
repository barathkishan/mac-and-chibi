import AppKit
import Combine
import Foundation
import SwiftUI
import MacAndChibiCore

/// Lightweight descriptor representing a selectable CharacterPack in Settings.
public struct CharacterSettingsOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let author: String
    public let tagline: String
    public let traversalLabel: String
    public let iconURL: URL?

    public init(
        id: String,
        displayName: String,
        author: String = "Community",
        tagline: String = "Autonomous Desktop Companion",
        traversalLabel: String = "Dash & Jump",
        iconURL: URL? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.author = author
        self.tagline = tagline
        self.traversalLabel = traversalLabel
        self.iconURL = iconURL
    }

    public static func traversalLabel(for style: TraversalStyle) -> String {
        switch style {
        case .elasticTether:
            return "Elastic Tether"
        case .dashJump:
            return "Dash & Jump"
        case .floatGlide:
            return "Float & Glide"
        }
    }
}

/// Callbacks and state providers injected into the native Settings window.
public struct SettingsDependencies {
    public let preferencesStore: PreferencesStore
    public let currentSize: () -> CGFloat
    public let onSizeChanged: (CGFloat) -> Void
    public let characters: () -> [CharacterSettingsOption]
    public let activeCharacterID: () -> String
    public let onCharacterSelected: (String) -> Void
    public let onOpenCharacterPacksFolder: () -> Void
    public let isLaunchAtLoginEnabled: () -> Bool
    public let onSetLaunchAtLogin: (Bool) -> Void
    public let loadBubbles: () -> [String: [String]]
    public let onSaveBubbles: ([String: [String]]) -> Void
    public let onResetBubbles: () -> [String: [String]]
    public let onOpenRawBubblesJSON: () -> Void
    public let onPreviewBubble: (String) -> Void
    public let aiStatusText: () -> String
    public let isAccessibilityTrusted: () -> Bool
    public let onRequestAccessibility: () -> Void
    public let onTestDropServer: (@Sendable (DropToDoPreferences) async -> (reachable: Bool, message: String))?

    public init(
        preferencesStore: PreferencesStore,
        currentSize: @escaping () -> CGFloat,
        onSizeChanged: @escaping (CGFloat) -> Void,
        characters: @escaping () -> [CharacterSettingsOption],
        activeCharacterID: @escaping () -> String,
        onCharacterSelected: @escaping (String) -> Void,
        onOpenCharacterPacksFolder: @escaping () -> Void,
        isLaunchAtLoginEnabled: @escaping () -> Bool,
        onSetLaunchAtLogin: @escaping (Bool) -> Void,
        loadBubbles: @escaping () -> [String: [String]],
        onSaveBubbles: @escaping ([String: [String]]) -> Void,
        onResetBubbles: @escaping () -> [String: [String]],
        onOpenRawBubblesJSON: @escaping () -> Void,
        onPreviewBubble: @escaping (String) -> Void,
        aiStatusText: @escaping () -> String,
        isAccessibilityTrusted: @escaping () -> Bool,
        onRequestAccessibility: @escaping () -> Void,
        onTestDropServer: (@Sendable (DropToDoPreferences) async -> (reachable: Bool, message: String))? = nil
    ) {
        self.preferencesStore = preferencesStore
        self.currentSize = currentSize
        self.onSizeChanged = onSizeChanged
        self.characters = characters
        self.activeCharacterID = activeCharacterID
        self.onCharacterSelected = onCharacterSelected
        self.onOpenCharacterPacksFolder = onOpenCharacterPacksFolder
        self.isLaunchAtLoginEnabled = isLaunchAtLoginEnabled
        self.onSetLaunchAtLogin = onSetLaunchAtLogin
        self.loadBubbles = loadBubbles
        self.onSaveBubbles = onSaveBubbles
        self.onResetBubbles = onResetBubbles
        self.onOpenRawBubblesJSON = onOpenRawBubblesJSON
        self.onPreviewBubble = onPreviewBubble
        self.aiStatusText = aiStatusText
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.onRequestAccessibility = onRequestAccessibility
        self.onTestDropServer = onTestDropServer
    }
}

/// Top-level native preference tabs displayed in the Settings toolbar.
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case companion
    case bubbles
    case dropToDo
    case quietPrivacy

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .companion:
            return "Companion"
        case .bubbles:
            return "Bubbles"
        case .dropToDo:
            return "Drop-to-Do"
        case .quietPrivacy:
            return "Quiet & Privacy"
        }
    }

    public var symbolName: String {
        switch self {
        case .companion:
            return "sparkles"
        case .bubbles:
            return "text.bubble"
        case .dropToDo:
            return "bolt.horizontal.circle"
        case .quietPrivacy:
            return "hand.raised"
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("MacAndChibi.settings.\(rawValue)")
    }

    static func from(toolbarIdentifier: NSToolbarItem.Identifier) -> SettingsTab? {
        allCases.first { $0.toolbarIdentifier == toolbarIdentifier }
    }
}

/// Ephemeral session view model allocated only while the Settings window is open
/// and deallocated immediately on window close (0 MB idle).
@MainActor
final class SettingsSessionState: ObservableObject {
    static let minCompanionSize: CGFloat = 48
    static let maxCompanionSize: CGFloat = 128

    @Published var selectedTab: SettingsTab
    @Published var currentSize: CGFloat
    @Published var characters: [CharacterSettingsOption]
    @Published var activeCharacterID: String
    @Published var isLaunchAtLoginEnabled: Bool
    @Published var aiStatusText: String
    @Published var isAccessibilityTrusted: Bool
    @Published var bubblesReloadToken: UUID = UUID()
    @Published var runningAppsRefreshToken: UUID = UUID()

    private let dependencies: SettingsDependencies
    private var iconCache: [String: (url: URL, image: NSImage)] = [:]

    init(dependencies: SettingsDependencies, initialTab: SettingsTab = .companion) {
        self.dependencies = dependencies
        self.selectedTab = initialTab
        self.currentSize = Self.clampSize(dependencies.currentSize())
        self.characters = dependencies.characters()
        self.activeCharacterID = dependencies.activeCharacterID()
        self.isLaunchAtLoginEnabled = dependencies.isLaunchAtLoginEnabled()
        self.aiStatusText = dependencies.aiStatusText()
        self.isAccessibilityTrusted = dependencies.isAccessibilityTrusted()
    }

    func refresh() {
        let latestSize = Self.clampSize(dependencies.currentSize())
        if currentSize != latestSize {
            currentSize = latestSize
        }

        let latestCharacters = dependencies.characters()
        if characters != latestCharacters {
            characters = latestCharacters
        }

        let latestActiveID = dependencies.activeCharacterID()
        let characterChanged = (activeCharacterID != latestActiveID)
        if characterChanged {
            activeCharacterID = latestActiveID
        }

        let latestLaunch = dependencies.isLaunchAtLoginEnabled()
        if isLaunchAtLoginEnabled != latestLaunch {
            isLaunchAtLoginEnabled = latestLaunch
        }

        let latestAIStatus = dependencies.aiStatusText()
        if aiStatusText != latestAIStatus {
            aiStatusText = latestAIStatus
        }

        let latestAX = dependencies.isAccessibilityTrusted()
        if isAccessibilityTrusted != latestAX {
            isAccessibilityTrusted = latestAX
        }

        if characterChanged {
            bubblesReloadToken = UUID()
        }
        runningAppsRefreshToken = UUID()
    }

    func updateSize(_ newSize: CGFloat) {
        let clamped = Self.clampSize(round(newSize))
        guard clamped != currentSize else { return }
        currentSize = clamped
        dependencies.onSizeChanged(clamped)
    }

    func selectCharacter(_ id: String) {
        guard id != activeCharacterID else { return }
        activeCharacterID = id
        dependencies.onCharacterSelected(id)
        characters = dependencies.characters()
        activeCharacterID = dependencies.activeCharacterID()
        aiStatusText = dependencies.aiStatusText()
        bubblesReloadToken = UUID()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        dependencies.onSetLaunchAtLogin(enabled)
        isLaunchAtLoginEnabled = dependencies.isLaunchAtLoginEnabled()
    }

    func refreshAIStatus() {
        aiStatusText = dependencies.aiStatusText()
    }

    func testDropServer(preferences: DropToDoPreferences) async -> (reachable: Bool, message: String) {
        if let tester = dependencies.onTestDropServer {
            return await tester(preferences)
        }
        return (false, "Drop-to-Do tester unavailable")
    }

    func iconImage(for option: CharacterSettingsOption) -> NSImage? {
        guard let url = option.iconURL else { return nil }
        if let cached = iconCache[option.id], cached.url == url {
            return cached.image
        }
        guard let loaded = NSImage(contentsOf: url) else { return nil }
        iconCache[option.id] = (url: url, image: loaded)
        return loaded
    }

    static func clampSize(_ size: CGFloat) -> CGFloat {
        min(max(size, minCompanionSize), maxCompanionSize)
    }

    static func formattedSizeReadout(for size: CGFloat) -> String {
        let rounded = Int(round(size))
        let tier: String
        if rounded <= 74 {
            tier = "Small"
        } else if rounded <= 104 {
            tier = "Medium"
        } else {
            tier = "Large"
        }
        return "\(tier) • \(rounded)pt"
    }
}

/// Root SwiftUI container switching between the 3 native Settings tabs.
struct SettingsRootView: View {
    let dependencies: SettingsDependencies
    @ObservedObject var preferencesStore: PreferencesStore
    @ObservedObject var sessionState: SettingsSessionState

    init(dependencies: SettingsDependencies, sessionState: SettingsSessionState) {
        self.dependencies = dependencies
        self.preferencesStore = dependencies.preferencesStore
        self.sessionState = sessionState
    }

    var body: some View {
        Group {
            switch sessionState.selectedTab {
            case .companion:
                CompanionSettingsView(
                    dependencies: dependencies,
                    sessionState: sessionState
                )
            case .bubbles:
                BubblesSettingsView(
                    dependencies: dependencies,
                    preferencesStore: preferencesStore,
                    sessionState: sessionState
                )
            case .dropToDo:
                DropToDoSettingsView(
                    preferencesStore: preferencesStore,
                    session: sessionState
                )
            case .quietPrivacy:
                QuietPrivacySettingsView(
                    dependencies: dependencies,
                    preferencesStore: preferencesStore,
                    sessionState: sessionState
                )
            }
        }
        .frame(width: 560, height: 450)
    }
}

/// Manages a minimal native macOS Settings window allocated lazily on `showWindow()`
/// and completely deallocated in `windowWillClose(_:)` so idle overhead stays at 0 MB.
@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static let contentSize = NSSize(width: 560, height: 450)
    private static let toolbarIdentifier = NSToolbar.Identifier("MacAndChibi.SettingsToolbar")

    private let dependencies: SettingsDependencies
    private var window: NSWindow?
    private var sessionState: SettingsSessionState?

    public var isWindowOpen: Bool {
        window != nil
    }

    public init(dependencies: SettingsDependencies) {
        self.dependencies = dependencies
        super.init()
    }

    /// Allocates and presents the Settings window, or brings the existing window forward.
    public func showWindow() {
        showWindow(selecting: .companion)
    }

    /// Allocates and presents the Settings window on a specific tab, or brings it forward.
    public func showWindow(selecting tab: SettingsTab) {
        if let existingWindow = window, let state = sessionState {
            state.selectedTab = tab
            state.refresh()
            existingWindow.title = tab.title
            existingWindow.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier
            existingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let state = SettingsSessionState(dependencies: dependencies, initialTab: tab)
        let rootView = SettingsRootView(dependencies: dependencies, sessionState: state)
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = []

        let newWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        newWindow.isReleasedWhenClosed = false
        newWindow.title = tab.title
        newWindow.tabbingMode = .disallowed
        newWindow.toolbarStyle = .preference
        newWindow.collectionBehavior = [.moveToActiveSpace]

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.selectedItemIdentifier = tab.toolbarIdentifier
        newWindow.toolbar = toolbar

        newWindow.contentViewController = hostingController
        newWindow.setContentSize(Self.contentSize)
        newWindow.delegate = self
        newWindow.center()

        self.sessionState = state
        self.window = newWindow

        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Closes the Settings window if currently open, triggering full deallocation.
    public func closeWindow() {
        window?.close()
    }

    /// Synchronizes live state into the Settings window if it is currently open.
    public func refreshIfOpen() {
        sessionState?.refresh()
    }

    // MARK: - NSWindowDelegate

    public func windowDidBecomeKey(_ notification: Notification) {
        sessionState?.refresh()
    }

    public func windowWillClose(_ notification: Notification) {
        if let closingWindow = notification.object as? NSWindow,
           let currentWindow = window,
           closingWindow !== currentWindow {
            return
        }

        if let activeWindow = window {
            activeWindow.delegate = nil
            activeWindow.toolbar?.delegate = nil
            activeWindow.toolbar = nil
            activeWindow.contentViewController = nil
            activeWindow.contentView = nil
        }

        sessionState = nil
        window = nil
    }

    // MARK: - NSToolbarDelegate

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab.from(toolbarIdentifier: itemIdentifier) else {
            return nil
        }

        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.toolTip = tab.title
        item.image = NSImage(
            systemSymbolName: tab.symbolName,
            accessibilityDescription: tab.title
        )
        item.target = self
        item.action = #selector(handleToolbarTabSelected(_:))
        return item
    }

    @objc private func handleToolbarTabSelected(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab.from(toolbarIdentifier: sender.itemIdentifier) else {
            return
        }
        sessionState?.selectedTab = tab
        sessionState?.refresh()
        window?.title = tab.title
        window?.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier
    }
}
