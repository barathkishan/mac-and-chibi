# Changelog

All notable changes to **Mac & Chibi** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
