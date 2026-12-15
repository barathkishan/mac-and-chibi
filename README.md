# Mac & Chibi

> **Your Mac, Turned Into a Living Person.**

**Mac & Chibi** is a native macOS (Swift + AppKit) autonomous desktop companion featuring **Monkey D. Luffy** as its first pluggable Character Pack.

Unlike scripted desktop widgets with cluttered manual modes, Mac & Chibi runs on a **pluggable, character-agnostic Autonomous Brain** that perceives your Mac's real state—battery, CPU/thermals, open windows, MacBook notch, full-screen apps, screen sharing, Spotlight/Raycast, Universal Clipboard, audio, downloads, and human rhythm—and reacts naturally.

## Highlights
- **Zero Manual Modes:** Autonomous Brain drives behavior organically via internal drives, cooldown memory, and priority interrupts.
- **Pluggable 3-Layer Architecture:** `Perception` -> `Brain` -> `CharacterKit` (`CharacterPack`). Add future characters without touching the sensors or brain.
- **Zero Interruption:**
  - Single-click does nothing (never steals focus).
  - Auto-flees off-screen (0.5s animation) during full-screen apps/videos and peeks back in on exit.
  - Auto-hides cleanly during screen sharing or screen recording.
- **Drop-to-Clipboard:** Drag any image, screenshot, text, URL, or file onto Luffy to instantly copy it to your macOS clipboard (no history clutter).
- **100% Silent & Editable Comic Bubbles:** Customize phrases anytime in `~/Library/Application Support/MacAndChibi/bubbles.json` via the Straw Hat menu bar item.
- **Configurable Small & Crisp Size:** Retina pixel-art clarity (`48pt`–`128pt`, defaulting to small & playful `68pt`).

## Build & Run

```bash
swift build
swift test
./scripts/build_app.sh
open "dist/Mac & Chibi.app"
```

See [docs/FSD.md](docs/FSD.md) and [docs/HANDOFF.md](docs/HANDOFF.md) for the full specification and architecture details.
