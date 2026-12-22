import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import MacAndChibiCore
@testable import MacAndChibiEngine

final class V2SuperpowersTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try super.tearDownWithError()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacAndChibiV2Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    // MARK: - 1. VitalitySystem & BrainMemoryStore Rhythm Memory

    func testVitalitySystemDrainBatterySymbiosisAndWindedRecovery() {
        var vitality = VitalitySystem(stamina: 0.95, vitality: 0.95)
        let pluggedFull = WorldState(power: PowerState(percentage: 100, isPluggedIn: true, isCharging: false, hasBattery: true))
        let lowBattery = WorldState(power: PowerState(percentage: 14, isPluggedIn: false, isCharging: false, hasBattery: true))

        // Repeated climbs drain stamina
        for _ in 0..<20 {
            vitality.update(activeIntent: .wallClimb(side: .right), world: pluggedFull, dt: 1.0, weights: PersonalityWeights())
        }
        XCTAssertLessThan(vitality.stamina, 0.45)

        // Rapid throw streak triggers winded state
        for _ in 0..<4 {
            vitality.recordExertionImpulse(amount: 0.08, isThrow: true)
        }
        XCTAssertTrue(vitality.snapshot.isWinded)

        // Low battery caps speed multiplier and marks battery-conserving
        vitality.update(activeIntent: .idleSit, world: lowBattery, dt: 1.0, weights: PersonalityWeights())
        XCTAssertTrue(vitality.snapshot.isBatteryConserving)
        XCTAssertEqual(vitality.snapshot.speedMultiplier, 0.72, accuracy: 0.01)

        // Full-charge plugged-in event restores vitality & stamina completely
        let fullEvent = WorldState(
            power: PowerState(percentage: 100, isPluggedIn: true, isCharging: false, hasBattery: true),
            recentEvents: [.batteryReachedFull]
        )
        vitality.update(activeIntent: .idleSit, world: fullEvent, dt: 1.0, weights: PersonalityWeights())
        XCTAssertEqual(vitality.stamina, 1.0, accuracy: 0.001)
        XCTAssertEqual(vitality.vitality, 1.0, accuracy: 0.001)
        XCTAssertFalse(vitality.snapshot.isWinded)
    }

    func testRhythmMemoryLearnsFocusHoursLateNightStreakAndMarathon() throws {
        let dir = try makeTempDir()
        let stateURL = dir.appendingPathComponent("brain_state.json")
        let store = BrainMemoryStore(fileURL: stateURL, isEnabled: true, throttleInterval: 0)

        var state = PersistedBrainState()
        // Accumulate 3.5 hours of focus at hour 10
        for _ in 0..<210 {
            state.recordRhythmSample(
                hour: 10,
                dateKey: "2026-12-20",
                dt: 60,
                isDeepFocus: true,
                isActive: true,
                continuousActiveSeconds: 3600
            )
        }
        XCTAssertTrue(state.isLearnedDeepFocusHour(10))
        XCTAssertFalse(state.isLearnedDeepFocusHour(15))

        // Consecutive late-night streak across two nights
        state.recordRhythmSample(hour: 1, dateKey: "2026-12-21", dt: 30, isDeepFocus: false, isActive: true, continuousActiveSeconds: 1200)
        XCTAssertEqual(state.lateNightStreakDays, 1)
        XCTAssertFalse(state.isOnLateNightStreak)

        state.recordRhythmSample(hour: 2, dateKey: "2026-12-22", dt: 30, isDeepFocus: false, isActive: true, continuousActiveSeconds: 1800)
        XCTAssertEqual(state.lateNightStreakDays, 2)
        XCTAssertTrue(state.isOnLateNightStreak)

        // Persist and reload after >15 min gap -> restores stamina while keeping Rhythm Memory
        state.stamina = 0.25
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 22
        comps.hour = 2
        comps.minute = 0
        let savedAt = try XCTUnwrap(Calendar.current.date(from: comps))
        XCTAssertTrue(store.save(state, now: savedAt))
        let reloaded = try XCTUnwrap(store.load(now: savedAt.addingTimeInterval(1_200)))
        XCTAssertEqual(reloaded.stamina, 1.0, accuracy: 0.001)
        XCTAssertEqual(reloaded.lateNightStreakDays, 2)
        XCTAssertTrue(reloaded.isLearnedDeepFocusHour(10))

        // Verify brain notices late-night streak & marathon survival
        let brain = UtilityCompanionBrain(
            characterWeights: PersonalityWeights(),
            memoryStore: store,
            seed: 99
        )
        let streakIntent = brain.tick(
            world: WorldState(idleSeconds: 5, currentHour: 2),
            now: savedAt.addingTimeInterval(1_205)
        )
        XCTAssertEqual(streakIntent, .lateNightStreakNoticed)

        let marathonIntent = brain.tick(
            world: WorldState(idleSeconds: 25, continuousActiveSeconds: 10_900, currentHour: 14),
            now: savedAt.addingTimeInterval(1_220)
        )
        XCTAssertEqual(marathonIntent, .celebrateMarathonSurvived)
    }

    // MARK: - 2. Ambient Webhook Parsing & Brain Reactions

    @MainActor
    func testWebhookHTTPParsingKindAliasesAndBrainReactions() throws {
        let body = #"{"type":"agent_waiting","title":"Codex","message":"Oi! Your agent's waiting!"}"#
        let raw = "POST /v1/notify HTTP/1.1\r\nHost: 127.0.0.1:8788\r\nAuthorization: Bearer secret\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let parsed = try XCTUnwrap(WebhookEventSensor.parseHTTPRequest(Data(raw.utf8)))
        XCTAssertEqual(parsed.method, "POST")
        XCTAssertEqual(parsed.path, "/v1/notify")
        XCTAssertEqual(parsed.headers["authorization"], "Bearer secret")

        XCTAssertEqual(WebhookEventSensor.mapKind("build_success"), .buildSuccess)
        XCTAssertEqual(WebhookEventSensor.mapKind("training_complete"), .buildSuccess)
        XCTAssertEqual(WebhookEventSensor.mapKind("build_failed"), .buildFailed)
        XCTAssertEqual(WebhookEventSensor.mapKind("agent_done"), .agentDone)
        XCTAssertEqual(WebhookEventSensor.mapKind("needs_input"), .agentWaiting)

        let brain = UtilityCompanionBrain(seed: 12)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let buildOK = brain.tick(
            world: WorldState(recentEvents: [.webhookEvent(kind: .buildSuccess, title: "Xcode", message: "Ship it!")]),
            now: now
        )
        XCTAssertEqual(buildOK, .celebrateMilestone(rareHype: true))
        XCTAssertEqual(brain.latestCustomBubbleText, "Ship it!")

        let buildFail = brain.tick(
            world: WorldState(recentEvents: [.webhookEvent(kind: .buildFailed, title: "Cargo", message: "Build failed")]),
            now: now.addingTimeInterval(5)
        )
        XCTAssertEqual(buildFail, .reactAppCrashed)

        let agentWait = brain.tick(
            world: WorldState(recentEvents: [.webhookEvent(kind: .agentWaiting, title: "Agent", message: "Oi! Your agent's waiting!")]),
            now: now.addingTimeInterval(10)
        )
        XCTAssertEqual(agentWait, .agentNotification(needsInput: true))
        XCTAssertEqual(brain.latestCustomBubbleText, "Oi! Your agent's waiting!")
    }

    // MARK: - 3. Dual-Machine RemoteServerSensor

    @MainActor
    func testRemoteServerSensorDetectsHighGPULoadJobFinishAndGamingMode() async {
        actor MockState {
            var payload = #"{"gpuUtilizationPercent":85,"gamingMode":false,"activeJobName":"whisper-train"}"#
            func set(_ next: String) { payload = next }
            func get() -> String { payload }
        }
        let mock = MockState()
        let sensor = RemoteServerSensor { request in
            let text = await mock.get()
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(text.utf8), resp)
        }

        var emitted: [MacEvent] = []
        sensor.onEvent = { emitted.append($0) }
        sensor.configure(DropToDoPreferences(enabled: true, serverURL: "http://192.168.1.50:8787", enableRemoteServerSensing: true))

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        await sensor.pollOnce(now: t0)
        await sensor.pollOnce(now: t0.addingTimeInterval(14))
        XCTAssertTrue(sensor.currentState.isReachable)
        XCTAssertGreaterThanOrEqual(sensor.currentState.sustainedHighGPUSeconds, 12.0)

        // Cool down -> emits job finished
        await mock.set(#"{"gpuUtilizationPercent":10,"gamingMode":false,"activeJobName":null}"#)
        await sensor.pollOnce(now: t0.addingTimeInterval(22))
        XCTAssertTrue(emitted.contains {
            if case .remoteServerJobFinished(let job, _) = $0 { return job == "whisper-train" }
            return false
        })

        // Gaming mode toggle -> emits gaming mode event
        await mock.set(#"{"gpuUtilizationPercent":95,"gamingMode":true,"activeJobName":null}"#)
        await sensor.pollOnce(now: t0.addingTimeInterval(30))
        XCTAssertTrue(emitted.contains(.remoteServerGamingModeChanged(isGaming: true)))
    }

    // MARK: - 4. RemoteDropActionRouter Safety & Gaming Mode Fallback

    func testRemoteDropActionRouterRenameSanitizationAndGamingFallback() async throws {
        XCTAssertNil(RemoteDropActionRouter.sanitizeFilename("../../..", defaultExtension: nil))
        XCTAssertEqual(
            RemoteDropActionRouter.sanitizeFilename("../dir/Author: Title?.pdf", defaultExtension: "pdf"),
            "Author Title.pdf"
        )

        let dir = try makeTempDir()
        let pdfURL = dir.appendingPathComponent("2403.01234.pdf")
        try Data("%PDF-1.4".utf8).write(to: pdfURL)

        let router = RemoteDropActionRouter { request in
            let json = #"{"status":"ok","action":"pdf_rename","renameTo":"../Vaswani - Attention.pdf","bubbleText":"Renamed PDF!"}"#
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(json.utf8), resp)
        }

        let prefs = DropToDoPreferences(enabled: true, serverURL: "http://192.168.1.50:8787", autoRenamePDF: true)
        let payload = DropPayload(kind: .pdf, fileURL: pdfURL, filename: pdfURL.lastPathComponent)

        // Gaming mode bypasses network completely with silent local fallback
        XCTAssertFalse(router.shouldRouteRemotely(payload: payload, preferences: prefs, isRemoteGamingMode: true))
        let gamingResult = await router.process(payload: payload, preferences: prefs, isRemoteGamingMode: true)
        XCTAssertEqual(gamingResult.status, .fallbackLocal)
        XCTAssertNil(gamingResult.bubbleText)

        // Active server renames safely inside original directory (no path traversal)
        let result = await router.process(payload: payload, preferences: prefs, isRemoteGamingMode: false)
        XCTAssertEqual(result.status, .processed)
        XCTAssertEqual(result.renamedFileURL?.lastPathComponent, "Vaswani - Attention.pdf")
        XCTAssertEqual(result.renamedFileURL?.deletingLastPathComponent().standardizedFileURL, dir.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Vaswani - Attention.pdf").path))
    }

    // MARK: - 5. LocalAIBubbleProvider Remote Endpoint & Gaming Mode Circuit Breaker

    func testLocalAIBubbleProviderRemotePrewarmAndGamingModeFallback() async {
        let provider = LocalAIBubbleProvider(
            isEnabled: true,
            transport: { request in
                XCTAssertEqual(request.url?.path, "/v1/bubble")
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let data = Data(#"{"status":"ok","phrase":"Late night coding again!"}"#.utf8)
                return (data, resp)
            },
            cooldownSeconds: 0
        )
        provider.updateRemoteServer(url: "http://192.168.1.50:8787", authToken: "tok")

        let ctx = BubbleContext(
            characterID: "companion",
            characterDisplayName: "Companion",
            bubbleKey: "sleepyNightMood",
            appCategory: .coding,
            currentHour: 2,
            continuousActiveMinutes: 185,
            remoteGPUUsagePercent: 12,
            isRemoteGamingMode: false,
            lateNightStreakDays: 3
        )
        provider.schedulePrewarmIfEligible(context: ctx)
        await provider.waitForActivePrewarm()
        XCTAssertEqual(provider.phrase(for: ctx), "Late night coding again!")

        // Gaming Mode immediately returns nil for static JSON fallback
        var gamingCtx = ctx
        gamingCtx.isRemoteGamingMode = true
        XCTAssertNil(provider.phrase(for: gamingCtx))
    }

    // MARK: - 6. LayoutMetrics Rising Auto-Hide Dock (S33) & Negative Coords

    func testLayoutMetricsRisingDockAndNegativeMultiMonitor() {
        let leftNegScreen = ScreenGeometry(
            displayID: 2,
            frame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 875),
            playableFrame: CGRect(x: -1440, y: 0, width: 1440, height: 875),
            risingDockFrame: CGRect(x: -1000, y: 0, width: 600, height: 74),
            dockAutohide: true,
            dockOrientation: "bottom"
        )
        let primary = ScreenGeometry(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            playableFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            notchRect: CGRect(x: 652, y: 944, width: 208, height: 38),
            dockAutohide: true
        )
        let layout = LayoutMetrics(characterSize: 68, screen: primary, allScreens: [leftNegScreen, primary])

        let aboveDock = layout.floorY(for: CGPoint(x: -700, y: 10), in: leftNegScreen)
        XCTAssertEqual(aboveDock, 74, accuracy: 0.5)

        let besideDock = layout.floorY(for: CGPoint(x: -1300, y: 10), in: leftNegScreen)
        XCTAssertEqual(besideDock, 0, accuracy: 0.5)

        let span = layout.horizontalSpan(for: CGPoint(x: -700, y: 100))
        XCTAssertEqual(span.minX, -1440, accuracy: 0.5)
        XCTAssertEqual(span.maxX, 1512, accuracy: 0.5)
    }

    // MARK: - 7. DynamicFolderCharacterPack Synthetic Pack Loading

    func testDynamicFolderCharacterPackLoadsFromTempDirectory() throws {
        let root = try makeTempDir()
        let packDir = root.appendingPathComponent("Test.chibipack", isDirectory: true)
        let spritesDir = packDir.appendingPathComponent("sprites", isDirectory: true)
        try FileManager.default.createDirectory(at: spritesDir, withIntermediateDirectories: true)

        let manifest = """
        {
          "formatVersion": 2,
          "id": "synthetic_hero",
          "displayName": "Synthetic Hero",
          "author": "Tests",
          "tagline": "Fast · Dash",
          "traversalStyle": "dashJump",
          "personalityWeights": { "curiosityBias": 1.2 }
        }
        """
        try manifest.write(to: packDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try #"{"warnLowBattery":["Low power!"]}"#.write(to: packDir.appendingPathComponent("bubbles.json"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: spritesDir.appendingPathComponent("idle_sit.png"))

        let defaults = UserDefaults(suiteName: "com.macandchibi.v2tests.\(UUID().uuidString)")!
        let registry = CharacterRegistry(packs: [], userDefaults: defaults)
        let loaded = registry.loadExternalPacks(from: root)
        XCTAssertEqual(loaded, ["synthetic_hero"])
        XCTAssertEqual(registry.activePack.displayName, "Synthetic Hero")
        XCTAssertEqual(registry.activePack.abilityProfile.traversalStyle, .dashJump)
        XCTAssertNotNil(registry.activePack.spriteURL(for: .idle_sit))
    }

    // MARK: - 8. Rendering & Hide Regression Tests (v2.0.1)

    @MainActor
    func testPetCanvasViewLayerHostingAttachesSpriteAndShadowImmediately() {
        let size: CGFloat = 68
        let side = size + PetWindow.padding(for: size)
        let canvas = PetCanvasView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        canvas.characterSize = size

        XCTAssertNotNil(canvas.layer, "PetCanvasView must host a root CALayer immediately after init")
        XCTAssertTrue(canvas.spriteLayer.superlayer === canvas.layer, "spriteLayer must be attached to root layer immediately")

        let window = PetWindow(contentView: canvas, initialSize: size)
        XCTAssertTrue(window.shadowLayer.superlayer === canvas.layer, "shadowLayer must be attached to root layer immediately")

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let testImage = ctx.makeImage()!
        canvas.setSpriteContents(cgImage: testImage)

        XCTAssertNotNil(canvas.spriteLayer.contents)
        XCTAssertGreaterThan(canvas.spriteLayer.bounds.width, 0)
        XCTAssertGreaterThan(canvas.spriteLayer.bounds.height, 0)
    }

    @MainActor
    func testEffectsOverlayForceOrderOutClearsActiveVisuals() {
        let overlay = EffectsOverlayWindow(screenFrame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876),
            playableFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        overlay.update(
            dt: 0.05,
            screen: screen,
            characterBottomCenter: CGPoint(x: 500, y: 100),
            characterSize: 68,
            effectState: nil,
            effectRenderer: nil,
            traversalStyle: .dashJump,
            particle: .zzz,
            effectCue: .none,
            bubbleText: "Zzz...",
            isHidden: false
        )
        XCTAssertTrue(overlay.hasActiveVisuals)

        overlay.forceOrderOut()
        XCTAssertFalse(overlay.hasActiveVisuals)
    }

    @MainActor
    func testOverlayStealthHideAndNapToIdleClearsEffectsCleanly() {
        let pack = LuffyCharacterPack()
        let controller = PetOverlayController(initialSize: 68)
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876),
            playableFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        let world = WorldState(screen: screen)

        controller.start()
        defer { controller.stop() }

        XCTAssertTrue(controller.debugHasAttachedSpriteLayer)

        controller.update(
            intent: .nap,
            presentation: pack.presentation(for: .nap),
            bubbleText: nil,
            world: world,
            pack: pack
        )
        XCTAssertTrue(controller.debugIsPetWindowVisible)

        controller.update(
            intent: .vibeToMusic,
            presentation: pack.presentation(for: .vibeToMusic),
            bubbleText: nil,
            world: world,
            pack: pack
        )
        XCTAssertTrue(controller.debugIsPetWindowVisible)

        controller.update(
            intent: .stealthHide,
            presentation: pack.presentation(for: .stealthHide),
            bubbleText: nil,
            world: world,
            pack: pack
        )
        XCTAssertFalse(controller.debugHasActiveOverlayEffects)
        XCTAssertFalse(controller.debugIsPetWindowVisible)

        controller.update(
            intent: .idleSit,
            presentation: pack.presentation(for: .idleSit),
            bubbleText: nil,
            world: world,
            pack: pack
        )
        XCTAssertTrue(controller.debugIsPetWindowVisible)
        XCTAssertTrue(controller.debugHasAttachedSpriteLayer)
    }
}
