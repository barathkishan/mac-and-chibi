import AppKit
import Foundation
import MacAndChibiCore
import MacAndChibiEngine

/// Main coordinator wiring Perception -> Autonomous Brain -> CharacterPack -> Overlay & MenuBar.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let characterSizeDefaultsKey = "MacAndChibi.characterSize"
    private static let defaultCharacterSize: CGFloat = 68
    private static let defaultBubbleDisplayDuration: TimeInterval = 4.5

    private var perceptionEngine: MacPerceptionEngine!
    private var brain: UtilityCompanionBrain!
    private var characterRegistry: CharacterRegistry!
    private var bubbleConfigStore: BubbleConfigStore!
    private var overlayController: PetOverlayController!
    private var statusBarController: StatusBarController!

    private var latestWorld: WorldState = WorldState()
    private var currentIntent: CompanionIntent = .idleSit
    private var currentBubbleKey: String?
    private var currentBubbleText: String?
    private var bubbleExpiresAt: Date?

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

        let registry = CharacterRegistry(packs: [LuffyCharacterPack()])
        let activePack = registry.activePack
        self.characterRegistry = registry

        let store = BubbleConfigStore(pack: activePack) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshBubbleTextFromStore()
            }
        }
        store.ensureEditableUserConfigExists()
        self.bubbleConfigStore = store

        let brain = UtilityCompanionBrain(characterWeights: activePack.personalityWeights)
        self.brain = brain

        let perception = MacPerceptionEngine()
        self.perceptionEngine = perception

        let overlay = PetOverlayController(initialSize: initialSize)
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

        wireCallbacks()

        overlay.start()
        perception.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        perceptionEngine?.stop()
        overlayController?.stop()
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        statusBarController.onSizeChanged = { [weak self] newSize in
            guard let self else { return }
            let clamped = PhysicsEngine.clampSize(newSize)
            UserDefaults.standard.set(Double(clamped), forKey: Self.characterSizeDefaultsKey)
            self.overlayController.setCharacterSize(clamped)
        }

        statusBarController.onCharacterSelected = { [weak self] packID in
            guard let self else { return }
            guard self.characterRegistry.selectPack(id: packID) else { return }
            let newPack = self.characterRegistry.activePack
            self.brain.characterWeights = newPack.personalityWeights
            self.bubbleConfigStore.loadDefaults(from: newPack)
            self.statusBarController.setIconURL(newPack.menuBarIconURL())
            self.applyIntent(
                self.currentIntent,
                world: self.latestWorld,
                now: Date(),
                forceBubbleRefresh: true
            )
        }

        statusBarController.onEditBubblesRequested = { [weak self] in
            self?.bubbleConfigStore.openUserConfigInDefaultEditor()
        }

        statusBarController.onResetBubblesRequested = { [weak self] in
            guard let self else { return }
            self.bubbleConfigStore.resetUserOverridesToDefaults()
            self.refreshBubbleTextFromStore()
        }

        statusBarController.onToggleHidden = { [weak self] isHidden in
            self?.overlayController.setHiddenByUser(isHidden)
        }

        statusBarController.onQuitRequested = { [weak self] in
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

        overlayController.onUserEvent = { [weak self] event in
            guard let self else { return }
            let now = Date()
            var world = self.perceptionEngine.currentState
            world.mouseLocation = NSEvent.mouseLocation
            self.latestWorld = world

            if let overrideIntent = self.brain.notifyUserInteraction(event, world: world, now: now) {
                self.applyIntent(
                    overrideIntent,
                    world: world,
                    now: now,
                    forceBubbleRefresh: true
                )
            } else if case .userDragEnded = event {
                let nextIntent = self.brain.tick(world: world, now: now)
                self.applyIntent(
                    nextIntent,
                    world: world,
                    now: now,
                    forceBubbleRefresh: false
                )
            } else if case .throwSettled = event {
                let nextIntent = self.brain.tick(world: world, now: now)
                self.applyIntent(
                    nextIntent,
                    world: world,
                    now: now,
                    forceBubbleRefresh: false
                )
            }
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
            if let key = presentation.bubbleKey {
                currentBubbleText = bubbleConfigStore.phrase(for: key)
                let visibleSeconds = max(presentation.duration ?? Self.defaultBubbleDisplayDuration, 2.2)
                bubbleExpiresAt = now.addingTimeInterval(min(visibleSeconds, 6.5))
            } else {
                currentBubbleText = nil
                bubbleExpiresAt = nil
            }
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
            pack: pack
        )
    }

    private func refreshBubbleTextFromStore() {
        guard let key = currentBubbleKey else { return }
        currentBubbleText = bubbleConfigStore.phrase(for: key)
        let now = Date()
        let visibleBubble = (bubbleExpiresAt.map { now <= $0 } ?? false) ? currentBubbleText : nil
        let pack = characterRegistry.activePack
        let presentation = pack.presentation(for: currentIntent)
        overlayController.update(
            intent: currentIntent,
            presentation: presentation,
            bubbleText: visibleBubble,
            world: latestWorld,
            pack: pack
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
