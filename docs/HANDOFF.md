# Engineering Handoff Document — **GomuDesk**
**Target Platform:** macOS (Apple Silicon & Intel, native Swift + AppKit)
**Workspace Target:** `/Users/bkayyy/.gemini/antigravity/scratch/gomudesk` *(recommended)*
**Primary Spec:** [luffy_desktop_pet_fsd.md](file:///Users/bkayyy/.gemini/antigravity/brain/a780e488-697a-43bb-8c83-87e7e39b7924/luffy_desktop_pet_fsd.md)

---

## 1. Executive Summary (Read First)

**GomuDesk** is a lightweight, native macOS desktop companion designed as **"your Mac turned into a living person."** The first character pack is **Monkey D. Luffy** (high-clarity 32-bit chibi pixel art, small & playful by default).

### Non-Negotiable Product Guardrails
1. **Zero Manual Behavior Modes:** Do NOT add toggles like "Chase Mode" or "Gear 2 Mode" to the menu bar. The companion runs on an **autonomous Brain** that observes the Mac and decides what to do naturally.
2. **Pluggable Character-Agnostic Brain:** The `AutonomousBrain` and `MacPerceptionEngine` MUST have **zero hardcoded references to Luffy**. Adding a future character (e.g., Zoro, Chopper, Pikachu) must only require adding a new `CharacterPack`.
3. **No Single-Click Action:** Single-clicking the character must do **nothing** (never steal focus or trigger accidental actions while working).
4. **Drop-to-Clipboard (Zero History):** Dragging any image, screenshot, text, URL, or file onto the character copies it straight to `NSPasteboard.general` with a sparkle + bubble. **No clipboard history UI.**
5. **100% Silent + Configurable Comic Bubbles:** No sound effects. All comic bubble wordings must load from an easily editable JSON file (with user override support).
6. **Pure Character Sprites Only:** Never include extra ground/floating props (no bowls, no bones, no floating file cards) baked into character sprites.
7. **Full-Screen & Screen-Share Safe:** Must play a quick (~0.5s) run/slingshot off-screen exit animation when any app enters full-screen (YouTube, Netflix, games, etc.) and peek back in when exiting. Must auto-hide immediately during screen sharing / recording.
8. **Small, Cute, Crisp Default Size:** Configurable size slider in the menu bar (`48pt`–`128pt`), **defaulting to Small (~68pt)** with crisp Retina (`@2x`/`@3x`) nearest-neighbor / high-DPI rendering.

---

## 2. Visual Reference Assets

All approved concept illustrations are located in the conversation artifact directory:
- Desktop Mockup: `luffy_desktop_mockup_1797360884316.jpg`
- Core 6-Pose Sprite Sheet: `luffy_sprite_sheet_v2_1797361664334.jpg`
- Clean Smart Mac Reactions Sheet (no extra props): `luffy_smart_mac_clean_1797366030167.jpg`

---

## 3. Recommended Swift Project Structure

```text
GomuDesk/
├── Package.swift / build.sh             # Compiles standalone GomuDesk.app bundle
├── Resources/
│   ├── Info.plist                       # LSUIElement = true (menu bar app, no Dock icon)
│   └── Characters/
│       └── luffy/
│           ├── manifest.json            # Character metadata, traversal style, drive weights
│           ├── bubbles.json             # Default editable comic-bubble lines per intent
│           └── sprites/                 # High-clarity @2x/@3x transparent PNG sprite frames
└── Sources/
    ├── App/
    │   ├── main.swift
    │   └── AppDelegate.swift            # Wires Sensors -> Brain -> Character -> Overlay + MenuBar
    ├── Perception/                      # Layer 1: Mac Perception Engine (Character-Agnostic)
    │   ├── WorldState.swift             # Immutable snapshot + MacEvent enum
    │   ├── MacPerceptionEngine.swift    # Aggregates all 28 approved sensors
    │   └── Sensors/
    │       ├── PowerSensor.swift        # IOKit IOPSCopyPowerSourcesInfo (S1–S4)
    │       ├── PerformanceSensor.swift  # Mach CPU load + ProcessInfo.thermalState (S5, S6, S8)
    │       ├── WindowSensor.swift       # CGWindowList + AXUIElement rooftops, Spotlight, Notch, Full-Screen (S9, S11, S21, S23)
    │       ├── ScreenShareSensor.swift  # Detects active screen capture / Zoom/Meet share (S10)
    │       ├── ConnectivitySensor.swift # NWPathMonitor Wi-Fi + IOBluetooth + Volume mounts (S12–S14)
    │       ├── ActivitySensor.swift     # Media/NowPlaying + Downloads/Trash/Screenshot watchers + Universal Clipboard (S15–S17, S22, S28)
    │       ├── SystemEventsSensor.swift # CoreAudio Volume/Mute, Appearance, App Crash, Wake, Caps Lock (S24–S27, S29)
    │       └── RhythmSensor.swift       # CGEventSource idle + session duration + clock (S18–S20)
    ├── Brain/                           # Layer 2: Pluggable Autonomous Brain (Character-Agnostic)
    │   ├── CompanionBrain.swift         # Protocol: func tick(world: WorldState) -> CompanionIntent
    │   ├── CompanionIntent.swift        # Universal intent enum (hangUnderBattery, highLoadExertion, etc.)
    │   ├── BrainDrives.swift            # Energy, Curiosity, Playfulness, FocusRespect (0.0...1.0)
    │   ├── CooldownMemory.swift         # Anti-spam & recency tracking
    │   └── UtilityCompanionBrain.swift  # Priority interrupts + drive-based utility scorer
    ├── CharacterKit/                    # Layer 3: Pluggable Character Interface
    │   ├── CharacterPack.swift          # Protocol mapping CompanionIntent -> Animation + Bubble
    │   ├── BubbleConfigStore.swift      # Loads CharacterPack bubbles.json + user override JSON
    │   └── CharacterRegistry.swift      # Discovers & loads installed CharacterPacks
    ├── Characters/
    │   └── Luffy/
    │       └── LuffyCharacterPack.swift # Gomu Gomu traversal, Gear 2, rare Gear 5 easter egg
    ├── Overlay/
    │   ├── PetOverlayWindow.swift       # Borderless non-activating NSPanel, click-through outside sprite
    │   ├── PetCanvasView.swift          # High-DPI sprite renderer + particle effects (steam, Zzz, sparkles)
    │   ├── ComicBubbleView.swift        # Clean floating comic speech bubble above character
    │   ├── PhysicsEngine.swift          # 2D platformer: floor, window rooftops, menu bar hang, gravity
    │   ├── InteractionController.swift  # Hover (playful), Double-Click, Drag-Luffy (NO single-click!)
    │   └── DropToClipboardView.swift    # NSDraggingDestination -> NSPasteboard.general (no history)
    └── MenuBar/
        └── StatusBarController.swift    # Straw Hat NSStatusItem: Size, Character, Hide, Login, Quit
```

---

## 4. Approved Smart Mac Triggers Matrix (28 Approved, 1 Rejected)

> [!IMPORTANT]
> **`S7` (Low Disk Space) was explicitly REJECTED by the user — do NOT implement it.**

| ID | Signal | Sensor API (macOS Native) | Universal `CompanionIntent` | Luffy Visual |
| :--- | :--- | :--- | :--- | :--- |
| **S1** | Battery < 20% (unplugged) | `IOPSCopyPowerSourcesInfo` | `.warnLowBattery(anchor: .batteryIcon)` | Hangs weakly under menu bar battery icon |
| **S2** | Battery < 10% (unplugged) | `IOPSCopyPowerSourcesInfo` | `.warnCriticalBattery(anchor: .batteryIcon)` | Clings dramatically waving arm |
| **S3** | Charger plugged in | Power source transition | `.relievedPowerConnected` | Hops down relieved, happy snack |
| **S4** | Battery hits 100% (plugged) | Power source transition | `.celebrateFullEnergy` | Giant round full belly (NO bowl/bone prop!), ~45s |
| **S5** | Sustained CPU > 70% (≥8s) | `host_processor_info` | `.highLoadExertion` | Gear 2 crouch (rosy skin + pixel steam) |
| **S6** | Thermal `.serious`/`.critical` | `ProcessInfo.thermalState` | `.overheated` | Fans self with straw hat, sweat drops |
| **S8** | Heavy CPU finishes (>75%→<20%) | `PerformanceSensor` delta | `.celebrateMilestone(rareHype: Bool)` | Fist pump; rare Gear 5 white-hair easter egg |
| **S9** | Full-screen app / video | `CGWindowList` + `AXUIElement` | `.fleeOffscreen` → `.peekBackIn` | 0.5s run/slingshot off edge; peeks back on exit |
| **S10** | Screen sharing / recording | Capture process / display stream | `.stealthHide` | Immediate clean hide until sharing ends |
| **S11** | Deep flow / rapid typing | Event cadence / window activity | `.quietRespect` | Sits still on window edge or floor |
| **S12** | Wi-Fi offline | `NWPathMonitor` | `.networkLost(anchor: .wifiIcon)` | Confused `?`, pokes near Wi-Fi icon |
| **S13** | Bluetooth audio connects | `IOBluetooth` / CoreAudio route | `.audioDeviceConnected` | Happy nod / adjusts straw hat |
| **S14** | External USB / drive mounted | `NSWorkspace.didMountNotification` | `.externalDeviceMounted` | Peeks curiously at screen edge |
| **S15** | Music playing | `MediaRemote` / AppleScript fallback | `.vibeToMusic` | Head-bobs / taps sandal rhythmically |
| **S16** | New file in `~/Downloads` | `DispatchSourceFileSystemObject` | `.newDownloadArrived` | Turns toward Downloads with sparkles |
| **S17** | Trash emptied | `~/.Trash` folder watcher | `.celebrateCleanup` | Tiny *Gomu Gomu no Bazooka* toward Trash |
| **S18** | AFK / Idle ≥ 5 min | `CGEventSource.secondsSinceLastEventType` | `.nap` → `.wakeStartled` | Straw hat over face + `Zzz`; startles on return |
| **S19** | Continuous work ≥ 90 min | Active session accumulator | `.suggestBreak` | Stretches arms wide overhead & yawns |
| **S20** | Late night (01:00–05:00) | Local `Calendar` clock | `.sleepyNightMood` | Higher nap drive, yawns, rubs eyes |
| **S21** | MacBook Notch present | `NSScreen.auxiliaryTopLeftArea` / `auxiliaryTopRightArea` | `.peekFromNotch` | Peeks eyes & straw hat from behind notch / hangs chin over edge |
| **S22** | Universal Clipboard sync (iPhone→Mac) | `NSPasteboard.changeCount` without local `⌘C` | `.remoteClipboardCaught` | Leaps with sparkles catching remote paste |
| **S23** | Spotlight / Raycast open (`⌘Space`) | `CGWindowList` (`Spotlight` / `Raycast` window rect) | `.perchOnSearchBar(rect)` | Zips over and sits on top of search bar |
| **S24** | Volume ≥ 90% or Muted | CoreAudio `kAudioDevicePropertyVolumeScalar` / `Mute` | `.reactVolumeLoud` / `.reactVolumeMuted` | Covers ears (loud) or finger to lips (muted) |
| **S25** | Light ↔ Dark Mode change | `DistributedNotificationCenter` (`AppleInterfaceThemeChangedNotification`) | `.reactThemeFlash(isLight)` | Shields eyes & squints when Light Mode flashes on |
| **S26** | App crash / Force Quit | `NSWorkspace.didTerminateApplicationNotification` | `.reactAppCrashed` | Anime jaw-drop looking at vanished window |
| **S27** | Lid open / Mac wake | `NSWorkspace.didWakeNotification` | `.greetWakeUp(isEarlyMorning)` | Stretches arms wide with time-aware greeting |
| **S28** | Screenshot captured (`⌘⇧3`/`⌘⇧4`) | `screencapture` / Screenshot folder watcher | `.photobombPose` | Quick cheesy grin / pose right after capture |
| **S29** | Caps Lock held while typing | `NSEvent.addGlobalMonitorForEvents(.keyDown)` `.capsLock` flag | `.reactCapsLockYelling` | Hands behind ears reacting to "yelling" |

---

## 5. Configurable Comic Bubble Wordings (`bubbles.json`)

Every bubble phrase must be loaded from `bubbles.json` (and overridden if the user edits `~/Library/Application Support/GomuDesk/bubbles.json`, with a "Edit Bubble Phrases..." link or simple file open if desired):

```json
{
  "warnLowBattery": ["Hungry..."],
  "warnCriticalBattery": ["MEAT! NOW!!"],
  "relievedPowerConnected": ["Yosh!"],
  "celebrateFullEnergy": ["Fuwaaah! 100%!"],
  "highLoadExertion": ["Gear... Second!"],
  "overheated": ["So hot!"],
  "celebrateMilestone": ["Shishishi!"],
  "networkLost": ["Huh? No signal?"],
  "audioDeviceConnected": ["Nice!"],
  "externalDeviceMounted": ["Ooh! Treasure?"],
  "newDownloadArrived": ["New stuff!"],
  "celebrateCleanup": ["BAZOOKA!"],
  "suggestBreak": ["Stretch break?"],
  "sleepyNightMood": ["Sleepy..."],
  "clipboardCaught": ["Got it!"],
  "doubleClick": ["Shishishi!", "MEAT!"],
  "remoteClipboardCaught": ["From your phone!"],
  "reactVolumeLoud": ["TOO LOUD!"],
  "reactVolumeMuted": ["Shhh..."],
  "reactThemeFlashLight": ["My eyes!!"],
  "reactAppCrashed": ["Whoa! It blew up!"],
  "greetWakeUpDay": ["Yo! Ready?"],
  "greetWakeUpEarly": ["Too early..."],
  "photobombPose": ["Got my good side?"],
  "reactCapsLockYelling": ["WHY ARE WE YELLING?!"]
}
```

---

## 6. Drop-to-Clipboard Specification

When the user drags content onto Luffy's sprite bounds (`NSDraggingDestination`):
- **Accepted UTIs:** `public.image`, `public.file-url`, `public.utf8-plain-text`, `public.url`.
- **Copy Rules (Instant, Zero History):**
  1. **Image file (`.png`, `.jpg`, `.jpeg`, `.webp`, `.gif`, `.heic`, `.tiff`) or image data:** Load as `NSImage` / TIFF+PNG representation and write directly to `NSPasteboard.general` so `⌘V` pastes the *actual picture* into Slack, WhatsApp, Docs, Figma, etc.
  2. **Text / URL:** Write `.string` (and `.URL` if applicable) to `NSPasteboard.general`.
  3. **Other File:** Write file URL reference to `NSPasteboard.general`.
- **Feedback:** Trigger `clipboardCaught` animation (pure Luffy catch pose + golden sparkles + `"Got it!"` bubble).

---

## 7. Technical Notes & Edge Cases for Implementation

- **Click-Through Overlay:** Use a borderless `NSPanel` with `styleMask: [.borderless, .nonactivatingPanel]`, `isOpaque = false`, `backgroundColor = .clear`, `level = .floating`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`. Set `ignoresMouseEvents = true` dynamically whenever the mouse is outside Luffy's tight sprite rect (poll mouse location gently or use tracking area) so underlying apps remain 100% clickable.
- **Window Rooftops:** Query `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)` for normal layer (`kCGWindowLayer == 0`) windows. Place Luffy's perch anchor along the **top-right 60% of the title bar** to avoid the macOS traffic-light buttons on the top-left.
- **Menu Bar Battery Icon Anchor:** Use Accessibility (`AXUIElement`) on `SystemUIServer` / `ControlCenter` to find the exact X coordinate of the Battery status item when granted; gracefully fall back to a sensible top-right offset (`screenWidth - 110pt`) if Accessibility is not yet granted.
- **Recommended Build Order:**
  1. **Milestone 1:** Transparent `NSPanel` overlay + Menu Bar Straw Hat icon + Size Slider (default Small ~68pt) + Basic Floor Walking & Gravity Drag/Drop.
  2. **Milestone 2:** `MacPerceptionEngine` + `UtilityCompanionBrain` + `CharacterPack` protocol + `bubbles.json` loader.
  3. **Milestone 3:** Full-Screen exit animation (`S9`) + Screen-Share stealth hide (`S10`) + Drop-to-Clipboard (`NSDraggingDestination`).
  4. **Milestone 4:** Window Rooftop + Notch Playground (`S21`) + Spotlight/Raycast Perch (`S23`) + Menu Bar Battery Hang (`S1`–`S4`) + Remaining Smart Mac triggers (`S5`, `S6`, `S8`, `S11`–`S20`, `S22`, `S24`–`S29`).
  5. **Milestone 5:** High-clarity Retina sprite pack integration, playful hover *Gomu Grab*, Gear 2 steam & rare Gear 5 easter egg, and `.app` bundling.
