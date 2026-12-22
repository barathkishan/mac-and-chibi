import AppKit
import ApplicationServices
import ServiceManagement
import MacAndChibiCore

/// Lightweight character descriptor displayed in the Menu Bar Character submenu.
public struct CharacterSummary: Sendable, Equatable {
    public let id: String
    public let displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

/// Minimal Menu Bar control center exposing only:
/// Size slider (48pt–128pt), Character submenu, Settings..., Edit Bubble Wordings...,
/// Reset Bubble Wordings, Hide/Show Companion, Launch at Login, optional Accessibility, and Quit.
@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate {
    // MARK: - Public Callbacks

    public var onSizeChanged: ((CGFloat) -> Void)?
    public var onCharacterSelected: ((String) -> Void)?
    public var onOpenSettingsRequested: (() -> Void)?
    public var onEditBubblesRequested: (() -> Void)?
    public var onResetBubblesRequested: (() -> Void)?
    public var onToggleHidden: ((Bool) -> Void)?
    public var onLaunchAtLoginChanged: ((Bool) -> Void)?
    public var onQuitRequested: (() -> Void)?

    // MARK: - State

    public private(set) var currentSize: CGFloat
    public private(set) var characters: [CharacterSummary]
    public private(set) var activeCharacterID: String
    public private(set) var isHidden: Bool

    public var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    // MARK: - AppKit Menu Items

    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private let sizeSlider: NSSlider
    private let sizeValueLabel: NSTextField
    private let characterSubmenu: NSMenu
    private let toggleHideItem: NSMenuItem
    private let launchAtLoginItem: NSMenuItem
    private let accessibilitySeparator: NSMenuItem
    private let accessibilityItem: NSMenuItem

    private static let minSize: CGFloat = 48
    private static let maxSize: CGFloat = 128

    // MARK: - Init

    public init(
        initialSize: CGFloat = 68,
        characters: [CharacterSummary] = [],
        activeCharacterID: String = "",
        iconURL: URL? = nil,
        isHidden: Bool = false
    ) {
        let clampedSize = min(max(initialSize, Self.minSize), Self.maxSize)
        self.currentSize = clampedSize
        self.characters = characters
        self.activeCharacterID = activeCharacterID
        self.isHidden = isHidden

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.menu = NSMenu()
        self.characterSubmenu = NSMenu()

        self.sizeSlider = NSSlider(
            value: Double(clampedSize),
            minValue: Double(Self.minSize),
            maxValue: Double(Self.maxSize),
            target: nil,
            action: nil
        )
        self.sizeValueLabel = NSTextField(labelWithString: Self.formattedSizeReadout(for: clampedSize))
        self.toggleHideItem = NSMenuItem(
            title: isHidden ? "Show Companion" : "Hide Companion",
            action: nil,
            keyEquivalent: ""
        )
        self.launchAtLoginItem = NSMenuItem(
            title: "Launch at Login",
            action: nil,
            keyEquivalent: ""
        )
        self.accessibilitySeparator = NSMenuItem.separator()
        self.accessibilityItem = NSMenuItem(
            title: "Enable Accessibility (Exact Icons)...",
            action: nil,
            keyEquivalent: ""
        )

        super.init()

        configureStatusButton(iconURL: iconURL)
        buildMenu()
        refreshLaunchAtLoginState()
        refreshAccessibilityState()
    }

    // MARK: - Public Updates

    public func setCharacters(_ characters: [CharacterSummary], activeID: String) {
        self.characters = characters
        self.activeCharacterID = activeID
        rebuildCharacterSubmenu()
    }

    public func setIconURL(_ url: URL?) {
        configureStatusButton(iconURL: url)
    }

    public func setSize(_ size: CGFloat) {
        let clamped = min(max(size, Self.minSize), Self.maxSize)
        currentSize = clamped
        sizeSlider.doubleValue = Double(clamped)
        sizeValueLabel.stringValue = Self.formattedSizeReadout(for: clamped)
    }

    public func setHidden(_ hidden: Bool) {
        isHidden = hidden
        toggleHideItem.title = hidden ? "Show Companion" : "Hide Companion"
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        let currentlyEnabled = isLaunchAtLoginEnabled
        if enabled != currentlyEnabled {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                // Unbundled runs may fail SMAppService registration; fall back to reading live status.
            }
        }
        let updated = isLaunchAtLoginEnabled
        launchAtLoginItem.state = updated ? .on : .off
        onLaunchAtLoginChanged?(updated)
    }

    public func refreshLaunchAtLoginState() {
        launchAtLoginItem.state = isLaunchAtLoginEnabled ? .on : .off
    }

    public func refreshAccessibilityState() {
        let isTrusted = AXIsProcessTrusted()
        accessibilitySeparator.isHidden = isTrusted
        accessibilityItem.isHidden = isTrusted
    }

    // MARK: - NSMenuDelegate

    public func menuWillOpen(_ menu: NSMenu) {
        refreshLaunchAtLoginState()
        refreshAccessibilityState()
    }

    // MARK: - UI Setup

    private func configureStatusButton(iconURL: URL?) {
        guard let button = statusItem.button else { return }
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !version.isEmpty {
            button.toolTip = "Mac & Chibi v\(version)"
        } else {
            button.toolTip = "Mac & Chibi"
        }

        if let iconURL, let sourceImage = NSImage(contentsOf: iconURL) {
            let resized = Self.resizeMenuBarIcon(sourceImage, targetSize: NSSize(width: 18, height: 18))
            resized.isTemplate = false
            button.image = resized
        } else {
            let fallback = NSImage(
                systemSymbolName: "sparkles",
                accessibilityDescription: "Mac & Chibi"
            )
            fallback?.isTemplate = true
            button.image = fallback
        }
    }

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        // 1. Size slider custom view (48pt - 128pt, default 68pt)
        let sizeItem = NSMenuItem()
        sizeItem.view = makeSizeSliderView()
        menu.addItem(sizeItem)

        menu.addItem(.separator())

        // 2. Character submenu
        let characterItem = NSMenuItem(title: "Character", action: nil, keyEquivalent: "")
        characterItem.submenu = characterSubmenu
        menu.addItem(characterItem)
        rebuildCharacterSubmenu()

        // 3. Settings...
        let settingsItem = NSMenuItem(
            title: "Settings...",
            action: #selector(handleOpenSettingsClicked),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        // 4. Edit Bubble Wordings...
        let editBubblesItem = NSMenuItem(
            title: "Edit Bubble Wordings...",
            action: #selector(handleEditBubblesClicked),
            keyEquivalent: ""
        )
        editBubblesItem.target = self
        menu.addItem(editBubblesItem)

        let resetBubblesItem = NSMenuItem(
            title: "Reset Bubble Wordings",
            action: #selector(handleResetBubblesClicked),
            keyEquivalent: ""
        )
        resetBubblesItem.target = self
        menu.addItem(resetBubblesItem)

        menu.addItem(.separator())

        // 5. Hide / Show Companion toggle
        toggleHideItem.target = self
        toggleHideItem.action = #selector(handleToggleHideClicked)
        menu.addItem(toggleHideItem)

        // 6. Launch at Login
        launchAtLoginItem.target = self
        launchAtLoginItem.action = #selector(handleLaunchAtLoginClicked)
        menu.addItem(launchAtLoginItem)

        // 7. Optional Accessibility onboarding item (hidden automatically once trusted)
        menu.addItem(accessibilitySeparator)
        accessibilityItem.target = self
        accessibilityItem.action = #selector(handleEnableAccessibilityClicked)
        menu.addItem(accessibilityItem)

        menu.addItem(.separator())

        // 8. Quit Mac & Chibi
        let quitItem = NSMenuItem(
            title: "Quit Mac & Chibi",
            action: #selector(handleQuitClicked),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func makeSizeSliderView() -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 224, height: 54))

        let titleLabel = NSTextField(labelWithString: "Size")
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        sizeValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        sizeValueLabel.textColor = .secondaryLabelColor
        sizeValueLabel.alignment = .right
        sizeValueLabel.translatesAutoresizingMaskIntoConstraints = false

        sizeSlider.isContinuous = true
        sizeSlider.controlSize = .small
        sizeSlider.target = self
        sizeSlider.action = #selector(handleSizeSliderChanged(_:))
        sizeSlider.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(titleLabel)
        container.addSubview(sizeValueLabel)
        container.addSubview(sizeSlider)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),

            sizeValueLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            sizeValueLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            sizeValueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),

            sizeSlider.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            sizeSlider.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            sizeSlider.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            sizeSlider.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -6)
        ])

        return container
    }

    private func rebuildCharacterSubmenu() {
        characterSubmenu.removeAllItems()

        guard !characters.isEmpty else {
            let emptyItem = NSMenuItem(title: "No Characters", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            characterSubmenu.addItem(emptyItem)
            return
        }

        for summary in characters {
            let item = NSMenuItem(
                title: summary.displayName,
                action: #selector(handleCharacterSelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = summary.id
            item.state = (summary.id == activeCharacterID) ? .on : .off
            characterSubmenu.addItem(item)
        }
    }

    // MARK: - Actions

    @objc private func handleSizeSliderChanged(_ sender: NSSlider) {
        let newSize = min(max(CGFloat(round(sender.doubleValue)), Self.minSize), Self.maxSize)
        currentSize = newSize
        sizeValueLabel.stringValue = Self.formattedSizeReadout(for: newSize)
        onSizeChanged?(newSize)
    }

    @objc private func handleCharacterSelected(_ sender: NSMenuItem) {
        guard let selectedID = sender.representedObject as? String else { return }
        activeCharacterID = selectedID
        rebuildCharacterSubmenu()
        onCharacterSelected?(selectedID)
    }

    @objc private func handleOpenSettingsClicked() {
        onOpenSettingsRequested?()
    }

    @objc private func handleEditBubblesClicked() {
        onEditBubblesRequested?()
    }

    @objc private func handleResetBubblesClicked() {
        onResetBubblesRequested?()
    }

    @objc private func handleToggleHideClicked() {
        let nextHidden = !isHidden
        setHidden(nextHidden)
        onToggleHidden?(nextHidden)
    }

    @objc private func handleLaunchAtLoginClicked() {
        setLaunchAtLogin(!isLaunchAtLoginEnabled)
    }

    @objc private func handleEnableAccessibilityClicked() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func handleQuitClicked() {
        if let onQuitRequested {
            onQuitRequested()
        } else {
            NSApplication.shared.terminate(nil)
        }
    }

    // MARK: - Helpers

    private static func formattedSizeReadout(for size: CGFloat) -> String {
        let rounded = Int(round(size))
        let label: String
        if rounded <= 74 {
            label = "Small"
        } else if rounded <= 104 {
            label = "Medium"
        } else {
            label = "Large"
        }
        return "\(label) • \(rounded)pt"
    }

    private static func resizeMenuBarIcon(_ image: NSImage, targetSize: NSSize) -> NSImage {
        let result = NSImage(size: targetSize)
        result.lockFocus()
        if let context = NSGraphicsContext.current {
            context.imageInterpolation = .none
            context.shouldAntialias = false
        }
        let srcSize = image.size
        let destRect: NSRect
        if srcSize.width > 0, srcSize.height > 0 {
            let scale = min(targetSize.width / srcSize.width, targetSize.height / srcSize.height)
            let w = srcSize.width * scale
            let h = srcSize.height * scale
            destRect = NSRect(
                x: (targetSize.width - w) * 0.5,
                y: (targetSize.height - h) * 0.5,
                width: w,
                height: h
            )
        } else {
            destRect = NSRect(origin: .zero, size: targetSize)
        }
        image.draw(
            in: destRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        result.unlockFocus()
        return result
    }
}
