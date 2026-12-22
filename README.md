<p align="center">
  <img src="docs/art/app_icon.png" width="128" height="128" alt="Mac &amp; Chibi App Icon">
</p>

<h1 align="center">Mac &amp; Chibi</h1>

<p align="center">
  <strong>Your Mac, Turned Into a Living Person.</strong>
</p>

<p align="center">
  <a href="https://github.com/barathkishan/mac-and-chibi/releases/tag/v2.0.0"><img src="https://img.shields.io/badge/release-v2.0.0-blue.svg" alt="Release v2.0.0"></a>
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

- **Ultra-Light Native Performance:** Measured idle footprint of **`0.0%–0.2%` CPU**, **`0.0–0.2` energy impact**, **`3` idle wakeups**, and **`17–18 MB` RAM** (down from `3.0%–7.4%` CPU and `86,360+` wakeups in v1.0.0) using GPU `CALayer` compositing, `CADisplayLink` Idle Sleep, shared IPC brokers, and event-driven sensors.
- **Calm, Distraction-Respectful Autonomy + Rhythm Memory:** Internal drives, hidden vitality/stamina metabolism, cooldown memory, and multi-week **Rhythm Memory** that learns your deep-focus hours automatically, notices late-night streaks, and celebrates surviving 3-hour marathons. Zero manual behavior modes.
- **35 Smart Mac Behaviors (`S1`–`S6`, `S8`–`S36`):** Battery/CPU/thermal/Wi-Fi/Caps Lock/Spotlight/Universal Clipboard/Downloads/Trash/Screenshots/music, plus camera/mic call quiet mode (`S30`), Focus/DND & Low Power Mode (`S31`), universal media (`S32`), rising auto-hide Dock (`S33`), Spaces swipe wind brace (`S34`), dev build watcher (`S35`), and app-context categories (`S36`).
- **Biomechanical Wall Climbing v2 & Elastic Physics:** 68 normalized Luffy sprites with alternating 4-beat reach/pull climbing, wall sliding, ledge vaulting, 3-finger trackpad throw physics, upside-down MacBook notch peeking, window rooftop patrol, drag-riding & shake-off, and negative-coordinate multi-monitor traversal.
- **Smart Drop-to-Transform / Drop-to-Do (Optional LAN Worker):** Keep instant zero-history Drop-to-Clipboard offline, or pair your Windows/PC Python worker (`server/drop-to-do/`) over Wi-Fi for automatic PDF renaming (`2403.01234.pdf` → `Author - Title.pdf`), Ollama Vision table/equation/code OCR, Speaches Whisper audio transcription, and URL Markdown digests—silently falling back to plain copy during **Gaming Mode** or when holding `⌥ Option`.
- **Ambient Webhook Face for Builds & AI Agents:** Optional local/LAN HTTP webhook listener (`8788`, `/v1/notify`) lets terminals, Git hooks (`scripts/chibi-notify.sh`), and Windows agents (`server/drop-to-do/notify_mac.py`) trigger Gear 5 celebrations, crash jaw-drops, or corner agent alerts with custom bubbles.
- **Dual-Machine "Haki" Sensing & Live AI Bubbles:** Polls optional Windows worker `/health` to mirror sustained GPU jobs with Gear 2 + steam on your Mac, waves when **Gaming Mode** starts, and optionally pre-warms fresh 3–6 word in-character one-liners from Ollama (falling back cleanly to static `bubbles.json` while gaming).
- **Native 4-Tab Settings (`⌘,`) & Auto-Adapting Dark/Light Bubbles:** Minimal lazy-allocated SwiftUI Settings window (0 MB when closed) for Companion, Bubbles, Drop-to-Do/Webhooks, and Quiet & Privacy.
- **Zero Interruption Guarantee:** Single-clicking does nothing; auto-flees during full-screen apps/videos; auto-hides instantly during screen sharing/recording; 100% silent.

---

## Live Performance Benchmark (Apple Silicon, Idle Sleep)

| Metric | v1.0.0 | v2.0.0 | Improvement |
| --- | --- | --- | --- |
| **Idle CPU** | `3.0% – 7.4%` | **`0.0% – 0.2%`** | **~30×–70× lower** |
| **Energy Impact** | `3.3 – 7.8` | **`0.0 – 0.2`** | **~30× lower** |
| **Idle Wakeups** | `86,360+` | **`3`** | **99.996% reduction** |
| **Memory (RSS)** | `33 – 42 MB` | **`17 – 18 MB`** | **>50% smaller** |

---

## Installation

### Option 1: Download Installer DMG (Recommended)

1. Download **`Mac-and-Chibi.dmg`** from [Releases](https://github.com/barathkishan/mac-and-chibi/releases/latest) (and optionally verify its checksum against `Mac-and-Chibi.dmg.sha256`).
2. Open the DMG and drag **`Mac & Chibi.app`** into **`Applications`**.
3. Launch **`Mac & Chibi`** from Applications or Spotlight—look for the Straw Hat icon in your menu bar.

> **First-Launch Gatekeeper Note:** v2.0.0 is ad-hoc signed rather than Apple Developer notarized. On first launch, either **Right-click `Mac & Chibi.app` → Open**, or run:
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
| [`Sources/Core/`](Sources/Core) | Protocol & value-type contract (`WorldState`, `CompanionIntent`, `PoseID`, `CharacterPack`, `CompanionBrain`, `VitalitySnapshot`) |
| [`Sources/Perception/`](Sources/Perception) | Shared IPC brokers (`WindowSnapshotBroker`, `HIDSystemMonitor`), macOS sensors (`S1`–`S36`), `WebhookEventSensor`, and `RemoteServerSensor` |
| [`Sources/Brain/`](Sources/Brain) | Character-agnostic utility brain, 6-tier interrupt stack, `VitalitySystem`, and multi-week `BrainMemoryStore` Rhythm Memory |
| [`Sources/CharacterKit/`](Sources/CharacterKit) | Pluggable pack registry, external `*.chibipack` loader, `BubbleConfigStore`, and `LocalAIBubbleProvider` |
| [`Sources/Characters/Luffy/`](Sources/Characters/Luffy) | Monkey D. Luffy `CharacterPack` + isolated `LuffyRubberArmRenderer` mapping 68 normalized sprites (`Resources/Characters/luffy/`) |
| [`Sources/DropActions/`](Sources/DropActions) | Optional LAN Drop-to-Do / Drop-to-Transform client with safe in-place rename & Gaming Mode fallback |
| [`Sources/Overlay/`](Sources/Overlay) | GPU `CALayer` rendering, modular physics solvers, 4-beat wall climbing, `LayoutMetrics`, and Dark/Light comic bubbles |
| [`Sources/Settings/`](Sources/Settings) | Lazy-allocated native 4-tab macOS SwiftUI Settings window (`⌘,`, 0 MB when closed) |
| [`Sources/MenuBar/`](Sources/MenuBar) | Minimal Straw Hat status item: size slider, Character submenu, Settings…, bubble editor/reset, visibility, login, quit |
| [`server/drop-to-do/`](server/drop-to-do) | Optional Windows/PC Python FastAPI worker (Ollama Vision, Speaches, PDF rename, GPU/Gaming Mode, live bubbles, `notify_mac.py`) |
| [`Tests/MacAndChibiTests/`](Tests/MacAndChibiTests) | 62 XCTest unit tests covering Brain, Rhythm Memory, Vitality, Webhooks, Remote Server, DropActions, CharacterKit, Physics, and Layout |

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
