# Changelog

All notable changes to **Mac & Chibi** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.0.1] - 2026-12-22

### Fixed
- **Invisible Companion Sprite (`PetCanvasView` & `PetWindow`):**
  - Switched `PetCanvasView` to explicit AppKit layer-hosting (`self.layer = rootLayer` before `wantsLayer = true`) and added idempotent sublayer attachment in `init`, `viewDidMoveToWindow()`, `layout()`, and `setSpriteContents()`. Previously, `self.layer` was `nil` during `init(frame:)`, so `spriteLayer`, drop highlight rings, and `PetWindow.shadowLayer` were never attached to the window layer tree—leaving only `EffectsOverlayWindow` particles visible on screen.
  - Updated `spriteLayer` filtering to `.trilinear` minification / `.linear` magnification for crisp high-clarity downscaling of 256×256 sprites.
- **Frozen / Stuck Sleep (`Zzz`) and Music (`♪`) Particles (`PetOverlayController` & `EffectsOverlayWindow`):**
  - Replaced window-bound `petWindow.displayLink` (which could stall on transparent/borderless panels across Space changes or fullscreen transitions) with a reliable adaptive `RunLoop.main` `.common`-mode timer (`60 Hz` active motion, `20 Hz` calm ambient particles/bubbles, `4 Hz / 1 Hz` coalesced Idle Sleep watchdog with GPU `CABasicAnimation` breathing).
  - Fixed `stealthHide` ordering so effects are cleared and both windows are ordered out immediately instead of pausing the render loop before hiding.
  - Added `EffectsCanvasView.clearAllVisuals()` so `forceOrderOut()` and hide transitions wipe `activeEffectState`, particle buffers, and dirty rects cleanly before ordering out.
  - Ensured `renderCurrentFrame` re-orders `petWindow` front whenever transitioning back from hidden/offscreen to visible.
- **False-Positive Music Vibing (`S32` CoreAudio Debounce):**
  - Debounced `kAudioDevicePropertyDeviceIsRunningSomewhere` by `2.0s` and ignored muted output so brief system notification chimes do not trigger `.vibeToMusic`.
- **Regression Tests:** Added 3 `@MainActor` XCTest regression checks covering immediate layer-hosting attachment, `EffectsOverlayWindow.forceOrderOut()` cleanup, and `nap` → `vibeToMusic` → `stealthHide` → `idleSit` transitions.

## [2.0.0] - 2026-12-22

### Added
- **Drop-to-Do / Smart Drop-to-Transform (`Sources/DropActions` & `server/drop-to-do/`):**
  - Optional LAN bridge to a paired Windows/PC Python worker running **Ollama Vision**, **Speaches (Whisper)**, **pypdf**, and **ffmpeg**.
  - Drag a messy PDF (`2403.01234.pdf`) → safe in-place rename (`Author - Title.pdf`), screenshot of a table/equation/code → Markdown/CSV/LaTeX straight to clipboard, voice note/audio → transcript in clipboard, URL → 3-bullet Markdown digest.
  - Hold `⌥ Option` to force plain local Drop-to-Clipboard; automatically falls back to silent local copy whenever offline or in **Gaming Mode**. Zero clipboard history stored.
- **Ambient Agent & Build Webhooks (`WebhookEventSensor`):**
  - Optional local/LAN HTTP listener (`NWListener`, default port `8788`, `/v1/notify`) with constant-time Bearer auth so terminals, Git hooks, and Windows AI agents can trigger visual reactions (`build_success` → Gear 5 celebration, `build_failed` → jaw-drop crash, `agent_done`/`agent_waiting` → corner zip with custom bubble).
  - Ships ready-to-use helpers: `scripts/chibi-notify.sh` (Mac/Git hooks) and `server/drop-to-do/notify_mac.py` (Windows/agents).
- **Dual-Machine "Haki" Presence (`RemoteServerSensor`):**
  - Background telemetry polling (`GET /health`) detects sustained Windows GPU AI jobs (`>= 70%` for `>= 8s`) and fires Gear 2 + steam on your Mac, celebrates job completion, and gives a quick wave when Windows switches to **Gaming Mode**.
- **Live Non-Repetitive Comic Bubbles (`LocalAIBubbleProvider`):**
  - Opt-in zero-lag O(1) cached phrase pre-warming from your Windows server's Ollama (`POST /v1/bubble`) or localhost Ollama using sanitized situational context (hour, CPU, active minutes, app category, remote GPU, late-night streak). Falls back seamlessly to static `bubbles.json` during Gaming Mode.
- **Multi-Week Rhythm Memory (`BrainMemoryStore` & `VitalitySystem`):**
  - Learns your deep-focus hours automatically with daily exponential decay so the companion stays extra calm without manual toggles, notices consecutive late-night streaks (`00:00–04:59`), and celebrates surviving 3-hour marathon sessions.
  - Hidden organic stamina/vitality metabolism coupled to battery power, thermal stress, and exertion (zero HP/energy HUD).
- **Native 4-Tab macOS Settings Window (`⌘,`):**
  - Lazy-allocated SwiftUI Settings (0 MB when closed): **Companion**, **Bubbles** (with auto/light/dark comic theme + live preview editor), **Drop-to-Do** (LAN worker, dual-machine sensing, webhooks), and **Quiet & Privacy** (camera/mic call quiet behavior, Focus/DND, Low Power Mode chill, per-app quiet list).
- **Biomechanical Wall Climbing v2 & 8 New Luffy Sprites (68 Total):**
  - Alternating 4-beat reach/pull wall climbing (`climb_reach_left`, `climb_pull_left`, `climb_reach_right`, `climb_pull_right`), `wall_slide_down`, `wall_ledge_vault`, `wind_brace` (Spaces swipe), and `recover_breath`.
- **100% Pluggable Character-Isolated Architecture (`v2`):**
  - All Luffy-specific code and `LuffyRubberArmRenderer` live strictly inside `Sources/Characters/Luffy/` and `Resources/Characters/luffy/`.
  - Added `DynamicFolderCharacterPack` (`*.chibipack` external pack loader) and `scripts/validate_pack.swift` (`make validate-pack`).
- **Universal Sensors `S30`–`S36` & Layout Engine (`LayoutMetrics`):**
  - Camera/Mic call quiet mode (`S30`), Focus/DND & Low Power Mode (`S31`), universal media detection (`S32`), rising auto-hide Dock surface (`S33`), Spaces swipe wind brace (`S34`), dev build watcher (`S35`), privacy-safe app context categories (`S36`), and negative-coordinate multi-monitor geometry.

### Changed & Optimized
- **Massive CPU, Energy & Memory Reduction:**
  - Replaced 15 FPS CPU redraws and always-on full-screen overlay compositing with GPU `CALayer` sprite rendering, hardware `CABasicAnimation` breathing, `CADisplayLink` + Idle Sleep watchdog, on-demand `EffectsOverlayWindow`, shared `WindowSnapshotBroker` / `HIDSystemMonitor`, and event-driven CoreAudio/IOKit listeners.
  - **Measured idle footprint:** `3.0%–7.4%` CPU → **`0.0%–0.2%`**, `86,360+` idle wakeups → **`3`**, `3.3–7.8` energy impact → **`0.0–0.2`**, `33–42 MB` RAM → **`17–18 MB`**.
- **Auto-Adapting Light/Dark Comic Bubbles:** Automatically follows macOS appearance (or user override in Settings).
- **Expanded Verification Suite:** 62 XCTest unit tests, `validate_pack.swift` (68/68 poses), Python/shell syntax checks, and expanded zero-leak character isolation guardrails across all 8 shared modules.

## [1.0.0] - 2026-12-16

### Added
- **Decoupled 3-Layer Native macOS Architecture:**
  - `MacAndChibiCore` (`WorldState`, `CompanionIntent`, `CharacterPack`, `CompanionBrain`).
  - **Layer 1 (`Sources/Perception`):** `MacPerceptionEngine` plus 8 permission-minimal sensors (`PowerSensor`, `PerformanceSensor`, `WindowSensor`, `ScreenShareSensor`, `ConnectivitySensor`, `ActivitySensor`, `SystemEventsSensor`, `RhythmSensor`) with Z-order top & side-edge occlusion, multi-monitor `allScreens`, Spotlight/Raycast tracking, and hardware Caps Lock detection.
  - **Layer 2 (`Sources/Brain`):** Character-agnostic `UtilityCompanionBrain` featuring a 6-tier priority interrupt stack, motivational drives (`BrainDrives`), cooldown memory (`CooldownMemory`), shifting moods, and calm active-work pacing.
  - **Layer 3 (`Sources/CharacterKit` & `Sources/Characters/Luffy`):** `CharacterRegistry`, live-reloading `BubbleConfigStore` (with default reset), and the **Monkey D. Luffy** `CharacterPack` featuring 60 proportion-normalized 256×256 PNG sprites and custom `straw_hat.png` menu bar icon.
- **28 Smart Mac Behaviors (`S1`–`S6`, `S8`–`S29`):**
  - Low/critical battery menu-bar icon hanging, 100% full-charge celebration, CPU/thermal reactions, offline Wi-Fi alerts, Universal Clipboard parcel catches, Downloads/Trash/Screenshot reactions, audio device & external drive detection, music vibing, Caps Lock yelling alerts, Spotlight/Raycast side-hanging, wake-up greetings, focus-respect during typing, and late-night mood shifts.
- **Native Overlay & Elastic Physics (`Sources/Overlay`):**
  - Calm, respectful pacing while actively working on the Mac, paired with playful autonomy during breaks/chill moods.
  - Instant drag-and-throw physics (including 3-finger trackpad flick release), wall climbing flush to screen edges, wall clings, playful menu-bar swings without extra-hand overlap, upside-down MacBook notch peeking, window rooftop patrol, window-drag riding & shake-off flinging, window side-edge peeking, fast-cursor dodging, cursor linger teasing, soft ground contact shadow, and multi-monitor traversal.
  - Auto-flees during full-screen apps/videos (Safari, Chrome, Brave YouTube, etc.) and auto-hides during screen sharing or recording.
  - Instant Drop-to-Clipboard for dragged images, URLs, text, and files (zero clipboard history).
  - Adaptive FPS (`60 / 15 / 4 Hz`) and single-instance launch guard.
- **Menu Bar Control & Packaging (`Sources/MenuBar`):**
  - Straw Hat status bar item with configurable size slider (`48pt`–`128pt`, default `68pt`), Character submenu, Edit/Reset Bubble Wordings, Hide/Show Companion, Launch at Login, optional Accessibility icon-position prompt, and Quit.
  - High-resolution squircle `Resources/AppIcon.icns`, validated `Resources/Info.plist`, standalone signed `.app` bundle builder (`scripts/build_app.sh`), compressed DMG installer with custom volume icon & SHA-256 checksums (`scripts/build_dmg.sh`), `Makefile`, and GitHub Actions CI/Release workflows.
