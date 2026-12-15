# Functional Specification Document (FSD) — v5 (Final Complete Spec)
## Project Codename: **GomuDesk** — *"Your Mac, Turned Into a Living Person"*

> [!NOTE]
> **Status:** Design Complete & Handoff-Ready (v5 — Zero code written yet).
> **Companion Engineering Guide:** [HANDOFF.md](file:///Users/bkayyy/.gemini/antigravity/brain/a780e488-697a-43bb-8c83-87e7e39b7924/HANDOFF.md)
> **Core Vision:** Luffy is an **autonomous, living embodiment of your Mac** powered by a **pluggable, character-agnostic Brain** so future characters can reuse the exact same intelligence layer.

---

## 1. Visual Concept Showcase

### 1.1 Desktop Experience & Minimal Menu Bar
High-clarity 32-bit chibi art living directly on your macOS desktop, controlled via a minimal **Straw Hat icon** in the top menu bar.

![macOS Desktop Mockup showing pixel-art Luffy near the Dock and the native Straw Hat menu bar popover](/Users/bkayyy/.gemini/antigravity/brain/a780e488-697a-43bb-8c83-87e7e39b7924/luffy_desktop_mockup_1797360884316.jpg)

### 1.2 Core Animation & Personality Poses
Crisp Retina (`@2x` / `@3x`) sprites, silent with occasional comic bubbles.

![Luffy 32-bit chibi pixel-art sprite sheet with 6 poses: Walk/Run, Idle/Sit, Nap, Meat, Gomu Grab, and Gear 2](/Users/bkayyy/.gemini/antigravity/brain/a780e488-697a-43bb-8c83-87e7e39b7924/luffy_sprite_sheet_v2_1797361664334.jpg)

### 1.3 Signature "Smart Mac" Moments (Clean Prop-Free Sprites)
Physical, spatial reactions tied directly to real macOS UI elements (menu bar icons, app windows, and drag-and-drop). **Strict Art Rule:** Pure character sprites only (plus tiny sparkles/sweat/comic bubbles) — **no extra ground or floating props** (no bowls, bones, or floating file icons).

![Clean prop-free Smart Mac concept sheet showing Low Battery menu bar hang, Battery 100% Full giant belly, Drop to Copy catch, and Window Perch](/Users/bkayyy/.gemini/antigravity/brain/a780e488-697a-43bb-8c83-87e7e39b7924/luffy_smart_mac_clean_1797366030167.jpg)

---

## 2. Pluggable 3-Layer Architecture (Character-Agnostic Brain)

To make sure Luffy feels like a **person with a real brain** — and so you can add new characters later without rewriting any intelligence — the system is split into three clean, decoupled layers:

```mermaid
flowchart LR
    subgraph L1["Layer 1: Mac Perception Engine"]
        S1["Power & Battery"]
        S2["CPU & Thermals"]
        S3["Windows & Full-Screen"]
        S4["Network / Audio / BT"]
        S5["Idle / Time / Drops"]
    end

    subgraph L2["Layer 2: Autonomous Brain (Pluggable AI)"]
        WS["WorldState Snapshot"]
        DR["Internal Drives & Moods\n(Energy, Curiosity, Playfulness)"]
        MEM["Cooldown & Event Memory\n(Never repetitive/spammy)"]
        DEC["Utility & Interrupt Engine\n(Decides Intentions)"]
    end

    subgraph L3["Layer 3: Character Pack Interface"]
        CP["CharacterPack Protocol\n(Sprites, Physics, Bubbles)"]
        LUFFY["Pack #1: Luffy\n(Gomu Gomu, Gear 2, Meat)"]
        FUTURE["Future Packs\n(Zoro, Chopper, etc.)"]
    end

    L1 --> WS
    WS --> DEC
    DR --> DEC
    MEM --> DEC
    DEC -->|"CompanionIntent"| CP
    CP --> LUFFY
    CP -.-> FUTURE
```

### How the "Proper Brain" Works (Not a Robotic Timer!)
Instead of rigid loops (`every 30s walk left`), the **Autonomous Brain** runs a lightweight **Utility + Drive Engine** (100% local, zero cloud latency):

1. **Internal Drives (0.0 → 1.0):**
   - **Energy:** High when Mac is charged/active, slowly dips when idle or late at night.
   - **Curiosity:** Rises when you switch apps, open new windows, or plug in a device — motivates climbing onto window rooftops or peeking at the menu bar.
   - **Playfulness:** Rises when your cursor lingers near him or after you've been working steadily — triggers cheeky *Gomu Grab* teases or hops.
   - **Focus Respect:** Automatically rises when you are typing rapidly or in a meeting — makes him sit quietly out of your way instead of bouncing around.
2. **Priority Interrupt Stack (Highest Wins):**
   1. **Privacy / Immersion:** Screen-Share Active or Full-Screen Video/App → `fleeOffscreen` (instant priority).
   2. **Direct User Action:** Content Dropped on Him (`catchAndCopy`) or User Dragging Him (`dangling`).
   3. **Urgent Mac State:** Low Battery (`hangUnderBattery`), Battery 100% (`celebrateFullCharge`), High CPU (`exertionMode`).
   4. **Autonomous Life:** Exploring window rooftops, walking, napping, playful cursor hover, vibing to music.
3. **Anti-Spam Memory:** Tracks when each reaction last fired so he feels natural and human, never nagging you every 10 seconds.

### What a Pluggable `CharacterPack` Provides
To add a brand-new character in the future, you **never touch the Brain or Mac Sensors**. You only supply a `CharacterPack` bundle defining:
- **Sprite & Animation Mapping:** Maps each universal `CompanionIntent` (e.g., `warnLowBattery`, `highLoadExertion`, `celebrateFullEnergy`, `catchDrop`, `perchOnWindow`, `nap`) to that character's animations.
- **Traversal Style:** How they move between floor, windows, and menu bar (e.g., Luffy uses *Gomu Gomu* rubber slingshots; Zoro might dash-jump and occasionally end up on the wrong side of the screen!).
- **Personality Weights:** Multipliers on Brain drives (e.g., Luffy = high Curiosity & Playfulness; Zoro = high Nap drive; Chopper = high Mac-Health concern).
- **Comic Bubble Lines:** Character-specific short lines (*"Shishishi!"*, *"MEAT!"*, *"Fuwaaah! 100%!"*, *"Got it!"*).

---

## 3. Approved Smart Mac Awareness Catalog (28 Approved Behaviors)

All 28 behaviors below are **APPROVED** and run **automatically** with zero manual modes. All comic bubble wordings are **easily configurable** via `bubbles.json` (no code changes needed). *(Note: Low Disk Space `S7` was explicitly rejected and removed.)*

### A. Power & Battery
| ID | Mac Signal | What Luffy Does Automatically | Default Bubble (Configurable) |
| :--- | :--- | :--- | :--- |
| **S1** | **Battery Low (< 20%)** | Stretches up to the menu bar and **hangs weakly right under the Battery icon**, dizzy/starving until plugged in. | *"Hungry..."* |
| **S2** | **Battery Critical (< 10%)** | Clings desperately to the battery icon, waving one arm dramatically for help. | *"MEAT! NOW!!"* |
| **S3** | **Charger Plugged In** | Hops down relieved and happily recovers. | *"Yosh!"* |
| **S4** | **Battery 100% Full (Plugged In)** | Sits down with classic **giant round balloon belly** (pure character, no extra props), patting his stomach for ~45s so you know you can unplug, then deflates back to normal. | *"Fuwaaah! 100%!"* |

### B. Performance & System Health
| ID | Mac Signal | What Luffy Does Automatically | Default Bubble (Configurable) |
| :--- | :--- | :--- | :--- |
| **S5** | **Heavy CPU Load (> 70% sustained)** | Drops into **Gear 2** crouch (rosy skin + rising pixel steam puffs) while your Mac compiles, renders, or works hard. | *"Gear... Second!"* |
| **S6** | **Mac Running Hot (Thermal Pressure)** | Fans himself with his straw hat, sweating slightly until temps drop. | *"So hot!"* |
| **S8** | **Heavy Task Finishes (CPU drops from >75% to <20%)** | Pumps his fist in victory — with a **rare Gear 5 easter egg** (white hair, goofy cloud bounce) on huge sessions! | *"Shishishi!"* |

### C. Focus, Full-Screen & Privacy
| ID | Mac Signal | What Luffy Does Automatically | Default Bubble (Configurable) |
| :--- | :--- | :--- | :--- |
| **S9** | **Full-Screen App / Video (YouTube, Netflix, Games)** | Quick **0.5s run/slingshot off the screen edge** so he's 100% gone. Peeks his head back in and hops back when you exit full-screen. | *(None — clean exit)* |
| **S10** | **Screen Sharing / Recording (Zoom, Meet, Discord)** | Immediately ducks off-screen and stays completely hidden until screen sharing ends. | *(None — stealth)* |
| **S11** | **Deep Flow / Fast Typing** | Quietly perches on a window edge or sits still near the Dock so he never distracts you while you're in the zone. | *(Silent)* |

### D. Connectivity & Devices
| ID | Mac Signal | What Luffy Does Automatically | Default Bubble (Configurable) |
| :--- | :--- | :--- | :--- |
| **S12** | **Wi-Fi Disconnects / Offline** | Pops a `?`, swings up near the Wi-Fi icon to poke at it, or sits confused until connection returns. | *"Huh? No signal?"* |
| **S13** | **AirPods / Bluetooth Headphones Connect** | Nods happily / adjusts his straw hat like he's ready to jam. | *"Nice!"* |
| **S14** | **USB / External Drive Plugged In** | Runs to the side of the screen and peeks curiously at the new "treasure." | *"Ooh! Treasure?"* |

### E. Activity, Media & Files
| ID | Mac Signal | What Luffy Does Automatically | Default Bubble (Configurable) |
| :--- | :--- | :--- | :--- |
| **S15** | **Music Playing (Spotify / Apple Music)** | Sits down and bobs his head / taps his sandal rhythmically to the vibe. | *♪* |
| **S16** | **New File Lands in Downloads** | Briefly turns his head toward the Dock/Downloads side with sparkly eyes. | *"New stuff!"* |
| **S17** | **Trash Emptied** | Fires a tiny celebratory **Gomu Gomu no Bazooka** toward the Trash icon. | *"BAZOOKA!"* |

### F. Human Rhythm & Care
| ID | Mac Signal | What Luffy Does Automatically | Default Bubble (Configurable) |
| :--- | :--- | :--- | :--- |
| **S18** | **AFK / Idle (5+ minutes)** | Pulls his straw hat over his face and **naps** (`Zzz`). Startles awake and fixes his hat when you move the mouse again. | *"Zzz..."* |
| **S19** | **Long Non-Stop Work (90+ min active)** | Stretches both arms wide overhead and yawns gently — subtle human cue to take a breather. | *"Stretch break?"* |
| **S20** | **Late Night Owl (Past 1:00 AM)** | Gets visibly sleepier—more yawns, rubbing eyes, napping faster. | *"Sleepy..."* |

### G. Signature macOS "Native Superpowers" (`S21`–`S29`)
| ID | Mac Signal | What Luffy Does Automatically | Default Bubble (Configurable) |
| :--- | :--- | :--- | :--- |
| **S21** | **MacBook Camera Notch Playground** | On notched MacBooks, Luffy **peeks his eyes & straw hat out from behind the notch**, hangs his chin over its bottom edge, or uses it as his hiding spot when peeking back in after full-screen. | *(Playful peek)* |
| **S22** | **iPhone → Mac Universal Clipboard** | When clipboard updates remotely from your iPhone (no local `⌘C`), Luffy leaps up with sparkles like he caught a package thrown from your phone! | *"From your phone!"* |
| **S23** | **Spotlight / Raycast Summon (`⌘Space`)** | Zips over and **perches right on top of the Spotlight/Raycast search bar**, peering down curiously at what you type. | *(Curious gaze)* |
| **S24** | **Volume Max (≥90%) & Mute** | Covers his ears when volume blasts ≥90%; puts a finger to his lips when muted. | *"TOO LOUD!"* / *"Shhh..."* |
| **S25** | **Light Mode ↔ Dark Mode Shift** | Shields his eyes and squints dramatically when Light Mode suddenly flashes on; nods coolly in Dark Mode. | *"My eyes!!"* |
| **S26** | **App Crash / Force Quit Witness** | Instant anime jaw-drop looking at where the crashed/force-quit app window just vanished. | *"Whoa! It blew up!"* |
| **S27** | **MacBook Lid Open / Wake Greeting** | Stretches his arms wide with a time-aware greeting the moment you wake your MacBook. | *"Yo! Ready?"* / *"Too early..."* |
| **S28** | **Screenshot Photobomb (`⌘⇧3`/`⌘⇧4`)** | Right after you snap a screenshot, strikes a quick cheesy grin / pose. | *"Got my good side?"* |
| **S29** | **Caps Lock Left On While Typing** | If Caps Lock stays on while you type for a few seconds, puts his hands behind his ears like you're yelling at him. | *"WHY ARE WE YELLING?!"* |

---

## 4. User Interactions & Superpowers

| Gesture | Exact Behavior |
| :--- | :--- |
| **Single Click** | **Does nothing.** Completely ignored so accidental clicks never interrupt your work. |
| **Hover (Playful)** | Luffy's eyes track your cursor with a grin. If you hold your cursor right in front of his face for ~1.5–2s, he cheekily stretches a rubber arm for a playful **Gomu Grab** tease! |
| **Double Click** | Wakes him up from a nap, or triggers a spontaneous playful emote (happy hop, meat chomp, or *"Shishishi!"* bubble). |
| **Drag & Drop Luffy** | Grab him anywhere on screen; he dangles/stretches slightly with velocity and drops back onto the nearest floor or window rooftop with bouncy gravity. |
| **Drop Content ONTO Luffy *(Copy Mode — No History)*** | Drag **any image, screenshot, text selection, URL, or file** onto Luffy → he leaps/catches it with sparkles + *"Got it!"* bubble and **instantly copies it to your macOS clipboard**:<br>• **Image / Screenshot file** → copies actual image data (ready to `⌘V` into Slack/WhatsApp/Docs)<br>• **Selected Text / URL** → copies plain text/URL<br>• **Other File** → copies the file reference<br>*(No clipboard history UI — dead simple, instant copy.)* |

---

## 5. Transformations & Visual Polish

- **Art Style:** High-clarity 32-bit chibi pixel art rendered at crisp Retina resolution (`@2x` / `@3x`). Pure character silhouettes only — no extra bowls, bones, or floating file props.
- **Configurable Size (Small & Cute Default):** Smooth size slider in the menu bar (`48pt`–`128pt`), **defaulting to Small (~68pt)** for a cute, playful, non-intrusive presence.
- **Audio & Editable Bubbles:** **100% Silent** — all personality expressed through crisp animations, particles (steam, sparkles, `Zzz`), and **easily configurable comic bubbles** (`bubbles.json`).
- **Gear Recommendation:**
  - **Base Luffy** for everyday life.
  - **Gear 2** triggered automatically by **Heavy CPU (`S5`)** — rosy skin + pixel steam puffs.
  - **Gear 5 (Rare Easter Egg)** triggered only on special hype moments (e.g., finishing a huge CPU-heavy build/export `S8`, or a rare celebratory moment) — keeps it magical and surprising without feeling gimmicky.

---

## 6. Minimal Menu Bar Control Center (Straw Hat Icon)

No clutter, no manual modes. Clicking the **Straw Hat icon** in the top menu bar reveals only:
1. **Size** (Compact / Standard / Large slider)
2. **Character** *(Luffy — future-ready slot for pluggable Character Packs)*
3. **Hide / Pause** (instant toggle)
4. **Launch at Login** (checkbox)
5. **Quit**

---

## 7. macOS Permissions & Privacy (100% Local)

Because Luffy is aware of your Mac's windows and state, here is the exact macOS transparency breakdown:
- **Zero Cloud / Zero Network:** Everything runs 100% locally on your Mac. No telemetry, no external servers.
- **Accessibility Permission (Optional but recommended):** Needed for **Window Rooftop Perching** (reading active window positions) and accurate **Full-Screen detection**. If not granted, Luffy gracefully falls back to Floor + Menu Bar mode.
- **Screen Recording Permission (Only if needed for Screen-Share detection):** We will prefer non-invasive process/window checks first so permissions stay minimal.
- **Resource Budget:** `< 2%` CPU idle, `< 40 MB` RAM, native Swift + AppKit standalone `.app`.

---

## 8. Handoff Status
All core product requirements, visual direction, pluggable Brain architecture, and all **28 approved Smart Mac behaviors** (`S1`–`S6`, `S8`–`S29`) are locked and ready for implementation. See [HANDOFF.md](file:///Users/bkayyy/.gemini/antigravity/brain/a780e488-697a-43bb-8c83-87e7e39b7924/HANDOFF.md) for the exact Swift/AppKit module layout, macOS sensor APIs, `bubbles.json` schema, and milestone build plan.
