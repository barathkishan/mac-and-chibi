<p align="center">
  <img src="docs/art/app_icon.png" width="128" height="128" alt="Mac &amp; Chibi App Icon">
</p>

<h1 align="center">Mac &amp; Chibi</h1>

<p align="center">
  <strong>Your Mac, Turned Into a Living Person.</strong>
</p>

<p align="center">
  <a href="https://github.com/barathkishan/mac-and-chibi/releases/tag/v1.0.0"><img src="https://img.shields.io/badge/release-v1.0.0-blue.svg" alt="Release v1.0.0"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-000000.svg?logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-5.10%2B-FA7343.svg?logo=swift&logoColor=white" alt="Swift 5.10+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT License"></a>
  <a href="https://github.com/barathkishan/mac-and-chibi/actions/workflows/ci.yml"><img src="https://github.com/barathkishan/mac-and-chibi/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
</p>

**Mac & Chibi** is a native macOS (`Swift` + `AppKit`) autonomous desktop companion featuring **Monkey D. Luffy** as its first pluggable Character Pack.

Unlike scripted desktop widgets cluttered with manual mode toggles, Mac & Chibi runs on a **character-agnostic Autonomous Brain** that perceives your Mac's real-time state—battery, CPU/thermals, visible windows, MacBook notch, full-screen apps, screen sharing, Spotlight/Raycast, Universal Clipboard, media, downloads, and work rhythm—and reacts calmly and naturally.

<p align="center">
  <img src="docs/art/luffy_desktop_mockup_1797360884316.jpg" width="760" alt="Mac & Chibi Desktop Mockup">
</p>

## Highlights

- **Calm, Distraction-Respectful Autonomy:** Drives behavior organically through internal drives, cooldown memory, shifting moods, and priority interrupts—quietly resting or strolling while you actively work, and springing to life during breaks. Zero manual behavior modes.
- **28 Smart Mac Reactions (`S1`–`S6`, `S8`–`S29`):** Reacts to low/critical battery on the menu bar, 100% charge, sustained CPU load/thermals, Wi-Fi drops, Caps Lock yelling, Universal Clipboard syncs, Downloads, Trash cleanup, screenshots, Spotlight/Raycast searches, Bluetooth audio, wake-ups, and music playback.
- **Elastic Rubber Physics & Desktop Parkour:** Grab and fling Luffy (including 3-finger trackpad flick release), watch him climb screen edges flush to the bezel, peek upside-down from the MacBook notch, swing from the menu bar, patrol window rooftops, ride dragged windows (or get flung off if shaken), and hop across multi-monitor setups.
- **Zero Interruption Guarantee:**
  - Single-clicking does nothing and never steals active window focus.
  - Auto-flees off-screen when full-screen apps/videos start (including YouTube/Safari/Chrome/Brave) and peeks back on exit.
  - Auto-hides instantly during screen sharing or screen recording.
- **Drop-to-Clipboard (Zero History):** Drag any image, screenshot, text snippet, URL, or file onto Luffy to copy it directly to the macOS pasteboard.
- **100% Silent & Live-Editable Comic Bubbles:** Zero sound effects; customize phrases anytime via the Straw Hat menu bar item.
- **Configurable Retina Clarity:** Adjust sprite size (`48pt`–`128pt`, default `68pt`) with crisp nearest-neighbor pixel scaling and adaptive FPS (`60 / 15 / 4 Hz`).

---

## Installation

### Option 1: Download Installer DMG (Recommended)

1. Download **`Mac-and-Chibi.dmg`** from [Releases](https://github.com/barathkishan/mac-and-chibi/releases/latest) (and optionally verify its checksum against `Mac-and-Chibi.dmg.sha256`).
2. Open the DMG and drag **`Mac & Chibi.app`** into **`Applications`**.
3. Launch **`Mac & Chibi`** from Applications or Spotlight—look for the Straw Hat icon in your menu bar.

> **First-Launch Gatekeeper Note:** v1.0.0 is ad-hoc signed rather than Apple Developer notarized. On first launch, either **Right-click `Mac & Chibi.app` → Open**, or run:
> ```bash
> xattr -cr "/Applications/Mac & Chibi.app" && open "/Applications/Mac & Chibi.app"
> ```

### Option 2: Build & Install from Source

```bash
git clone https://github.com/barathkishan/mac-and-chibi.git
cd mac-and-chibi

make verify    # Run unit tests, plist/icon checks, and architecture guardrails
make dmg       # Build dist/Mac & Chibi.app + dist/Mac-and-Chibi.dmg + .sha256
make install   # Install into /Applications and launch
```

---

## Architecture

Mac & Chibi enforces a strict 3-layer separation so sensors and intelligence remain 100% reusable across future `CharacterPack` implementations:

```mermaid
flowchart LR
    subgraph L1["Layer 1: Mac Perception Engine"]
        S["Power · Perf · Windows · ScreenShare<br/>Connectivity · Activity · Rhythm · CapsLock"]
    end

    subgraph L2["Layer 2: Autonomous Brain"]
        B["6-Tier Priority Stack · BrainDrives<br/>CooldownMemory · Softmax Utility"]
    end

    subgraph L3["Layer 3: CharacterKit & Overlay"]
        C["CharacterPack + BubbleConfigStore"]
        UI["PhysicsEngine · Overlay Windows · Straw Hat Menu"]
    end

    S -->|"WorldState + MacEvent"| B
    B -->|"CompanionIntent"| C --> UI
```

| Module / Path | Responsibility |
| --- | --- |
| [`Sources/Core/`](Sources/Core) | Protocol & value-type contract (`WorldState`, `CompanionIntent`, `CharacterPack`, `CompanionBrain`) |
| [`Sources/Perception/`](Sources/Perception) | 8 macOS sensors + Z-order window occlusion + multi-display geometry (`MacPerceptionEngine`) |
| [`Sources/Brain/`](Sources/Brain) | Character-agnostic utility scorer, priority interrupts, drives, and cooldowns (`UtilityCompanionBrain`) |
| [`Sources/CharacterKit/`](Sources/CharacterKit) | Pluggable pack registry, manifest loader, live-reloading JSON bubbles (`CharacterRegistry`, `BubbleConfigStore`) |
| [`Sources/Characters/Luffy/`](Sources/Characters/Luffy) | Monkey D. Luffy `CharacterPack` mapping 60 normalized sprites (`Resources/Characters/luffy/`) |
| [`Sources/Overlay/`](Sources/Overlay) | 60/15/4 Hz physics, rubber slingshot effects, ground shadow, bubbles, drop-to-clipboard (`PhysicsEngine`) |
| [`Sources/MenuBar/`](Sources/MenuBar) | Minimal Straw Hat status item: size slider, Character selector, bubble editor/reset, visibility, login, quit |
| [`Tests/MacAndChibiTests/`](Tests/MacAndChibiTests) | XCTest coverage for Brain, CharacterKit, Physics/Occlusion, AppIcon, and Info.plist |

---

## Customizing Comic Bubbles

1. Click the **Straw Hat** icon in the macOS menu bar → **Edit Bubble Wordings...**
2. Edit any phrase list in:
   - `~/Library/Application Support/MacAndChibi/bubbles.json` (Luffy)
   - `~/Library/Application Support/MacAndChibi/bubbles_<characterID>.json` (future packs)
3. Save the file—changes hot-reload immediately with no restart required.
4. Click **Reset Bubble Wordings** anytime to restore clean defaults.

---

## Permissions & Privacy

| Scope | Required? | Purpose |
| --- | --- | --- |
| **Default (Zero Prompts)** | Built-in | Power, thermals/CPU, window geometry, full-screen state, hardware Caps Lock, audio state, Downloads/Trash/Screenshots, and clipboard reactions all work out of the box. |
| **Accessibility** (`Enable Accessibility (Exact Icons)...`) | Optional | Resolves exact right-side Battery / Wi-Fi menu bar coordinates instead of heuristic alignment. |

Mac & Chibi makes **zero network requests**, collects **zero telemetry**, and stores **zero clipboard history**. See [SECURITY.md](SECURITY.md) for details.

---

## Documentation & Contributing

- [Functional Specification (FSD)](docs/FSD.md)
- [Engineering Handoff](docs/HANDOFF.md)
- [Changelog](CHANGELOG.md)
- [Contributing & Adding Character Packs](CONTRIBUTING.md)
- [Security & Privacy Policy](SECURITY.md)

## License

Released under the [MIT License](LICENSE).
