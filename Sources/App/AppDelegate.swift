import AppKit
import ApplicationServices
import Foundation
import MacAndChibiCore
import MacAndChibiEngine

/// Main coordinator wiring Perception -> Autonomous Brain -> CharacterPack ->
/// GPU Overlay, Drop-to-Do Action Router, Native Settings, and Menu Bar.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let characterSizeDefaultsKey = "MacAndChibi.characterSize"
    private static let defaultCharacterSize: CGFloat = 68
    private static let defaultBubbleDisplayDuration: TimeInterval = 4.5

    private var preferencesStore: PreferencesStore!
    private var perceptionEngine: MacPerceptionEngine!
    private var brain: UtilityCompanionBrain!
    private var characterRegistry: CharacterRegistry!
    private var bubbleConfigStore: BubbleConfigStore!
    private var localAIProvider: LocalAIBubbleProvider!
    private var dropActionRouter: RemoteDropActionRouter!
    private var overlayController: PetOverlayController!
    private var statusBarController: StatusBarController!
    private var settingsWindowController: SettingsWindowController!

    private var latestWorld: WorldState = WorldState()
    private var currentIntent: CompanionIntent = .idleSit
    private var currentBubbleKey: String?
    private var currentBubbleText: String?
    private var bubbleExpiresAt: Date?
    private var transientCustomBubbleText: String?
    private var activeDropTask: Task<Void, Never>?
    private var sleepObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier {
            let currentPID = ProcessInfo.processInfo.processIdentifier
            let duplicates = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != currentPID }
            if !duplicates.isEmpty {
                NSApplication.shared.terminate(nil)
                return
            }
        }

        let initialSize = loadSavedCharacterSize()

        let prefsStore = PreferencesStore()
        self.preferencesStore = prefsStore

        let registry = CharacterRegistry(packs: [LuffyCharacterPack()])
        _ = registry.loadExternalPacks()
        let activePack = registry.activePack
        self.characterRegistry = registry

        let store = BubbleConfigStore(pack: activePack) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshBubbleTextFromStore()
            }
        }
        store.ensureEditableUserConfigExists()
        self.bubbleConfigStore = store

        let aiProvider = LocalAIBubbleProvider(isEnabled: prefsStore.preferences.enableLocalAIBubbles)
        aiProvider.updateRemoteServer(
            url: prefsStore.preferences.dropToDo.enabled ? prefsStore.preferences.dropToDo.serverURL : nil,
            authToken: prefsStore.preferences.dropToDo.authToken
        )
        self.localAIProvider = aiProvider

        let dropRouter = RemoteDropActionRouter()
        self.dropActionRouter = dropRouter

        let brain = UtilityCompanionBrain(
            characterWeights: activePack.personalityWeights,
            preferences: prefsStore.preferences
        )
        self.brain = brain

        let perception = MacPerceptionEngine()
        perception.updatePreferences(prefsStore.preferences)
        self.perceptionEngine = perception

        let overlay = PetOverlayController(initialSize: initialSize)
        overlay.setBubbleThemeMode(prefsStore.preferences.bubbleThemeMode)
        self.overlayController = overlay

        let summaries = registry.availablePacks.map {
            CharacterSummary(id: $0.id, displayName: $0.displayName)
        }
        let statusBar = StatusBarController(
            initialSize: initialSize,
            characters: summaries,
            activeCharacterID: activePack.id,
            iconURL: activePack.menuBarIconURL(),
            isHidden: false
        )
        self.statusBarController = statusBar

        self.settingsWindowController = SettingsWindowController(
            dependencies: makeSettingsDependencies()
        )

        wireCallbacks()
        observeSystemSleep()

        overlay.start()
        perception.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        activeDropTask?.cancel()
        activeDropTask = nil
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        brain?.saveState()
        perceptionEngine?.stop()
        overlayController?.stop()
    }

    // MARK: - Settings Dependencies

    private func makeSettingsDependencies() -> SettingsDependencies {
        let router = self.dropActionRouter!
        return SettingsDependencies(
            preferencesStore: preferencesStore,
            currentSize: { [weak self] in
                self?.statusBarController.currentSize ?? Self.defaultCharacterSize
            },
            onSizeChanged: { [weak self] newSize in
                self?.applyCharacterSize(newSize, syncStatusBar: true)
            },
            characters: { [weak self] in
                guard let self else { return [] }
                _ = self.characterRegistry.loadExternalPacks()
                return self.characterRegistry.availablePacks.map { pack in
                    CharacterSettingsOption(
                        id: pack.id,
                        displayName: pack.displayName,
                        author: pack.author,
                        tagline: pack.tagline,
                        traversalLabel: CharacterSettingsOption.traversalLabel(for: pack.abilityProfile.traversalStyle),
                        iconURL: pack.menuBarIconURL()
                    )
                }
            },
            activeCharacterID: { [weak self] in
                self?.characterRegistry.activePackID ?? ""
            },
            onCharacterSelected: { [weak self] packID in
                self?.selectCharacterPack(id: packID)
            },
            onOpenCharacterPacksFolder: {
                let packsDir = CharacterRegistry.defaultUserPacksDirectoryURL()
                try? FileManager.default.createDirectory(at: packsDir, withIntermediateDirectories: true)
                NSWorkspace.shared.open(packsDir)
            },
            isLaunchAtLoginEnabled: { [weak self] in
                self?.statusBarController.isLaunchAtLoginEnabled ?? false
            },
            onSetLaunchAtLogin: { [weak self] enabled in
                self?.statusBarController.setLaunchAtLogin(enabled)
            },
            loadBubbles: { [weak self] in
                self?.bubbleConfigStore.allPhrases() ?? [:]
            },
            onSaveBubbles: { [weak self] updatedMap in
                guard let self else { return }
                for (key, phrases) in updatedMap {
                    self.bubbleConfigStore.setPhrases(phrases, for: key)
                }
                _ = self.bubbleConfigStore.saveUserOverrides()
                self.refreshBubbleTextFromStore()
            },
            onResetBubbles: { [weak self] in
                guard let self else { return [:] }
                let reset = self.bubbleConfigStore.resetUserOverridesToDefaults()
                self.refreshBubbleTextFromStore()
                return reset
            },
            onOpenRawBubblesJSON: { [weak self] in
                self?.bubbleConfigStore.openUserConfigInDefaultEditor()
            },
            onPreviewBubble: { [weak self] text in
                self?.overlayController.showPreviewBubble(text, duration: 3.2)
            },
            aiStatusText: { [weak self] in
                self?.localAIProvider.statusDescription ?? "Disabled"
            },
            isAccessibilityTrusted: {
                AXIsProcessTrusted()
            },
            onRequestAccessibility: { [weak self] in
                let promptKey = "AXTrustedCheckOptionPrompt"
                let options = [promptKey: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
                self?.statusBarController.refreshAccessibilityState()
            },
            onTestDropServer: { dropPrefs in
                let health = await router.checkHealth(preferences: dropPrefs)
                return (health.isReachable, health.message)
            }
        )
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        preferencesStore.onPreferencesChanged = { [weak self] newPrefs in
            guard let self else { return }
            self.brain.preferences = newPrefs
            self.perceptionEngine.updatePreferences(newPrefs)
            self.localAIProvider.updateRemoteServer(
                url: newPrefs.dropToDo.enabled ? newPrefs.dropToDo.serverURL : nil,
                authToken: newPrefs.dropToDo.authToken
            )
            self.localAIProvider.isEnabled = newPrefs.enableLocalAIBubbles
            self.overlayController.setBubbleThemeMode(newPrefs.bubbleThemeMode)
            self.applyIntent(
                self.currentIntent,
                world: self.latestWorld,
                now: Date(),
                forceBubbleRefresh: false
            )
            self.settingsWindowController.refreshIfOpen()
        }

        statusBarController.onSizeChanged = { [weak self] newSize in
            self?.applyCharacterSize(newSize, syncStatusBar: false)
        }

        statusBarController.onCharacterSelected = { [weak self] packID in
            self?.selectCharacterPack(id: packID)
        }

        statusBarController.onOpenSettingsRequested = { [weak self] in
            self?.settingsWindowController.showWindow()
        }

        statusBarController.onEditBubblesRequested = { [weak self] in
            self?.bubbleConfigStore.openUserConfigInDefaultEditor()
        }

        statusBarController.onResetBubblesRequested = { [weak self] in
            guard let self else { return }
            self.bubbleConfigStore.resetUserOverridesToDefaults()
            self.refreshBubbleTextFromStore()
            self.settingsWindowController.refreshIfOpen()
        }

        statusBarController.onToggleHidden = { [weak self] isHidden in
            self?.overlayController.setHiddenByUser(isHidden)
        }

        statusBarController.onLaunchAtLoginChanged = { [weak self] _ in
            self?.settingsWindowController.refreshIfOpen()
        }

        statusBarController.onQuitRequested = { [weak self] in
            self?.brain.saveState()
            self?.perceptionEngine.stop()
            self?.overlayController.stop()
            NSApplication.shared.terminate(nil)
        }

        overlayController.onBeforePasteboardWrite = { [weak self] in
            self?.perceptionEngine.ignoreNextClipboardChange()
        }

        overlayController.onCursorAttentionChanged = { [weak self] isActive in
            self?.brain.isUserHoveringNearby = isActive
        }

        overlayController.onDropPayloadReceived = { [weak self] payload in
            self?.handleDropPayload(payload)
        }

        overlayController.onUserEvent = { [weak self] event in
            self?.handleUserEvent(event)
        }

        perceptionEngine.onWorldUpdate = { [weak self] world in
            guard let self else { return }
            self.latestWorld = world
            let now = world.timestamp
            let intent = self.brain.tick(world: world, now: now)
            self.applyIntent(
                intent,
                world: world,
                now: now,
                forceBubbleRefresh: false
            )
        }
    }

    private func observeSystemSleep() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.brain?.saveState()
            }
        }
    }

    // MARK: - Actions & Drop-to-Do

    private func applyCharacterSize(_ newSize: CGFloat, syncStatusBar: Bool) {
        let clamped = PhysicsEngine.clampSize(newSize)
        UserDefaults.standard.set(Double(clamped), forKey: Self.characterSizeDefaultsKey)
        overlayController.setCharacterSize(clamped)
        if syncStatusBar {
            statusBarController.setSize(clamped)
        }
        settingsWindowController.refreshIfOpen()
    }

    private func selectCharacterPack(id packID: String) {
        guard characterRegistry.selectPack(id: packID) else { return }
        let newPack = characterRegistry.activePack
        brain.characterWeights = newPack.personalityWeights
        bubbleConfigStore.loadDefaults(from: newPack)
        localAIProvider.clearCache()
        let summaries = characterRegistry.availablePacks.map {
            CharacterSummary(id: $0.id, displayName: $0.displayName)
        }
        statusBarController.setCharacters(summaries, activeID: newPack.id)
        statusBarController.setIconURL(newPack.menuBarIconURL())
        applyIntent(
            currentIntent,
            world: latestWorld,
            now: Date(),
            forceBubbleRefresh: true
        )
        settingsWindowController.refreshIfOpen()
    }

    private func handleDropPayload(_ payload: DropPayload) {
        let dropPrefs = preferencesStore.preferences.dropToDo
        let isRemoteGamingMode = latestWorld.remoteServer.isGamingMode
        guard dropActionRouter.shouldRouteRemotely(
            payload: payload,
            preferences: dropPrefs,
            isRemoteGamingMode: isRemoteGamingMode
        ) else {
            transientCustomBubbleText = nil
            handleUserEvent(.contentDroppedToClipboard(kind: payload.kind))
            return
        }

        activeDropTask?.cancel()
        transientCustomBubbleText = nil
        handleUserEvent(.dropProcessingStarted(kind: payload.kind))

        let router = self.dropActionRouter!
        activeDropTask = Task { [weak self] in
            let result = await router.process(
                payload: payload,
                preferences: dropPrefs,
                isRemoteGamingMode: isRemoteGamingMode,
                onBeforePasteboardWrite: { [weak self] in
                    self?.perceptionEngine.ignoreNextClipboardChange()
                }
            )
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.transientCustomBubbleText = result.bubbleText
                self.handleUserEvent(.contentDroppedToClipboard(kind: payload.kind))
            }
        }
    }

    private func handleUserEvent(_ event: MacEvent) {
        let now = Date()
        var world = perceptionEngine.currentState
        world.mouseLocation = NSEvent.mouseLocation
        latestWorld = world

        if let overrideIntent = brain.notifyUserInteraction(event, world: world, now: now) {
            applyIntent(
                overrideIntent,
                world: world,
                now: now,
                forceBubbleRefresh: true
            )
        } else if case .userDragEnded = event {
            let nextIntent = brain.tick(world: world, now: now)
            applyIntent(
                nextIntent,
                world: world,
                now: now,
                forceBubbleRefresh: false
            )
        } else if case .throwSettled = event {
            let nextIntent = brain.tick(world: world, now: now)
            applyIntent(
                nextIntent,
                world: world,
                now: now,
                forceBubbleRefresh: false
            )
        }
    }

    // MARK: - Intent & Bubble Lifecycle

    private func applyIntent(
        _ intent: CompanionIntent,
        world: WorldState,
        now: Date,
        forceBubbleRefresh: Bool
    ) {
        let pack = characterRegistry.activePack
        let presentation = pack.presentation(for: intent)
        let intentChanged = (intent != currentIntent)

        currentIntent = intent

        if intentChanged || forceBubbleRefresh || presentation.bubbleKey != currentBubbleKey {
            currentBubbleKey = presentation.bubbleKey

            if case .clipboardCaught = intent, let customBubble = transientCustomBubbleText {
                currentBubbleText = customBubble
                transientCustomBubbleText = nil
                bubbleExpiresAt = now.addingTimeInterval(3.8)
            } else if let webhookBubble = brain.latestCustomBubbleText {
                currentBubbleText = webhookBubble
                let visibleSeconds = max(presentation.duration ?? Self.defaultBubbleDisplayDuration, 3.0)
                bubbleExpiresAt = now.addingTimeInterval(min(visibleSeconds, 7.0))
            } else if let key = presentation.bubbleKey {
                currentBubbleText = resolveBubblePhrase(for: key, pack: pack, world: world)
                let visibleSeconds = max(presentation.duration ?? Self.defaultBubbleDisplayDuration, 2.2)
                bubbleExpiresAt = now.addingTimeInterval(min(visibleSeconds, 6.5))
            } else {
                currentBubbleText = nil
                bubbleExpiresAt = nil
            }
        } else if let webhookBubble = brain.latestCustomBubbleText, webhookBubble != currentBubbleText {
            currentBubbleText = webhookBubble
            let visibleSeconds = max(presentation.duration ?? Self.defaultBubbleDisplayDuration, 3.0)
            bubbleExpiresAt = now.addingTimeInterval(min(visibleSeconds, 7.0))
        }

        let visibleBubble: String?
        if let text = currentBubbleText,
           let expiresAt = bubbleExpiresAt,
           now <= expiresAt {
            visibleBubble = text
        } else {
            visibleBubble = nil
        }

        overlayController.update(
            intent: intent,
            presentation: presentation,
            bubbleText: visibleBubble,
            world: world,
            pack: pack,
            vitality: brain.vitalitySnapshot,
            preferences: preferencesStore.preferences
        )
    }

    private func resolveBubblePhrase(
        for key: String,
        pack: any CharacterPack,
        world: WorldState
    ) -> String? {
        if preferencesStore.preferences.enableLocalAIBubbles {
            let context = BubbleContext(
                characterID: pack.id,
                characterDisplayName: pack.displayName,
                bubbleKey: key,
                appCategory: world.frontmostAppCategory,
                currentHour: world.currentHour,
                isPluggedIn: world.power.isPluggedIn,
                batteryPercentage: world.power.percentage,
                isLowPowerMode: world.isLowPowerModeEnabled,
                cpuUsagePercent: world.cpuUsagePercent,
                thermal: world.thermal,
                continuousActiveMinutes: Int(max(0, world.continuousActiveSeconds) / 60.0),
                remoteGPUUsagePercent: world.remoteServer.gpuUtilizationPercent,
                isRemoteGamingMode: world.remoteServer.isGamingMode,
                lateNightStreakDays: brain.persistedState.lateNightStreakDays
            )
            localAIProvider.schedulePrewarmIfEligible(context: context)
            if let aiPhrase = localAIProvider.phrase(for: context) {
                return aiPhrase
            }
        }
        return bubbleConfigStore.phrase(for: key)
    }

    private func refreshBubbleTextFromStore() {
        guard let key = currentBubbleKey else { return }
        let pack = characterRegistry.activePack
        currentBubbleText = resolveBubblePhrase(for: key, pack: pack, world: latestWorld)
        let now = Date()
        let visibleBubble = (bubbleExpiresAt.map { now <= $0 } ?? false) ? currentBubbleText : nil
        let presentation = pack.presentation(for: currentIntent)
        overlayController.update(
            intent: currentIntent,
            presentation: presentation,
            bubbleText: visibleBubble,
            world: latestWorld,
            pack: pack,
            vitality: brain.vitalitySnapshot,
            preferences: preferencesStore.preferences
        )
    }

    private func loadSavedCharacterSize() -> CGFloat {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Self.characterSizeDefaultsKey) != nil else {
            return Self.defaultCharacterSize
        }
        let saved = CGFloat(defaults.double(forKey: Self.characterSizeDefaultsKey))
        guard saved > 0 else { return Self.defaultCharacterSize }
        return PhysicsEngine.clampSize(saved)
    }
}
